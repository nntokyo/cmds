import Foundation

/// The last lines of a terminal's text (`cmds read --scrollback`, Find in All Terminals), read from the end (#1361): a history can hold
/// tens of thousands of rows, and turning all of them into text took the main thread for the few lines that were asked for.
public enum TerminalTail {
    /// The last `maxLines` lines of a screen of `total` rows, without the blank lines at its end. `read` gives the text of a range of rows
    /// with wrapped rows joined, nil when it cannot (then the result is nil too).
    public static func text(maxLines: Int, total: Int, read: (ClosedRange<Int>) -> String?) -> String? {
        guard maxLines > 0, total > 0 else { return "" }
        var rows = min(maxLines, total - 1) + 1
        while true {
            let first = max(0, total - rows)
            guard let text = read(first...total - 1) else { return nil }
            var lines = text.components(separatedBy: "\n")
            while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
            // The first line may be the end of one that wraps: it counts only at the top of the screen.
            if first == 0 || lines.count > maxLines { return lines.suffix(maxLines).joined(separator: "\n") }
            // Wrapped rows or blank ones at the end: four times as many, so the reads before the last cost a third of it at most.
            rows = rows > total / 4 ? total : rows * 4
        }
    }
}
