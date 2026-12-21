import Foundation

/// Helpers for reading agent JSONL transcripts and shortening their text (`ClaudeHook`, `SubagentTranscript`).
enum TranscriptText {
    /// The lines of the file's last `tailBytes` bytes; nil when the file cannot be read. When the tail does not start
    /// at the beginning of the file, its first line is dropped (probably cut mid-line).
    static func tailLines(path: String, tailBytes: Int) -> [Data.SubSequence]? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        let offset = size > UInt64(tailBytes) ? size - UInt64(tailBytes) : 0
        try? handle.seek(toOffset: offset)
        guard let data = try? handle.readToEnd() else { return nil }
        var lines = data.split(separator: 0x0A)
        if offset > 0, !lines.isEmpty { lines.removeFirst() } // probably cut mid-line
        return lines
    }

    /// The first non-blank line, trimmed of spaces and tabs ("" when there is none).
    static func firstLine(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
        return line.trimmingCharacters(in: .whitespaces)
    }

    /// The first non-blank line of `text`, truncated to `length` characters.
    static func firstLine(_ text: String, maxLength length: Int) -> String {
        truncate(firstLine(text), length)
    }

    /// `text`, or its first `length - 1` characters and "…".
    static func truncate(_ text: String, _ length: Int) -> String {
        text.count <= length ? text : String(text.prefix(length - 1)) + "…"
    }
}

/// A long output shortened to its start and its end (#1028): the end of a command's output is usually what matters
/// (an error, a summary, the result), so it is kept rather than cut away. A line between them says how many
/// characters are not there (`marker`), so a view can tell the output is not whole and say so.
public enum OutputCut {
    /// Share of the kept characters taken from the start; the rest come from the end.
    static let headShare = 0.25
    /// How far a cut may move back (start) or forward (end) to fall on a line break, at most.
    static let lineSnap = 200
    /// Around a marker's text (U+2063 INVISIBLE SEPARATOR), so output that only reads like one (`cat` of an exported
    /// chat) is never taken for one.
    public static let sentinel: Character = "\u{2063}"
    static let words = " characters not shown …"
    /// Room kept for a marker and its two line breaks: one with ten digits.
    static let markerRoom = marker(1_000_000_000).count + 2

    /// The line put where characters were left out: "… 12345 characters not shown …" between two sentinels (digits
    /// without separators; views show it in the reader's language, `replacingMarkers`).
    public static func marker(_ omitted: Int) -> String { "\(sentinel)… \(omitted)\(words)\(sentinel)" }

    /// `text` when it has at most `limit` characters; else its start and end with `marker` on a line between them,
    /// together at most `limit` characters. When `limit` has no room for text beside the marker (under about 37), the
    /// result is the bare marker, which is longer than a `limit` smaller than it (about 30). Characters are
    /// grapheme clusters (an emoji, a CRLF stays whole), and a cut moves to a line break when one is near, so no line
    /// is shown half. Markers already in the left-out part add their counts, so a text cut again (an export, the
    /// phone, output joined from parts) still says how much is missing in all.
    public static func keepingEnds(_ text: String, _ limit: Int) -> String {
        let count = text.count
        guard count > limit else { return text }
        let room = limit - markerRoom
        guard room > 0 else { return marker(omitted(gap: text[...], count: count)) }
        let headCount = Int(Double(room) * headShare)
        let tailCount = room - headCount
        var headEnd = text.index(text.startIndex, offsetBy: headCount), headKept = headCount
        var tailStart = text.index(text.endIndex, offsetBy: -tailCount), tailKept = tailCount
        // A line break near the cut: end the start before it, begin the end after it (the marker's own line breaks
        // show in their place; they count as left out).
        let snap = min(lineSnap, headCount / 4)
        if snap > 0, let lineBreak = text[text.index(headEnd, offsetBy: -snap)..<headEnd].lastIndex(where: \.isNewline) {
            headKept -= text.distance(from: lineBreak, to: headEnd)
            headEnd = lineBreak
        }
        let tailSnap = min(lineSnap, tailCount / 4)
        if tailSnap > 0, let lineBreak = text[tailStart..<text.index(tailStart, offsetBy: tailSnap)].firstIndex(where: \.isNewline) {
            tailKept -= text.distance(from: tailStart, to: lineBreak) + 1
            tailStart = text.index(after: lineBreak)
        }
        // No terminal escape sequence cut in two: the start ends before one it would cut, the end begins after it
        // (else an unfinished colour or link could take the marker and the lines after it when drawn or copied).
        // A start cut between an ST's ESC and its backslash moves to the ST, then once more to its opener (no further:
        // a run of ESCs, binary output, would otherwise walk back through the whole start).
        let hasEscapes = text.utf8.contains(0x1B)
        if hasEscapes, let escape = lastEscape(in: text, before: headEnd, after: text.startIndex),
           sequenceEnd(text, from: escape) > headEnd {
            headKept -= text.distance(from: escape, to: headEnd)
            headEnd = escape
            if text.unicodeScalars[text.unicodeScalars.index(after: escape)] == "\\",
               let opener = lastEscape(in: text, before: headEnd, after: text.startIndex),
               sequenceEnd(text, from: opener) > headEnd {
                headKept -= text.distance(from: opener, to: headEnd)
                headEnd = opener
            }
        }
        if hasEscapes, let escape = lastEscape(in: text, before: tailStart, after: headEnd) {
            var end = sequenceEnd(text, from: escape)
            // Never past the first line break (a sequence before a progress bar's CR runs on to the next LF); one that
            // stopped at a line break (unfinished) leaves it out too, as the snap above does. LF, CRLF and a lone CR
            // here, while sequences themselves end only at LF; a finished one right before a line break also leaves
            // that line break out (an empty line, counted as left out).
            if end > tailStart {
                let through = end < text.endIndex ? text.index(after: end) : end
                if let lineBreak = text[tailStart..<through].firstIndex(where: { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }) {
                    end = text.index(after: lineBreak)
                }
            }
            if end > tailStart {
                tailKept -= text.distance(from: tailStart, to: end)
                tailStart = end
            }
        }
        // The left-out part, counted without a second pass over the text.
        let gap = text[headEnd..<tailStart]
        return String(text[..<headEnd]) + "\n" + marker(omitted(gap: gap, count: count - headKept - tailKept)) + "\n" + String(text[tailStart...])
    }

