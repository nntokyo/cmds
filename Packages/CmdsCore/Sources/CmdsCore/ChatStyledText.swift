import Foundation

/// Program output as the chat view shows it (#667): what a terminal would show of it, line by line, with its colours.
/// Tool results and command output keep the ANSI escape sequences the programs printed (test runners, git, linters,
/// Claude Code's own command output); shown as text they read as `[1m`, `[31m`.
///
/// - SGR colours and attributes become style runs (`TerminalStyledText`: 16 and 256 colours, RGB, bold, faint, italic,
///   underline, strikethrough, inverse), and carry over to the next lines until reset, as in a terminal.
/// - Other sequences (cursor moves, OSC titles and links) are removed.
/// - A carriage return inside a line (a progress bar redrawn) keeps the text after the last one; `\r\n` is a newline.
///   In `plain` (prompts, titles) a lone carriage return is a line break instead.
/// - Lines longer than `maxLineLength` are cut.
/// - Tabs become spaces up to the next multiple of 8 columns; other control characters are removed.
/// Run columns are cells (`TerminalCells`: 2 for a wide character) over each line's text.
public enum ChatStyledText {
    /// Whether `text` holds anything `lines` would change (an escape, a carriage return or another control character
    /// but tab and newline).
    public static func needsParsing(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.value < 0x20 && $0 != "\n" && $0 != "\t" || $0.value == 0x7F }
    }

    /// Longest line read (characters); the rest is cut with "…" (a minified file or a log line of megabytes would
    /// keep the main thread busy).
    public static let maxLineLength = 4000

    /// Program output: a carriage return inside a line redraws it, as in a terminal.
    public static func lines(_ text: String) -> [StyledRow] {
        lines(text, overwrite: true)
    }

    /// The text without escape sequences or styles (prompts, titles, notices): a lone carriage return is a line break
    /// here, so no text is lost.
    public static func plain(_ text: String) -> String {
        guard needsParsing(text) else { return text }
        return lines(text, overwrite: false).map(\.text).joined(separator: "\n")
    }

    static func lines(_ text: String, overwrite: Bool) -> [StyledRow] {
        guard needsParsing(text) else { return text.components(separatedBy: "\n").map { (cut($0), []) } }
        var style = TerminalStyle.plain
        var rows: [StyledRow] = []
        for raw in text.components(separatedBy: "\n") {
            var line = Substring(raw)
            if line.hasSuffix("\r") { line = line.dropLast() }
            var pieces = [line]
            if line.contains("\r") {
                if overwrite {
                    // The text after the last carriage return is what stays; the styles set before it still apply.
                    let last = line.lastIndex(of: "\r")!
                    style = TerminalStyledText.parse(escapesOnly(line[..<last]), from: style).style
                    pieces = [line[line.index(after: last)...]]
                } else {
                    pieces = line.split(separator: "\r", omittingEmptySubsequences: false)
                }
            }
            for piece in pieces {
                let parsed = TerminalStyledText.parse(expandTabs(cut(String(piece))), from: style)
                style = parsed.style
                rows.append(parsed.row)
            }
        }
        return rows
    }

    private static func cut(_ line: String) -> String {
        guard line.utf16.count > maxLineLength else { return line }
        return String(line.prefix(maxLineLength)) + "…"
    }

    /// Where the escape sequence starting at `scalars[start]` (an ESC) ends (the index after it): a CSI at its final
    /// byte, an OSC/DCS/APC/PM/SOS string at BEL or ST (or the end of the text), anything else after one character.
    static func escapeEnd(_ scalars: [Unicode.Scalar], at start: Int) -> Int {
        var i = start + 1
        guard i < scalars.count else { return i }
        switch scalars[i] {
        case "[":
            // As `TerminalStyledText` reads it: parameters, intermediates, then one final character.
            i += 1
            while i < scalars.count, (0x30...0x3F).contains(scalars[i].value) { i += 1 }
            while i < scalars.count, (0x20...0x2F).contains(scalars[i].value) { i += 1 }
            return min(i + 1, scalars.count)
        case "]", "P", "_", "^", "X":
            i += 1
            while i < scalars.count {
                if scalars[i].value == 0x07 { return i + 1 }
                if scalars[i].value == 0x1B, i + 1 < scalars.count, scalars[i + 1] == "\\" { return i + 2 }
                i += 1
            }
            return i
        default:
            return i + 1
        }
    }

    /// Only the CSI sequences of `text` (for the styles they set); strings (titles, links) are left out whole.
    private static func escapesOnly(_ text: Substring) -> String {
        let scalars = Array(text.unicodeScalars)
        var result = String.UnicodeScalarView()
        var i = 0
        while i < scalars.count {
            guard scalars[i].value == 0x1B else { i += 1; continue }
            let end = escapeEnd(scalars, at: i)
            if i + 1 < scalars.count, scalars[i + 1] == "[" { result.append(contentsOf: scalars[i..<end]) }
            i = end
        }
        return String(result)
    }

    /// Tabs to spaces up to the next multiple of 8 columns, counting only what is drawn (not escape sequences or other
    /// control characters).
    private static func expandTabs(_ line: String) -> String {
        guard line.contains("\t") else { return line }
        let scalars = Array(line.unicodeScalars)
        var result = String.UnicodeScalarView()
        var column = 0
        var i = 0
        while i < scalars.count {
            let scalar = scalars[i]
            if scalar.value == 0x1B {
                let end = escapeEnd(scalars, at: i)
                result.append(contentsOf: scalars[i..<end])
                i = end
                continue
            }
            if scalar == "\t" {
                let spaces = 8 - column % 8
                result.append(contentsOf: Array(repeating: " ", count: spaces))
                column += spaces
            } else {
                result.append(scalar)
                if scalar.value >= 0x20, scalar.value != 0x7F { column += TerminalCells.width(of: Character(scalar)) }
            }
            i += 1
        }
        return String(result)
    }
}
