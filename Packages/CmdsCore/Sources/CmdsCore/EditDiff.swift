import Foundation

/// A file change an agent's tool call makes (Claude Code's Edit, MultiEdit and Write), shown in a chat view as a
/// coloured line diff (#697): removed lines red with "-", added lines green with "+", a few unchanged lines around them.
public struct EditDiff: Equatable, Sendable {
    public struct Change: Equatable, Sendable {
        public var old: String
        public var new: String
    }

    public let changes: [Change]
    /// Write: the whole file is new (shown as added lines).
    public let isNewFile: Bool
    /// The diff's lines, worked out once (a chat view draws a tool row again and again).
    public let lines: [Line]
    public let added: Int
    public let removed: Int

    public init(changes: [Change], isNewFile: Bool = false) {
        self.changes = changes
        self.isNewFile = isNewFile
        var result: [Line] = []
        for change in changes {
            let next = Self.lines(old: change.old, new: change.new)
            // One gap between changes, not two when the next starts with one.
            if !result.isEmpty, result.last != .gap, next.first != .gap { result.append(.gap) }
            if !result.isEmpty, result.last == .gap, next.first == .gap { result += next.dropFirst() } else { result += next }
        }
        lines = result
        added = result.count { if case .added = $0 { true } else { false } }
        removed = result.count { if case .removed = $0 { true } else { false } }
    }

    /// Longest text kept per side of a change; longer ones are cut (the chat view shows them folded anyway).
    public static let textLimit = 20_000
    /// Unchanged lines shown before and after each run of changed lines.
    public static let context = 2

    /// The change in a tool call's input, nil for other tools.
    public static func from(tool name: String, input: [String: Any]?) -> EditDiff? {
        guard let input else { return nil }
        func cut(_ text: String) -> String { text.count > textLimit ? String(text.prefix(textLimit)) + "\n…" : text }
        switch name {
        case "Edit":
            guard let old = input["old_string"] as? String, let new = input["new_string"] as? String else { return nil }
            return EditDiff(changes: [Change(old: cut(old), new: cut(new))])
        case "MultiEdit":
            let edits = (input["edits"] as? [[String: Any]] ?? []).prefix(50).compactMap { edit -> Change? in
                guard let old = edit["old_string"] as? String, let new = edit["new_string"] as? String else { return nil }
                return Change(old: cut(old), new: cut(new))
            }
            return edits.isEmpty ? nil : EditDiff(changes: Array(edits))
        case "Write":
            guard let content = input["content"] as? String else { return nil }
            return EditDiff(changes: [Change(old: "", new: cut(content))], isNewFile: true)
        default:
            return nil
        }
    }

    /// A change as Codex records it (its `FileChange` item, #593): `add` and `delete` with the file's text, `update` with a
    /// unified diff. nil for a type it does not have yet.
    public static func from(codexChange change: [String: Any]) -> EditDiff? {
        func cut(_ text: String) -> String { text.count > textLimit ? String(text.prefix(textLimit)) + "\n…" : text }
        switch change["type"] as? String {
        case "add":
            return (change["content"] as? String).map { EditDiff(changes: [Change(old: "", new: cut($0))], isNewFile: true) }
        case "delete":
            return (change["content"] as? String).map { EditDiff(changes: [Change(old: cut($0), new: "")]) }
        case "update":
            return (change["unified_diff"] as? String).map { EditDiff(changes: hunks(unified: cut($0))) }
        default:
            return nil
        }
    }