    /// Longest escape sequence looked at around a cut: a clipboard copy (OSC 52) or an inline image is base64 on one
    /// line, often longer than a link.
    static let escapeWindow = 65_536

    /// The last ESC in the `escapeWindow` characters before `end` (not before `start`) on the line `end` is in: a
    /// sequence ends at a line break (`ChatStyledText.escapeEnd`), so one before the last line break cuts nothing.
    private static func lastEscape(in text: String, before end: String.Index, after start: String.Index) -> String.Index? {
        // Back from `end` one character at a time: a line break near the cut ends the look at once.
        var index = end, steps = 0
        while index > start, steps < escapeWindow {
            index = text.index(before: index)
            steps += 1
            switch text[index] {
            case "\u{1b}": return index
            case "\n", "\r\n": return nil
            default: continue
            }
        }
        return nil
    }

    /// Where the escape sequence at `start` ends, as `ChatStyledText` reads it (at most `escapeWindow` scalars on).
    private static func sequenceEnd(_ text: String, from start: String.Index) -> String.Index {
        // Only the scalars `escapeEnd` can read: up to a line break, the end of a CSI or an introducer's one character.
        var scalars: [Unicode.Scalar] = []
        for scalar in text.unicodeScalars[start...] {
            scalars.append(scalar)
            let count = scalars.count
            if scalar == "\n" || count >= escapeWindow { break }
            if count == 2, !"[]P_^X".unicodeScalars.contains(scalar) { break }
            if count > 2, scalars[1] == "[", (0x40...0x7E).contains(scalar.value) { break }
        }
        let end = text.unicodeScalars.index(start, offsetBy: ChatStyledText.escapeEnd(scalars, at: 0))
        // On a character boundary, rounded down (sequences are ASCII, so this is nearly always `end` itself).
        return end < text.endIndex ? text.index(before: text.index(after: end)) : text.endIndex
    }

    /// How many characters `gap` (`count` long) stands for: a marker in it counts as what it stood for, not as its
    /// own characters and the line breaks around it (those a cut adds).
    private static func omitted(gap: Substring, count: Int) -> Int {
        guard gap.unicodeScalars.contains(sentinel.unicodeScalars.first!) else { return count }
        var total = count
        let lines = lines(gap)
        for (index, line) in lines.enumerated() {
            guard let inner = self.count(inMarker: line) else { continue }
            let breaks = (index > 0 ? 1 : 0) + (index < lines.count - 1 ? 1 : 0)
            total += inner - line.count - breaks
        }
        return total
    }

