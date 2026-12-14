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
}
