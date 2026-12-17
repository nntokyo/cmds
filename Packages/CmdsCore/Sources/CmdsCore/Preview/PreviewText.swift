import Foundation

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

    /// Whether a sample of a file without a known type is text: no NUL byte, and UTF-8 or one of the other encodings.
    /// A UTF-16 file has NUL bytes in its ASCII part, so its byte order mark decides first.
    public static func looksLikeText(sample data: Data) -> Bool {
        if data.isEmpty { return true }
        if hasUTF16BOM(data) { return other(data, allowCutEnd: true) != nil }
        if data.contains(0) { return false }
        return utf8(data, allowCutEnd: true) != nil || other(data, allowCutEnd: true) != nil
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
        // ISO-2022-JP is 7-bit with escape sequences: only when one is there (ASCII alone is UTF-8 already).
        let candidates: [(String.Encoding, String)] = data.contains(0x1B)
            ? [(.iso2022JP, "ISO-2022-JP")]
            // EUC-JP first: its bytes also decode as Shift_JIS half-width katakana, while Shift_JIS lead bytes
            // 0x81–0x9F are not valid EUC-JP.
            : [(.japaneseEUC, "EUC-JP"), (.shiftJIS, "Shift_JIS")]
        for (encoding, name) in candidates {
            for cut in 0...(allowCutEnd ? 1 : 0) where data.count >= cut {
                if let text = String(data: data.dropLast(cut), encoding: encoding), plausible(text) {
                    return Decoded(text: text, encoding: name)
                }
            }
        }
        return nil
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
}
