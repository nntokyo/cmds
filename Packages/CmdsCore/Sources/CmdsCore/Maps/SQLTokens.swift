import Foundation

/// SQL text as statements of tokens, for `SQLDDL` (#855, maps-detail.md Phase 2 "SQLDDL"). Strings (`'…'` with
/// doubled quotes, `E'…'` with backslashes), quoted names (`"…"`, `` `…` ``), dollar-quoted bodies (`$$…$$`,
/// `$tag$…$tag$`), `--` and `/* */` comments, MySQL's `DELIMITER`, psql meta-command lines and `COPY … FROM stdin`
/// data are read so that a `;` inside them never ends a statement. Nothing is run.
///
/// MySQL text is read as MySQL reads it: backslashes escape in strings, `#` starts a comment and `/* */` does not
/// nest. Elsewhere `#` is an operator (PostgreSQL's `#>>`) and comments nest; a `# ` at the start of a line is a
/// comment in every dialect. Which it is comes from `Hints`, counted outside strings, comments and bodies.
struct SQLTokens {
    struct Token: Equatable {
        enum Kind: Equatable { case word, quoted, string, number, symbol, body }
        var kind: Kind
        var text: String
        var line: Int

        /// A keyword, compared without regard to case (never a quoted name).
        func `is`(_ word: String) -> Bool { kind == .word && text.caseInsensitiveCompare(word) == .orderedSame }
        var isName: Bool { kind == .word || kind == .quoted }
    }

    struct Statement {
        var tokens: [Token]
        var line: Int
        /// Nested deeper than `maxDepth` or longer than `maxTokens`: the statement is not read (its tokens are not kept).
        var tooLarge: Bool
    }

    /// Signs of MySQL (backtick names, `ENGINE=`, `AUTO_INCREMENT`, `UNSIGNED`, a column's `COMMENT '…'`, `/*!`)
    /// and of other dialects (`$$` bodies, `::` casts, `E'…'`, `COPY … FROM stdin`, psql lines, `search_path`).
    struct Hints {
        var mysql = 0
        var other = 0
        var isMySQL: Bool { mysql > other }
        mutating func add(_ h: Hints) { mysql += h.mysql; other += h.other }
    }

    static let maxDepth = 256
    static let maxTokens = 200_000
    /// Longer dollar tags are not taken as such (they would make the search slow).
    static let maxTag = 64
    /// Longer delimiters are not taken as such.
    static let maxDelimiter = 16

    static func hints(_ text: String) -> Hints {
        var hints = Hints()
        _ = scan(text, mysql: false, hints: &hints, keep: false)
        return hints
    }

    /// The statements of `text`, empty ones left out; `mysql`: nil to tell from the text.
    static func statements(_ text: String, mysql: Bool? = nil) -> [Statement] {
        var hints = Hints()
        return scan(text, mysql: mysql ?? self.hints(text).isMySQL, hints: &hints, keep: true)
    }

