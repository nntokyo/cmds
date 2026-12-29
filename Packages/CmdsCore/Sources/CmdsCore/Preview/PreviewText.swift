import Foundation
import UniformTypeIdentifiers

/// Turning a text file's bytes into the text a preview shows (#919): UTF-8 first; else the Japanese encodings older
/// files and Windows tools still write (Shift_JIS, EUC-JP, ISO-2022-JP) and UTF-16 with a byte order mark, so such a
/// file is readable instead of shown as mojibake or as Quick Look's icon.
public enum PreviewText {
    public struct Decoded: Equatable, Sendable {
        public var text: String
        /// The encoding's name when it was not UTF-8 (the preview says so); nil for UTF-8 and for bytes no encoding
        /// read cleanly (then shown as UTF-8 with replacement characters).
        public var encoding: String?
    }

    /// `data` may be the first part of a longer file (`truncated`), so a character may be cut at its end.
    public static func decode(_ data: Data, truncated: Bool = false) -> Decoded {
        // ISO-2022-JP is 7-bit, so it would read as UTF-8 with its escape sequences showing.
        if hasISO2022Escape(data), let decoded = other(data, allowCutEnd: truncated) { return decoded }
        if let text = utf8(data, allowCutEnd: truncated) { return Decoded(text: stripBOM(text), encoding: nil) }
        if let decoded = other(data, allowCutEnd: truncated) { return decoded }
        return Decoded(text: String(decoding: data, as: UTF8.self), encoding: nil)
    }

    /// Whether macOS knows files of this kind as plain text, such as source code; nothing is read. Not RTF, which only a word processor
    /// should open.
    public static func isTextType(fileExtension: String) -> Bool {
        guard !fileExtension.isEmpty, let type = UTType(filenameExtension: fileExtension) else { return false }
        return type.conforms(to: .text) && !type.conforms(to: .rtf)
    }

    /// Whether a sample of a file without a known type is text: no NUL byte, and UTF-8 or one of the other encodings.
    /// A UTF-16 file has NUL bytes in its ASCII part, so its byte order mark decides first.
    public static func looksLikeText(sample data: Data) -> Bool {
        if data.isEmpty { return true }
        if hasUTF16BOM(data) { return other(data, allowCutEnd: true) != nil }
        if data.contains(0) { return false }
        return utf8(data, allowCutEnd: true) != nil || other(data, allowCutEnd: true) != nil
    }

