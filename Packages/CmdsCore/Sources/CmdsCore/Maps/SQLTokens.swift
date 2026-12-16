import Foundation

/// SQL text as statements of tokens, for `SQLDDL` (#855, maps-detail.md Phase 2 "SQLDDL"). Strings (`'…'` with
/// doubled quotes, `E'…'` with backslashes), quoted names (`"…"`, `` `…` ``), dollar-quoted bodies (`$$…$$`,
/// `$tag$…$tag$`), `--`, `#` and nested `/* */` comments, and MySQL's `DELIMITER` are read so that a `;` inside them
/// never ends a statement. Nothing is run.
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
        /// Parentheses nested deeper than `maxDepth`: the statement is not read.
        var tooDeep: Bool
    }

    static let maxDepth = 256

    /// The statements of `text`, empty ones left out.
    static func statements(_ text: String) -> [Statement] {
        let s = Array(text.unicodeScalars)
        var i = 0, line = 1
        var statements: [Statement] = []
        var current: [Token] = []
        var start = 1, depth = 0, tooDeep = false
        var delimiter: [Unicode.Scalar] = [";"]

        func finish() {
            if !current.isEmpty { statements.append(Statement(tokens: current, line: start, tooDeep: tooDeep)) }
            current = []
            depth = 0
            tooDeep = false
        }
        func at(_ k: Int) -> Unicode.Scalar? { k < s.count ? s[k] : nil }
        func isWordStart(_ c: Unicode.Scalar) -> Bool { c == "_" || c.properties.isAlphabetic }
        func isWord(_ c: Unicode.Scalar) -> Bool { isWordStart(c) || ("0"..."9").contains(c) || c == "$" }
        func newlines(_ from: Int, _ to: Int) { for k in from..<min(to, s.count) where s[k] == "\n" { line += 1 } }
        /// Index just past the closing `quote`, a doubled quote standing for one; `backslash`: `\` escapes too.
        func closing(_ quote: Unicode.Scalar, from: Int, backslash: Bool = false) -> Int {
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
            out.append(contentsOf: s[from..<min(to, s.count)])
            return String(out)
        }

        while i < s.count {
            let c = s[i]
            if c == "\n" { line += 1; i += 1; continue }
            if c.properties.isWhitespace { i += 1; continue }
            if current.isEmpty { start = line }
            // MySQL: `DELIMITER //` at the start of a statement sets what ends one, up to the end of the line.
            if current.isEmpty, c == "D" || c == "d", i + 9 < s.count,
               slice(i, i + 9).caseInsensitiveCompare("DELIMITER") == .orderedSame, s[i + 9] == " " || s[i + 9] == "\t" {
                var k = i + 9
                while k < s.count, s[k] == " " || s[k] == "\t" { k += 1 }
                var end = k
                while end < s.count, s[end] != "\n", s[end] != "\r", s[end] != " ", s[end] != "\t" { end += 1 }
                if end > k { delimiter = Array(s[k..<end]) }
                while end < s.count, s[end] != "\n" { end += 1 }
                i = end
                continue
            }
            if delimiter != [";"], i + delimiter.count <= s.count, Array(s[i..<(i + delimiter.count)]) == delimiter {
                finish()
                i += delimiter.count
                continue
            }
            // psql meta-commands (`\restrict …` in pg_dump 16 output, `\connect`) are lines of their own.
            if current.isEmpty, c == "\\" {
                while i < s.count, s[i] != "\n" { i += 1 }
                continue
            }
            // Comments.
            if (c == "-" && at(i + 1) == "-") || c == "#" {
                while i < s.count, s[i] != "\n" { i += 1 }
                continue
            }
            if c == "/", at(i + 1) == "*" {
                var nested = 0, k = i
                while k < s.count {
                    if s[k] == "/", at(k + 1) == "*" { nested += 1; k += 2; continue }
                    if s[k] == "*", at(k + 1) == "/" { nested -= 1; k += 2; if nested == 0 { break }; continue }
                    k += 1
                }
                newlines(i, k)
                i = k
                continue
            }
            let tokenLine = line
            if c == "'" {
                // `E'…'`: the word before is the prefix and backslashes escape.
                let escaped = current.last.map { $0.kind == .word && $0.text.caseInsensitiveCompare("E") == .orderedSame } ?? false
                let end = closing("'", from: i + 1, backslash: escaped)
                current.append(Token(kind: .string, text: slice(i + 1, max(i + 1, end - 1)), line: tokenLine))
                newlines(i, end)
                i = end
                continue
            }
            if c == "\"" || c == "`" {
                let end = closing(c, from: i + 1)
                let raw = slice(i + 1, max(i + 1, end - 1))
                let doubled = String(c) + String(c)
                current.append(Token(kind: .quoted, text: raw.replacingOccurrences(of: doubled, with: String(c)), line: tokenLine))
                newlines(i, end)
                i = end
                continue
            }
            if c == "$" {
                // `$$` or `$tag$` opens a body that ends at the same tag.
                var k = i + 1
                while k < s.count, isWord(s[k]), s[k] != "$" { k += 1 }
                if k < s.count, s[k] == "$", k == i + 1 || isWordStart(s[i + 1]) {
                    let tag = Array(s[i...k])
                    var j = k + 1
                    var found = s.count
                    while j + tag.count <= s.count {
                        if s[j] == "$", Array(s[j..<(j + tag.count)]) == tag { found = j; break }
                        j += 1
                    }
                    current.append(Token(kind: .body, text: slice(k + 1, found), line: tokenLine))
                    let end = min(s.count, found + tag.count)
                    newlines(i, end)
                    i = end
                    continue
                }
            }
            if isWordStart(c) {
                var k = i + 1
                while k < s.count, isWord(s[k]) { k += 1 }
                current.append(Token(kind: .word, text: slice(i, k), line: tokenLine))
                i = k
                continue
            }
            if ("0"..."9").contains(c) {
                var k = i + 1
                while k < s.count, ("0"..."9").contains(s[k]) || s[k] == "." || isWordStart(s[k]) { k += 1 }
                current.append(Token(kind: .number, text: slice(i, k), line: tokenLine))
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
                if depth > maxDepth { tooDeep = true }
            } else if c == ")" {
                depth = max(0, depth - 1)
            }
            current.append(Token(kind: .symbol, text: String(c), line: tokenLine))
            i += 1
        }
        finish()
        return statements
    }
}