    /// The hunks of a unified diff, each as the lines before and after it. At most 50, as for a MultiEdit.
    static func hunks(unified diff: String) -> [Change] {
        var changes: [(old: [Substring], new: [Substring])] = []
        // Lines end at "\n" only: a "\r" belongs to the line's text ("\r\n" is one Character in Swift).
        for line in diff.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: true).map(Substring.init) {
            if line.hasPrefix("@@") {
                guard changes.count < 50 else { break }
                changes.append(([], []))
                continue
            }
            guard !changes.isEmpty, let mark = line.unicodeScalars.first else { continue } // the file names above the first hunk
            let text = Substring(line.unicodeScalars.dropFirst())
            let last = changes.count - 1
            switch mark {
            case "-": changes[last].old.append(text)
            case "+": changes[last].new.append(text)
            case "\\": continue // "\ No newline at end of file"
            case "…": changes[last].old.append(line); changes[last].new.append(line) // cut here
            default: changes[last].old.append(text); changes[last].new.append(text)
            }
        }
        return changes.map { Change(old: $0.old.map { $0 + "\n" }.joined(), new: $0.new.map { $0 + "\n" }.joined()) }
    }

    public enum Line: Equatable, Sendable {
        case same(String), removed(String), added(String), gap
    }

    /// A file's text as lines: CRLF or CR line ends, no empty line after a final line break, and terminal codes and
    /// other control characters taken out (a file's text must not restyle or blank the chat's lines).
    static func split(_ text: String) -> [String] {
        var text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if text.hasSuffix("\n") { text.removeLast() }
        guard !text.isEmpty else { return [] }
        return text.components(separatedBy: "\n").map { line in
            String(String.UnicodeScalarView(ChatStyledText.withoutEscapes(line).unicodeScalars.filter {
                $0 == "\t" || !($0.properties.generalCategory == .control)
            }))
        }
    }

    static func lines(old: String, new: String) -> [Line] {
        let a = split(old), b = split(new)
        var all: [Line] = []
        // A longest common subsequence of lines; very long sides fall back to all removed, then all added.
        if a.count * b.count <= 250_000 {
            // One flat table of (a.count + 1) × (b.count + 1) lengths.
            let width = b.count + 1
            var table = [Int32](repeating: 0, count: (a.count + 1) * width)
            func at(_ i: Int, _ j: Int) -> Int32 { table[i * width + j] }
            for i in stride(from: a.count - 1, through: 0, by: -1) {
                for j in stride(from: b.count - 1, through: 0, by: -1) {
                    table[i * width + j] = a[i] == b[j] ? at(i + 1, j + 1) + 1 : max(at(i + 1, j), at(i, j + 1))
                }
            }
            var i = 0, j = 0
            while i < a.count || j < b.count {
                if i < a.count, j < b.count, a[i] == b[j] {
                    all.append(.same(a[i])); i += 1; j += 1
                } else if j < b.count, i == a.count || at(i, j + 1) >= at(i + 1, j) {
                    all.append(.added(b[j])); j += 1
                } else {
                    all.append(.removed(a[i])); i += 1
                }
            }
            // Removed lines before added ones within each changed run, as diffs read.
            var ordered: [Line] = [], removed: [Line] = [], added: [Line] = []
            func flush() { ordered += removed + added; removed = []; added = [] }
            for line in all {
                switch line {
                case .removed: removed.append(line)
                case .added: added.append(line)
                default: flush(); ordered.append(line)
                }
            }
            flush()
            all = ordered
        } else {
            all = a.map(Line.removed) + b.map(Line.added)
        }
        // Unchanged lines far from a change become one gap.
        let changed = all.indices.filter { if case .same = all[$0] { return false } else { return true } }
        guard !changed.isEmpty else { return all }
        var keep = Set<Int>()
        for index in changed { keep.formUnion(max(0, index - context)...min(all.count - 1, index + context)) }
        var result: [Line] = []
        for (index, line) in all.enumerated() {
            if keep.contains(index) {
                result.append(line)
            } else if result.last != .gap {
                result.append(.gap)
            }
        }
        return result
    }

    /// The diff as terminal-coloured text (red "-", green "+", dim unchanged lines, "⋯" for gaps), for a chat view's
    /// tool output.
    public var coloredText: String {
        lines.map { line in
            switch line {
            case .same(let text): "\u{1b}[2m  \(text)\u{1b}[0m"
            case .removed(let text): "\u{1b}[31m- \(text)\u{1b}[0m"
            case .added(let text): "\u{1b}[32m+ \(text)\u{1b}[0m"
            case .gap: "\u{1b}[2m  ⋯\u{1b}[0m"
            }
        }.joined(separator: "\n")
    }
}