    /// Whether the file at `path` starts as text does (`looksLikeText`); an empty one is text, one that cannot be read is not.
    public static func isTextFile(atPath path: String) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        do {
            return looksLikeText(sample: try handle.read(upToCount: 8192) ?? Data()) // nil: at the end already
        } catch {
            return false
        }
    }

    private static func utf8(_ data: Data, allowCutEnd: Bool) -> String? {
        // A multi-byte character may be cut at the end of a sample: up to 3 bytes of it.
        for cut in 0...(allowCutEnd ? 3 : 0) where data.count >= cut {
            if let text = String(data: data.dropLast(cut), encoding: .utf8) { return text }
        }
        return nil
    }

    /// ESC $ B, ESC $ @ or ESC ( J: ISO-2022-JP switching to JIS X 0208 or JIS X 0201 Roman.
    private static func hasISO2022Escape(_ data: Data) -> Bool {
        let bytes = [UInt8](data.prefix(64 * 1024))
        guard bytes.count >= 3 else { return false }
        for i in 0..<(bytes.count - 2) where bytes[i] == 0x1B {
            if (bytes[i + 1] == 0x24 && (bytes[i + 2] == 0x42 || bytes[i + 2] == 0x40)) || (bytes[i + 1] == 0x28 && bytes[i + 2] == 0x4A) {
                return true
            }
        }
        return false
    }

    private static func hasUTF16BOM(_ data: Data) -> Bool {
        data.count >= 2 && ((data[data.startIndex] == 0xFF && data[data.startIndex + 1] == 0xFE)
            || (data[data.startIndex] == 0xFE && data[data.startIndex + 1] == 0xFF))
    }

    private static func other(_ data: Data, allowCutEnd: Bool) -> Decoded? {
        if hasUTF16BOM(data) {
            let even = allowCutEnd && data.count % 2 == 1 ? data.dropLast() : data
            return String(data: even, encoding: .utf16).map { Decoded(text: stripBOM($0), encoding: "UTF-16") }
        }
        // NUL bytes without a byte order mark: UTF-16 or binary, never one of the Japanese encodings.
        if data.contains(0) { return nil }
        if hasISO2022Escape(data) {
            // An escape sequence cut at the end of a first part: up to its 3 bytes.
            for cut in 0...(allowCutEnd ? 3 : 0) where data.count >= cut {
                if let text = String(data: data.dropLast(cut), encoding: .iso2022JP), plausible(text) {
                    return Decoded(text: text, encoding: "ISO-2022-JP")
                }
            }
            return nil
        }
        // Foundation's decoders accept bytes no Japanese text has (a Latin-1 "é" followed by a letter reads as a
        // kanji), so the byte structure decides first; a character cut at the end is allowed, as a file being
        // written (a live log) often ends in one. EUC-JP first: its bytes also fit Shift_JIS half-width katakana.
        let bytes = [UInt8](data)
        if let end = eucJPLength(bytes), let text = String(data: data.prefix(end), encoding: .japaneseEUC), plausible(text) {
            return Decoded(text: text, encoding: "EUC-JP")
        }
        if let end = shiftJISLength(bytes), let text = String(data: data.prefix(end), encoding: .shiftJIS), plausible(text) {
            return Decoded(text: text, encoding: "Shift_JIS")
        }
        return nil
    }

    /// How many leading bytes are well-formed EUC-JP with at least one two-byte character (the rest: one character
    /// cut at the end); nil when a byte does not fit.
    static func eucJPLength(_ b: [UInt8]) -> Int? {
        var i = 0, pairs = 0
        func inRange(_ k: Int, _ lo: UInt8, _ hi: UInt8) -> Bool? { k < b.count ? (b[k] >= lo && b[k] <= hi) : nil }
        while i < b.count {
            let c = b[i]
            let width: Int
            let ok: Bool?
            switch c {
            case 0x00...0x7F: i += 1; continue
            case 0x8E: width = 2; ok = inRange(i + 1, 0xA1, 0xDF)
            case 0x8F: width = 3; ok = inRange(i + 1, 0xA1, 0xFE).flatMap { $0 ? inRange(i + 2, 0xA1, 0xFE) : false }
            case 0xA1...0xFE: width = 2; ok = inRange(i + 1, 0xA1, 0xFE)
            default: return nil
            }
            switch ok {
            case true?: i += width; pairs += 1
            case false?: return nil
            case nil: return pairs > 0 ? i : nil // cut at the end
            }
        }
        return pairs > 0 ? i : nil
    }

    /// The same for Shift_JIS. Half-width katakana alone (0xA1–0xDF, also every Latin-1 letter) is no evidence: it
    /// takes one two-byte character.
    static func shiftJISLength(_ b: [UInt8]) -> Int? {
        var i = 0, pairs = 0
        while i < b.count {
            let c = b[i]
            switch c {
            case 0x00...0x7F, 0xA1...0xDF: i += 1
            case 0x81...0x9F, 0xE0...0xFC:
                guard i + 1 < b.count else { return pairs > 0 ? i : nil } // cut at the end
                let t = b[i + 1]
                guard (0x40...0x7E).contains(t) || (0x80...0xFC).contains(t) else { return nil }
                i += 2; pairs += 1
            default: return nil
            }
        }
        return pairs > 0 ? i : nil
    }

    /// Shift_JIS decodes almost any byte string; a real Japanese text has no C1 controls or private-use characters
    /// and some kana or kanji.
    private static func plausible(_ text: String) -> Bool {
        var japanese = 0
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x80...0x9F, 0xE000...0xF8FF: return false
            case 0x3040...0x30FF, 0x4E00...0x9FFF, 0xFF61...0xFF9F: japanese += 1
            default: break
            }
        }
        return japanese > 0
    }

    private static func stripBOM(_ text: String) -> String {
        text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
    }

    /// Tags are worth colouring in it.
    public static func isMarkup(_ path: String) -> Bool {
        ["html", "htm", "xhtml", "xml", "svg", "plist", "vue", "storyboard", "xib"].contains((path as NSString).pathExtension.lowercased())
    }
}
