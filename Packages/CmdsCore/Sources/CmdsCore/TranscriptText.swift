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
        if let escape = lastEscape(in: text, before: headEnd, after: text.startIndex),
           sequenceEnd(text, from: escape) > headEnd {
            headKept -= text.distance(from: escape, to: headEnd)
            headEnd = escape
        }
        if let escape = lastEscape(in: text, before: tailStart, after: headEnd) {
            let end = sequenceEnd(text, from: escape)
            if end > tailStart {
                tailKept -= text.distance(from: tailStart, to: end)
                tailStart = end
            }
        }
        // The left-out part, counted without a second pass over the text.
        let gap = text[headEnd..<tailStart]
        return String(text[..<headEnd]) + "\n" + marker(omitted(gap: gap, count: count - headKept - tailKept)) + "\n" + String(text[tailStart...])
    }

    /// Longest escape sequence looked at around a cut (a link's address can be long).
    static let escapeWindow = 2048

    /// The last ESC in the `escapeWindow` characters before `end` (not before `start`).
    private static func lastEscape(in text: String, before end: String.Index, after start: String.Index) -> String.Index? {
        let from = text.index(end, offsetBy: -escapeWindow, limitedBy: start) ?? start
        return text[from..<end].lastIndex(of: "\u{1b}")
    }

    /// Where the escape sequence at `start` ends, as `ChatStyledText` reads it (at most `escapeWindow` scalars on).
    private static func sequenceEnd(_ text: String, from start: String.Index) -> String.Index {
        let scalars = Array(text.unicodeScalars[start...].prefix(escapeWindow))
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
