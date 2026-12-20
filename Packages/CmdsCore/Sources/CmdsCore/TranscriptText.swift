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

    /// The line put where characters were left out: "… 12345 characters not shown …" (digits without separators, so
    /// it is easy to find again; views show it in the reader's language).
    public static func marker(_ omitted: Int) -> String { "… \(omitted) characters not shown …" }

    /// `text` when it has at most `limit` characters; else its start and end with `marker` on a line between them,
    /// together at most `limit` characters (only the marker when `limit` is smaller than it). Characters are grapheme clusters (an emoji, a CRLF stays whole), and a
    /// cut moves to a line break when one is near, so no line is shown half.
    public static func keepingEnds(_ text: String, _ limit: Int) -> String {
        let count = text.count
        guard count > limit else { return text }
        // Room for the marker and its two line breaks (the count of a number with as many digits as `count`).
        let room = max(0, limit - marker(count).count - 2)
        let headCount = Int(Double(room) * headShare)
        let tailCount = room - headCount
        var headEnd = text.index(text.startIndex, offsetBy: headCount)
        var tailStart = text.index(text.endIndex, offsetBy: -tailCount)
        // A line break near the cut: end the start before it, begin the end after it (both breaks are left out, the
        // marker's own stand for them).
        let snap = min(lineSnap, headCount / 4)
        if snap > 0, let lineBreak = text[text.index(headEnd, offsetBy: -snap)..<headEnd].lastIndex(where: \.isNewline) {
            headEnd = lineBreak
        }
        let tailSnap = min(lineSnap, tailCount / 4)
        if tailSnap > 0, let lineBreak = text[tailStart..<text.index(tailStart, offsetBy: tailSnap)].firstIndex(where: \.isNewline) {
            tailStart = text.index(after: lineBreak)
        }
        var gap = text[headEnd..<tailStart]
        if gap.first?.isNewline == true { gap = gap.dropFirst() }
        if gap.last?.isNewline == true { gap = gap.dropLast() }
        return String(text[..<headEnd]) + "\n" + marker(gap.count) + "\n" + String(text[tailStart...])
    }

    /// How many characters `text` lacks: the sum of its markers' counts (0 when it is whole). Only whole lines count.
    public static func omitted(in text: String) -> Int {
        guard text.contains(" characters not shown …") else { return 0 }
        return text.split(whereSeparator: \.isNewline).reduce(0) { $0 + (count(inMarker: $1) ?? 0) }
    }

    /// The count of a marker line ("… 12345 characters not shown …"), nil for any other line.
    public static func count(inMarker line: Substring) -> Int? {
        guard line.hasPrefix("… "), line.hasSuffix(" characters not shown …") else { return nil }
        let digits = line.dropFirst(2).dropLast(" characters not shown …".count)
        guard !digits.isEmpty, digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber) else { return nil }
        return Int(digits)
    }
}