    private static func scan(_ text: String, mysql: Bool, hints: inout Hints, keep: Bool) -> [Statement] {
        var s = Array(text.unicodeScalars)
        if s.first == "\u{FEFF}" { s.removeFirst() }
        var i = 0, line = 1
        var statements: [Statement] = []
        var current: [Token] = []
        var count = 0
        var start = 1, depth = 0, tooLarge = false
        var delimiter: [Unicode.Scalar] = [";"]
        var copyData = false

        func at(_ k: Int) -> Unicode.Scalar? { k < s.count ? s[k] : nil }
        func matches(_ pattern: [Unicode.Scalar], at k: Int) -> Bool {
            k + pattern.count <= s.count && s[k] == pattern[0] && s[k..<(k + pattern.count)].elementsEqual(pattern)
        }
        func toLineEnd(_ k: Int) -> Int {
            var k = k
            while k < s.count, s[k] != "\n" { k += 1 }
            return k
        }
        func newlines(_ from: Int, _ to: Int) {
            guard from < to else { return }
            for k in from..<min(to, s.count) where s[k] == "\n" { line += 1 }
        }
        func finish() {
            if count > 0 {
                if keep { statements.append(Statement(tokens: tooLarge ? [] : current, line: start, tooLarge: tooLarge)) }
                // `COPY … FROM stdin` is followed by data up to a line `\.`, skipped once the statement's end is read.
                if !tooLarge, current.first?.is("COPY") == true,
                   let from = current.lastIndex(where: { $0.is("FROM") }), from + 1 < current.count, current[from + 1].is("stdin") {
                    copyData = true
                    hints.other += 1
                }
            }
            current = []
            count = 0
            depth = 0
            tooLarge = false
        }
        func add(_ token: Token) {
            if let previous = current.last {
                if token.kind == .symbol, token.text == "=", previous.is("ENGINE") { hints.mysql += 1 }
                if token.kind == .string, previous.is("COMMENT") { hints.mysql += 1 }
                if token.kind == .string, previous.is("E") { hints.other += 1 }
                if token.kind == .symbol, token.text == ":", previous.kind == .symbol, previous.text == ":" { hints.other += 1 }
            }
            if token.is("AUTO_INCREMENT") || token.is("UNSIGNED") { hints.mysql += 1 }
            if token.is("search_path") || token.kind == .body { hints.other += 1 }
            count += 1
            if count > maxTokens, !tooLarge { tooLarge = true; current = [] }
            if !tooLarge { current.append(token) }
        }
        /// `#` at the start of a line, not PostgreSQL's `#>`, `#-` or `##`: a comment whatever the dialect.
        func lineComment(_ k: Int) -> Bool {
            guard at(k + 1).map({ $0 != ">" && $0 != "-" && $0 != "#" }) ?? true else { return false }
            var j = k - 1
            while j >= 0, s[j] == " " || s[j] == "\t" { j -= 1 }
            return j < 0 || s[j] == "\n"
        }
        func isWordStart(_ c: Unicode.Scalar) -> Bool { c == "_" || c.properties.isAlphabetic }
        func isWord(_ c: Unicode.Scalar) -> Bool { isWordStart(c) || ("0"..."9").contains(c) || c == "$" }
        /// Index just past the closing `quote`, a doubled quote standing for one; `backslash`: `\` escapes too.
        func closing(_ quote: Unicode.Scalar, from: Int, backslash: Bool) -> Int {
            var k = from
            while k < s.count {
                if backslash, s[k] == "\\" { k += 2; continue }
                if s[k] == quote {
                    if at(k + 1) == quote { k += 2; continue }
                    return k + 1
                }
                k += 1
            }
            return s.count
        }
        func slice(_ from: Int, _ to: Int) -> String {
            var out = String.UnicodeScalarView()
            if from < min(to, s.count) { out.append(contentsOf: s[from..<min(to, s.count)]) }
            return String(out)
        }

        while i < s.count {
            if copyData {
                copyData = false
                var k = toLineEnd(i) + 1
                newlines(i, k)
                while k < s.count {
                    let end = toLineEnd(k)
                    let isEnd = s[k..<end].filter { $0 != "\r" && $0 != " " }.elementsEqual(["\\", "."])
                    newlines(k, min(end + 1, s.count))
                    k = end + 1
                    if isEnd { break }
                }
                i = min(k, s.count)
                continue
            }
            let c = s[i]
            if c == "\n" { line += 1; i += 1; continue }
            if c.properties.isWhitespace { i += 1; continue }
            if count == 0 { start = line }
            // MySQL: `DELIMITER //` at the start of a statement sets what ends one, up to the end of the line.
            if count == 0, c == "D" || c == "d", i + 9 < s.count,
               slice(i, i + 9).caseInsensitiveCompare("DELIMITER") == .orderedSame, s[i + 9] == " " || s[i + 9] == "\t" {
                var k = i + 9
                while k < s.count, s[k] == " " || s[k] == "\t" { k += 1 }
                var end = k
                while end < s.count, !s[end].properties.isWhitespace { end += 1 }
                if end > k, end - k <= maxDelimiter { delimiter = Array(s[k..<end]) }
                i = toLineEnd(end)
                continue
            }
            if delimiter != [";"], matches(delimiter, at: i) {
                finish()
                i += delimiter.count
                continue
            }
            // psql meta-commands (`\restrict …` in pg_dump 16 output, `\connect`) are lines of their own.
            if count == 0, c == "\\" {
                hints.other += 1
                i = toLineEnd(i)
                continue
            }
            // Comments.
            if (c == "-" && at(i + 1) == "-") || (c == "#" && (mysql || lineComment(i))) {
                i = toLineEnd(i)
                continue
            }
            if c == "/", at(i + 1) == "*" {
                if at(i + 2) == "!" { hints.mysql += 1 }
                // Nested in PostgreSQL; not in MySQL, nor while looking for hints (a MySQL comment would hide the rest).
                let nests = !mysql && keep
                var nested = 0, k = i
                while k < s.count {
                    if s[k] == "/", at(k + 1) == "*", nests || nested == 0 { nested += 1; k += 2; continue }
                    if s[k] == "*", at(k + 1) == "/" { nested -= 1; k += 2; if nested == 0 { break }; continue }
                    k += 1
                }
                newlines(i, k)
                i = k
                continue
            }
            let tokenLine = line
            if c == "'" {
                // `E'…'`: the word before is the prefix and backslashes escape (always in MySQL).
                let escaped = mysql || current.last.map { $0.kind == .word && $0.text.caseInsensitiveCompare("E") == .orderedSame } ?? false
                let end = closing("'", from: i + 1, backslash: escaped)
                // `'it\'s'` read without escapes: a string ending in a backslash, a word right after it.
                if !escaped, end >= 2, s[end - 2] == "\\", let next = at(end), isWordStart(next) { hints.mysql += 2 }
                add(Token(kind: .string, text: slice(i + 1, end - 1), line: tokenLine))
                newlines(i, end)
                i = end
                continue
            }
            if c == "\"" || c == "`" {
                if c == "`" { hints.mysql += 1 }
                let end = closing(c, from: i + 1, backslash: mysql && c == "\"")
                let doubled = String(c) + String(c)
                add(Token(kind: .quoted, text: slice(i + 1, end - 1).replacingOccurrences(of: doubled, with: String(c)), line: tokenLine))
                newlines(i, end)
                i = end
                continue
            }
            if c == "$" {
                // `$$` or `$tag$` opens a body that ends at the same tag.
                var k = i + 1
                while k < s.count, k - i <= maxTag, isWord(s[k]), s[k] != "$" { k += 1 }
                if k < s.count, s[k] == "$", k - i <= maxTag, k == i + 1 || isWordStart(s[i + 1]) {
                    let tag = Array(s[i...k])
                    var j = k + 1
                    var found = s.count
                    while j < s.count {
                        if matches(tag, at: j) { found = j; break }
                        j += 1
                    }
                    add(Token(kind: .body, text: slice(k + 1, found), line: tokenLine))
                    let end = min(s.count, found + tag.count)
                    newlines(i, end)
                    i = end
                    continue
                }
            }
            if isWordStart(c) {
                var k = i + 1
                // A word stops where a custom delimiter that starts with a symbol starts (`END$$`).
                let split = delimiter != [";"] && !isWordStart(delimiter[0]) && !("0"..."9").contains(delimiter[0])
                while k < s.count, isWord(s[k]), !split || s[k] != delimiter[0] || !matches(delimiter, at: k) { k += 1 }
                add(Token(kind: .word, text: slice(i, k), line: tokenLine))
                i = k
                continue
            }
            if ("0"..."9").contains(c) {
                var k = i + 1
                while k < s.count, ("0"..."9").contains(s[k]) || s[k] == "." || isWordStart(s[k]) { k += 1 }
                add(Token(kind: .number, text: slice(i, k), line: tokenLine))
                i = k
                continue
            }
            if c == ";", delimiter == [";"] {
                finish()
                i += 1
                continue
            }
            if c == "(" {
                depth += 1
                if depth > maxDepth, !tooLarge { tooLarge = true; current = [] }
            } else if c == ")" {
                depth = max(0, depth - 1)
            }
            add(Token(kind: .symbol, text: String(c), line: tokenLine))
            i += 1
        }
        finish()
        return statements
    }
}
