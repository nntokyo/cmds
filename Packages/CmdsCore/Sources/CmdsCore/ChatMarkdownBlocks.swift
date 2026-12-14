import Foundation

/// An agent reply's block structure for the chat view: fenced code blocks and ATX headings out of the text; the rest
/// keeps its inline Markdown (bold, italic, code, links) and line breaks. Replies use these a lot (code, steps under
/// headings); shown as typed they read as ``` and `##`.
public enum ChatMarkdownBlocks {
    public enum Block: Equatable, Sendable {
        case text(String)
        /// A fenced block's lines without the fences; `language` from the info string (`swift`), nil without one.
        case code(language: String?, text: String)
        case heading(level: Int, text: String)
        /// A pipe table: the header row, then the body rows, each padded or cut to the header's column count;
        /// `source` is its lines as typed (shown instead when the table is too wide to line up).
        case table(header: [String], alignments: [Alignment], rows: [[String]], source: String)
    }

    public enum Alignment: Equatable, Sendable { case left, center, right }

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
        var i = 0
        while i < lines.count {
            let line = lines[i]
            if let fence = fence(line) {
                flushText()
                var body: [Substring] = []
                i += 1
                while i < lines.count, !closes(lines[i], fence: fence) {
                    // Content lines lose up to the opening fence's indent (a fence inside a list item).
                    let line = lines[i]
                    body.append(line.dropFirst(min(fence.indent, line.prefix { $0 == " " }.count)))
                    i += 1
                }
                i += 1 // the closing fence (or past the end: an unclosed block runs to the end)
                blocks.append(.code(language: fence.language, text: body.joined(separator: "\n")))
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
            } else {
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
}
