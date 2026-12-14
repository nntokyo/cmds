import Foundation

/// A file change an agent's tool call makes (Claude Code's Edit, MultiEdit and Write), shown in a chat view as a
/// coloured line diff (#697): removed lines red with "-", added lines green with "+", a few unchanged lines around them.
public struct EditDiff: Equatable, Sendable {
    public struct Change: Equatable, Sendable {
        public var old: String
        public var new: String
    }

    public var changes: [Change]
    /// Write: the whole file is new (shown as added lines).
    public var isNewFile = false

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

    public enum Line: Equatable, Sendable {
        case same(String), removed(String), added(String), gap
    }

    /// Each change as lines: the longest common run of lines kept as "same" (only `context` of them around the changed
    /// ones; a `gap` for the rest), a separator `gap` between changes.
    public var lines: [Line] {
        var result: [Line] = []
        for (index, change) in changes.enumerated() {
            if index > 0 { result.append(.gap) }
            result += Self.lines(old: change.old, new: change.new)
        }
        return result
    }

    static func split(_ text: String) -> [String] {
        text.isEmpty ? [] : text.components(separatedBy: "\n")
    }

    static func lines(old: String, new: String) -> [Line] {
        let a = split(old), b = split(new)
        var all: [Line] = []
        // A longest common subsequence of lines; very long sides fall back to all removed, then all added.
        if a.count * b.count <= 250_000 {
            var table = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
            for i in stride(from: a.count - 1, through: 0, by: -1) {
                for j in stride(from: b.count - 1, through: 0, by: -1) {
                    table[i][j] = a[i] == b[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
                }
            }
            var i = 0, j = 0
            while i < a.count || j < b.count {
                if i < a.count, j < b.count, a[i] == b[j] {
                    all.append(.same(a[i])); i += 1; j += 1
                } else if j < b.count, i == a.count || table[i][j + 1] >= table[i + 1][j] {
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