    /// The lines of a text as markers are told apart: any line break ends one (also CRLF and CR).
    static func lines(_ text: Substring) -> [Substring] {
        text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
    }

    /// How many characters `text` lacks: the sum of its markers' counts (0 when it is whole). Only whole lines count.
    public static func omitted(in text: String) -> Int {
        guard text.unicodeScalars.contains(sentinel.unicodeScalars.first!) else { return 0 }
        return lines(text[...]).reduce(0) { $0 + (count(inMarker: $1) ?? 0) }
    }

    /// The count of a marker line, nil for any other line.
    public static func count(inMarker line: Substring) -> Int? {
        guard line.first == sentinel, line.last == sentinel, line.count > 2 else { return nil }
        let inner = line.dropFirst().dropLast()
        guard inner.hasPrefix("… "), inner.hasSuffix(words) else { return nil }
        let digits = inner.dropFirst(2).dropLast(words.count)
        guard !digits.isEmpty, digits.count <= 18, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(digits)
    }

    /// `text` with each marker line replaced by `transform(count)`; everything else, line breaks included, as it is.
    public static func replacingMarkers(in text: String, _ transform: (Int) -> String) -> String {
        guard text.unicodeScalars.contains(sentinel.unicodeScalars.first!) else { return text }
        var result = ""
        var lineStart = text.startIndex, index = text.startIndex
        func flush(_ end: String.Index) {
            let line = text[lineStart..<end]
            if let count = count(inMarker: line) { result += transform(count) } else { result += line }
        }
        while index < text.endIndex {
            if text[index].isNewline {
                flush(index)
                result.append(text[index])
                lineStart = text.index(after: index)
            }
            index = text.index(after: index)
        }
        flush(text.endIndex)
        return result
    }

    /// `text` with its markers as plain English lines, without the sentinels (an export, a copy for elsewhere).
    public static func plainMarkers(_ text: String) -> String {
        replacingMarkers(in: text) { "… \($0)\(words)" }
    }
}

/// What the chat view shows of a program's output before Show All (#685, #1028): its first lines, at most a number of
/// characters, and which button (if any) shows more.
public struct OutputPreview: Equatable {
    public enum More: Equatable {
        /// Nothing more to show.
        case none
        /// Show all `lines` lines of an output the chat holds whole.
        case all(lines: Int)
        /// Show all `lines` lines the chat kept of a long output (its start and end).
        case kept(lines: Int)
        /// Show `shown` of `lines` lines (too many to draw); `kept`: the chat holds only the output's start and end.
        case some(shown: Int, lines: Int, kept: Bool)
    }

    /// The first lines (and "…" when there are more or a line is cut).
    public let text: String
    /// Lines of the output, without a final line break's empty one.
    public let lines: Int
    public let more: More

    /// `output`'s first `shownLines` lines, at most `maxCharacters` characters of them; `omitted`: characters the
    /// chat left out of it (`OutputCut.omitted`); `maxLines`: the most lines Show All shows.
    public init(_ output: String, omitted: Int, shownLines: Int, maxLines: Int, maxCharacters: Int) {
        var text = Self.firstLines(output, shownLines)
        let charactersCut = text.count > maxCharacters
        if charactersCut { text = String(text.prefix(maxCharacters)) + "\n…" }
        self.text = text
        // UTF-8 bytes: quick on a long output (a CRLF counts once, as its LF).
        var lines = 1 + output.utf8.reduce(0) { $0 + ($1 == 10 ? 1 : 0) }
        if output.hasSuffix("\n") || output.hasSuffix("\r\n") { lines -= 1 }
        self.lines = lines
        more = if lines <= shownLines && !charactersCut {
            .none
        } else if lines > maxLines {
            .some(shown: maxLines, lines: lines, kept: omitted > 0)
        } else if omitted > 0 {
            .kept(lines: lines)
        } else {
            .all(lines: lines)
        }
    }

    /// The lines of `text`; a CRLF ends a line too (one Character in Swift, so not "\n").
    public static func lines(_ text: String) -> [Substring] {
        text.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" }
    }

    /// At most `count` lines of `text` (and "…" when cut).
    public static func firstLines(_ text: String, _ count: Int) -> String {
        var all = lines(text)
        // A final line break adds no line (as `lines` counts them).
        if all.count > 1, all.last?.isEmpty == true { all.removeLast() }
        guard all.count > count else { return text }
        return all.prefix(count).joined(separator: "\n") + "\n…"
    }
}
