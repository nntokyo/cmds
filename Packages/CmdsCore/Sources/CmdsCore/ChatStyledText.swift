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

    /// The text with its escape sequences (and other control characters but tab, line feed and carriage return)
    /// left out, nothing else changed: Markdown an agent wrote, where tabs and long lines must stay as they are.
    /// A sequence ends at a line break (`escapeEnd`), so a string sequence that itself spans lines (an OSC 52 copy
    /// with base64 wrapped at 76 columns) leaves its later lines in as text: accepted, so that one cut off by
    /// `OutputCut` can never take the lines after it (#1143).
    public static func withoutEscapes(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { $0.value < 0x20 && $0 != "\t" && $0 != "\n" && $0 != "\r" || $0.value == 0x7F })
        else { return text }
        let scalars = Array(text.unicodeScalars)
        var result = String.UnicodeScalarView()
        var i = 0
        while i < scalars.count {
            let scalar = scalars[i]
            if scalar.value == 0x1B {
                i = escapeEnd(scalars, at: i)
                continue
            }
            if scalar.value >= 0x20 && scalar.value != 0x7F || scalar == "\t" || scalar == "\n" || scalar == "\r" {
                result.append(scalar)
            }
            i += 1
        }
        return String(result)
    }

    static func lines(_ text: String, overwrite: Bool) -> [StyledRow] {
        segments(text, overwrite: overwrite).map { line in
            var row: StyledRow = ("", [])
            var column = 0
            for segment in line {
                let width = TerminalCells.width(of: segment.text)
                if !segment.style.isPlain, width > 0 {
                    row.runs.append(StyleRun(column: column, length: width, style: segment.style))
                }
                row.text += segment.text
                column += width
            }
            return row
        }
    }

    /// A stretch of a line in one style.
    public struct Segment: Equatable, Sendable {
        public var text: String
        public var style: TerminalStyle
    }

    /// Program output as lines of styled segments (the chat view draws these: no cell columns to map back onto
    /// characters, so a style that starts between a letter and its combining mark cannot shift the rest of the line).
    public static func segments(_ text: String) -> [[Segment]] {
        segments(text, overwrite: true)
    }

    static func segments(_ text: String, overwrite: Bool) -> [[Segment]] {
        guard needsParsing(text) else {
            return text.components(separatedBy: "\n").map { line in
                let cut = cut(line)
                return cut.isEmpty ? [] : [Segment(text: cut, style: .plain)]
            }
        }
        var style = TerminalStyle.plain
        var result: [[Segment]] = []
        for raw in text.components(separatedBy: "\n") {
            var line = Substring(raw)
            if line.hasSuffix("\r") { line = line.dropLast() }
            var pieces = [line]
            if line.contains("\r") {
                if overwrite {
                    // The text after the last carriage return is what stays; the styles set before it still apply.
                    let last = line.lastIndex(of: "\r")!
                    style = styles(escapesOnly(line[..<last]), from: style)
                    pieces = [line[line.index(after: last)...]]
                } else {
                    pieces = line.split(separator: "\r", omittingEmptySubsequences: false)
                }
            }
            for piece in pieces {
                result.append(scan(expandTabs(cut(String(piece))), style: &style))
            }
        }
        return result
    }

    /// One line's segments; `style` carries in and out (SGR); other sequences and control characters are dropped.
    private static func scan(_ line: String, style: inout TerminalStyle) -> [Segment] {
        let scalars = Array(line.unicodeScalars)
        var segments: [Segment] = []
        var current = String.UnicodeScalarView()
        func flush() {
            guard !current.isEmpty else { return }
            if let last = segments.last, last.style == style {
                segments[segments.count - 1].text.unicodeScalars.append(contentsOf: current)
            } else {
                segments.append(Segment(text: String(current), style: style))
            }
            current.removeAll()
        }
        var i = 0
        while i < scalars.count {
            let scalar = scalars[i]
            if scalar.value == 0x1B {
                let end = escapeEnd(scalars, at: i)
                if i + 1 < scalars.count, scalars[i + 1] == "[", scalars[end - 1] == "m" {
                    flush()
                    var sequence = String.UnicodeScalarView()
                    sequence.append(contentsOf: scalars[i..<end])
                    style = styles(String(sequence), from: style)
                }
                i = end
                continue
            }
            if scalar.value >= 0x20, scalar.value != 0x7F { current.append(scalar) }
            i += 1
        }
        flush()
        return segments
    }

    /// The style after the SGR sequences in `escapes`.
    private static func styles(_ escapes: String, from style: TerminalStyle) -> TerminalStyle {
        escapes.isEmpty ? style : TerminalStyledText.parse(escapes, from: style).style
    }

    private static func cut(_ line: String) -> String {
        guard line.utf16.count > maxLineLength else { return line }
        return String(line.prefix(maxLineLength)) + "…"
    }

    /// Where the escape sequence starting at `scalars[start]` (an ESC) ends (the index after it): a CSI at its final
    /// byte, an OSC/DCS/APC/PM/SOS string at BEL or ST (or the end of the text), anything else after one character.
    /// A line break ends any of them unfinished and is never part of one, so a sequence cut off (a long output kept
    /// as its start and end, #1028) cannot take the lines after it.
    static func escapeEnd(_ scalars: [Unicode.Scalar], at start: Int) -> Int {
        var i = start + 1
        guard i < scalars.count, scalars[i] != "\n" else { return i }
        switch scalars[i] {
        case "[":
            // As `TerminalStyledText` reads it: parameters, intermediates, then one final character.
            i += 1
            while i < scalars.count, (0x30...0x3F).contains(scalars[i].value) { i += 1 }
            while i < scalars.count, (0x20...0x2F).contains(scalars[i].value) { i += 1 }
            guard i < scalars.count, scalars[i] != "\n" else { return i }
            return i + 1
        case "]", "P", "_", "^", "X":
            i += 1
            while i < scalars.count {
                if scalars[i].value == 0x07 { return i + 1 }
                if scalars[i].value == 0x1B, i + 1 < scalars.count, scalars[i + 1] == "\\" { return i + 2 }
                if scalars[i] == "\n" { return i }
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
