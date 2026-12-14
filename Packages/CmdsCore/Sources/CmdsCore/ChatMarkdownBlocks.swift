import Foundation

/// An agent reply's block structure for the chat view: fenced code blocks and ATX headings out of the text; the rest
/// keeps its inline Markdown (bold, italic, code, links) and line breaks. Replies use these a lot (code, steps under
/// headings); shown as typed they read as ``` and `##`.
public enum ChatMarkdownBlocks {
    public enum Block: Equatable, Sendable {
        case text(String)
        /// A fenced block's lines without the fences; `language` from the info string (`swift`), nil without one;
        /// `inset` the list items or quote levels it sits in (drawn under their text).
        case code(language: String?, text: String, inset: Int = 0)
        case heading(level: Int, text: String)
        /// A pipe table: the header row, then the body rows, each padded or cut to the header's column count;
        /// `source` is its lines as typed (shown instead when the table is too wide to line up).
        case table(header: [String], alignments: [Alignment], rows: [[String]], source: String)
        case listItem(ListItem)
        /// A block quote's line (`> text`); `level` 1 for `>`, 2 for `> >` or `>>`; empty text for a `>` alone.
        case quote(level: Int, text: String)
    }

    public enum Alignment: Equatable, Sendable { case left, center, right }

    /// A list item: `level` 0 at the margin, one more per nesting; `marker` the number as typed (`3.`) for an
    /// ordered item, nil for a bullet; `checked` for a task item (`- [ ]`, `- [x]`), else nil.
    public struct ListItem: Equatable, Sendable {
        public var level: Int
        public var marker: String?
        public var checked: Bool?
        public var text: String
        /// A later paragraph of the item at `level` (after a blank line, indented to its text): no marker.
        public var continuation = false
    }

    /// An open list item: the column of its marker and of its text.
    struct OpenItem {
        let indent: Int
        let content: Int
    }

    public static func split(_ text: String) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [Substring] = []
        func flushText() {
            guard !paragraph.isEmpty else { return }
            blocks.append(.text(paragraph.joined(separator: "\n")))
            paragraph.removeAll()
        }
        // "\r\n" is one Character in Swift, so CRLF text would not split on "\n" at all.
        let normalized = text.unicodeScalars.contains("\r") ? text.replacingOccurrences(of: "\r\n", with: "\n") : text
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)
        var open: [OpenItem] = [] // the open list items, outermost first
        var i = 0
        while i < lines.count {
            let line = lines[i]
            let blank = line.allSatisfy { $0 == " " || $0 == "\t" }
            let indent = line.prefix { $0 == " " }.count
            let inParagraph = paragraph.last.map { !$0.allSatisfy { $0 == " " || $0 == "\t" } } ?? false
            if let item = listItem(line, open: &open, interruptsParagraph: inParagraph) {
                flushText()
                blocks.append(.listItem(item))
                i += 1
                continue
            }
            // Inside an open list item a `>` line stays part of the item (as typed), so the list goes on.
            if open.isEmpty || indent < open[0].content, let (level, body) = quoteLine(line) {
                flushText()
                open.removeAll()
                if let fence = fence(body[...]) {
                    // A fenced block inside the quote: code, its lines without the quote markers.
                    var code: [String] = []
                    i += 1
                    while i < lines.count, let (inner, text) = quoteLine(lines[i]), inner == level, !closes(text[...], fence: fence) {
                        code.append(text)
                        i += 1
                    }
                    if i < lines.count, let (inner, text) = quoteLine(lines[i]), inner == level, closes(text[...], fence: fence) { i += 1 }
                    blocks.append(.code(language: fence.language, text: code.joined(separator: "\n"), inset: level))
                    continue
                }
                blocks.append(.quote(level: level, text: body.trimmingCharacters(in: .whitespaces)))
                i += 1
                continue
            }
            // Inside an item, block syntax counts from the item's text column.
            let column = open.last { indent >= $0.content }?.content ?? 0
            if let inner = fence(line.dropFirst(column)) {
                let fence = Fence(indent: inner.indent + column, character: inner.character, length: inner.length,
                                  language: inner.language)
                flushText()
                var body: [Substring] = []
                i += 1
                while i < lines.count, !closes(lines[i].dropFirst(min(column, lines[i].prefix { $0 == " " }.count)), fence: inner) {
                    // Content lines lose up to the opening fence's indent (a fence inside a list item).
                    let line = lines[i]
                    body.append(line.dropFirst(min(fence.indent, line.prefix { $0 == " " }.count)))
                    i += 1
                }
                i += 1 // the closing fence (or past the end: an unclosed block runs to the end)
                blocks.append(.code(language: fence.language, text: body.joined(separator: "\n"),
                                    inset: open.filter { indent >= $0.content }.count))
                continue
            }
            if i + 1 < lines.count, heading(line) == nil, let header = cells(line), let alignments = delimiter(lines[i + 1]),
               alignments.count == header.count {
                flushText()
                let start = i
                // With outer bars on the header, rows need them too; a list item, heading, quote or fence ends it.
                let barred = line.trimmingCharacters(in: .whitespaces).hasPrefix("|")
                var rows: [[String]] = []
                i += 2
                while i < lines.count, isRow(lines[i], barred: barred), let row = cells(lines[i]) {
                    rows.append(Array((row + Array(repeating: "", count: header.count)).prefix(header.count)))
                    i += 1
                }
                blocks.append(.table(header: header, alignments: alignments, rows: rows,
                                     source: lines[start..<i].joined(separator: "\n")))
                continue
            }
            if let heading = heading(line), case .heading(_, let title) = heading, !title.isEmpty {
                flushText()
                blocks.append(heading)
                open.removeAll()
            } else if !blank, paragraph.isEmpty, case .listItem(var item) = blocks.last {
                // The item's text goes on (an indented or lazy continuation line).
                item.text += "\n" + line.trimmingCharacters(in: .whitespaces)
                blocks[blocks.count - 1] = .listItem(item)
            } else if !blank, !inParagraph, let level = open.lastIndex(where: { indent >= $0.content }) {
                // A later paragraph of an item, after a blank line.
                flushText()
                open.removeSubrange((level + 1)...)
                blocks.append(.listItem(ListItem(level: level, marker: nil, checked: nil,
                                                 text: line.trimmingCharacters(in: .whitespaces), continuation: true)))
            } else {
                if !blank { open.removeAll() }
                paragraph.append(line)
            }
            i += 1
        }
        flushText()
        return blocks
    }

    struct Fence {
        let indent: Int
        let character: Character
        let length: Int
        let language: String?
    }

    /// ```` ``` ```` or `~~~` (3 or more), at most 3 spaces in; a backtick fence's info string has no backtick.
    static func fence(_ line: Substring) -> Fence? {
        let indent = line.prefix { $0 == " " }.count
        guard indent <= 3 else { return nil }
        let rest = line.dropFirst(indent)
        guard let character = rest.first, character == "`" || character == "~" else { return nil }
        let length = rest.prefix { $0 == character }.count
        guard length >= 3 else { return nil }
        let info = rest.dropFirst(length).trimmingCharacters(in: .whitespaces)
        if character == "`", info.contains("`") { return nil }
        let language = info.split(separator: " ").first.map(String.init)
        return Fence(indent: indent, character: character, length: length, language: language)
    }

    static func closes(_ line: Substring, fence: Fence) -> Bool {
        let indent = line.prefix { $0 == " " }.count
        guard indent <= 3 else { return false }
        let rest = line.dropFirst(indent).trimmingCharacters(in: .whitespaces)
        return rest.count >= fence.length && rest.allSatisfy { $0 == fence.character }
    }

    /// `# Title` … `###### Title` (a space after the marks; closing `#`s dropped).
    static func heading(_ line: Substring) -> Block? {
        let indent = line.prefix { $0 == " " }.count
        guard indent <= 3 else { return nil }
        let rest = line.dropFirst(indent)
        let level = rest.prefix { $0 == "#" }.count
        guard (1...6).contains(level) else { return nil }
        let after = rest.dropFirst(level)
        guard after.isEmpty || after.first == " " || after.first == "\t" else { return nil }
        var title = after.trimmingCharacters(in: .whitespaces)
        if let closing = title.range(of: #"\s+#+$"#, options: .regularExpression) { title.removeSubrange(closing) }
        else if title.allSatisfy({ $0 == "#" }) { title = "" }
        return .heading(level: level, text: title)
    }

    static func isRow(_ line: Substring, barred: Bool) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|") else { return false }
        if barred { return trimmed.hasPrefix("|") }
        if heading(line) != nil || fence(line) != nil || trimmed.hasPrefix(">") { return false }
        return trimmed.range(of: #"^([-*+]|\d+[.)])\s"#, options: .regularExpression) == nil
    }

    /// A table row's cells: split on every `|` but `\\|` (a literal bar; as in GFM, also inside code spans), the
    /// outer bars optional; tabs in a cell become spaces (they would move it to the next tab stop). A line indented
    /// 4 or more spaces is code, not a row.
    static func cells(_ line: Substring) -> [String]? {
        guard line.prefix(while: { $0 == " " }).count <= 3 else { return nil }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|") else { return nil }
        var cells: [String] = []
        var current = ""
        var escaped = false
        for character in trimmed {
            if escaped {
                current.append(character == "|" ? "|" : "\\")
                if character != "|" { current.append(character) }
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "\t" {
                current.append(" ")
            } else if character == "|" {
                cells.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        if escaped { current.append("\\") }
        cells.append(current)
        if trimmed.hasPrefix("|") { cells.removeFirst() }
        if trimmed.hasSuffix("|"), !trimmed.hasSuffix("\\|"), !cells.isEmpty { cells.removeLast() }
        guard !cells.isEmpty else { return nil }
        return cells.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// The row under a table's header: `---`, `:--`, `--:`, `:-:` cells.
    static func delimiter(_ line: Substring) -> [Alignment]? {
        guard let cells = cells(line) else { return nil }
        var alignments: [Alignment] = []
        for cell in cells {
            let dashes = cell.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            guard !dashes.isEmpty, dashes.allSatisfy({ $0 == "-" }) else { return nil }
            let left = cell.hasPrefix(":"), right = cell.hasSuffix(":")
            alignments.append(left && right ? .center : right ? .right : .left)
        }
        return alignments
    }

    /// `- item`, `* item`, `+ item`, `1. item`, `1) item`, a child when indented to its parent's text (at most 3
    /// spaces further); a thematic break (`- - -`, `* * *`) is not an item, nor an ordered item other than `1.` right
    /// after a paragraph line ("Released in\n2026. It was…"). `open` tracks nesting across lines.
    static func listItem(_ line: Substring, open: inout [OpenItem], interruptsParagraph: Bool) -> ListItem? {
        let indent = line.prefix { $0 == " " }.count
        let rest = line.dropFirst(indent)
        guard rest.range(of: #"^([-*+]|\d{1,9}[.)])[ \t]+\S"#, options: .regularExpression) != nil,
              let markerEnd = rest.firstIndex(where: { $0 == " " || $0 == "\t" }) else { return nil }
        let compact = rest.filter { $0 != " " && $0 != "\t" }
        if compact.count >= 3, let first = compact.first, "-*_".contains(first), compact.allSatisfy({ $0 == first }) { return nil }
        let marker = String(rest[..<markerEnd])
        let ordered = marker.first?.isNumber == true
        if interruptsParagraph, ordered, marker.dropLast() != "1" { return nil }
        var kept = open
        while let last = kept.last, indent < last.content { kept.removeLast() }
        guard indent <= (kept.last.map { $0.content + 3 } ?? 3) else { return nil } // deeper: code or a continuation
        let spaces = rest[markerEnd...].prefix { $0 == " " }.count
        open = kept + [OpenItem(indent: indent, content: indent + marker.count + (spaces > 4 ? 1 : max(spaces, 1)))]
        var text = rest[markerEnd...].trimmingCharacters(in: .whitespaces)
        var checked: Bool?
        for (box, value) in [("[ ]", false), ("[x]", true), ("[X]", true)] where text == box || text.hasPrefix(box + " ") {
            checked = value
            text = String(text.dropFirst(box.count)).trimmingCharacters(in: .whitespaces)
            break
        }
        return ListItem(level: kept.count, marker: ordered ? marker : nil, checked: checked, text: text)
    }

    /// `> text` (at most 3 spaces in): its level (`>>`, `> >`) and the text after the markers and one space. The
    /// last marker needs a space or the line's end after it (`>= 3.0`, `>>>` prompts and `>>>>>>> branch` are text).
    static func quoteLine(_ line: Substring) -> (level: Int, text: String)? {
        guard line.prefix(while: { $0 == " " }).count <= 3 else { return nil }
        var rest = line.drop { $0 == " " }
        guard rest.first == ">" else { return nil }
        var level = 0
        var run = 0 // markers in a row without a space
        while rest.first == ">" {
            level += 1
            run += 1
            guard run < 3 else { return nil }
            rest = rest.dropFirst()
            if rest.first == " " {
                rest = rest.dropFirst()
                run = 0
            } else if let next = rest.first, next != ">" {
                return nil
            }
        }
        return (level, String(rest))
    }
}
