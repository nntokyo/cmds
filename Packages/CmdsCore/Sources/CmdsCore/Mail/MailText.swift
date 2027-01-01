import Foundation

/// Bytes of a mail to text and back: character sets, base64, quoted-printable (#1443). A mail is a stranger's data: nothing
/// here fails or traps, what cannot be read becomes replacement characters.
public enum MailText {
    // MARK: Text of a page

    /// The text of an HTML part: lines at its blocks, no styles, no addresses of links or pictures.
    /// `marksQuotes`: lines of a quoted mail begin with "> ", as in a mail without a page.
    static func plain(html: String, marksQuotes: Bool = false) -> String {
        let blocks: Set = ["br", "p", "div", "tr", "li", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "table", "ul", "ol", "hr"]
        var out = "", rest = Substring(html.prefix(1_000_000)), quotes = 0
        func startLine() { if quotes > 0, out.isEmpty || out.last == "\n" { out += "> " } }
        func add(_ text: Substring) {
            // White space of the source is one space; a line begins without one.
            for character in entities(text) {
                if character.isWhitespace, character != "\u{A0}" {
                    if let last = out.last, last != " ", last != "\n" { out.append(" ") }
                } else {
                    startLine()
                    out.append(character == "\u{A0}" ? " " : character)
                }
            }
        }
        while let open = rest.firstIndex(of: "<") {
            add(rest[..<open])
            rest = rest[open...]
            if rest.hasPrefix("<!--") {
                guard let end = rest.range(of: "-->") else { return finished(out) }
                rest = rest[end.upperBound...]
                continue
            }
            let name = rest.dropFirst().drop { $0 == "/" }.prefix(12).prefix { $0.isLetter || $0.isNumber }.lowercased()
            // Before its end is looked for: else each "<" alone looks through all that is left.
            if name.isEmpty { startLine(); out.append("<"); rest = rest.dropFirst(); continue }
            guard let close = rest.firstIndex(of: ">") else { return finished(out) }
            let isEnd = rest.dropFirst().first == "/"
            rest = rest[rest.index(after: close)...]
            if marksQuotes, name == "blockquote" { quotes = max(0, quotes + (isEnd ? -1 : 1)) }
            if !isEnd, ["style", "script", "head", "title"].contains(name) {
                guard let end = rest.range(of: "</\(name)", options: .caseInsensitive) else { return finished(out) }
                rest = rest[end.lowerBound...]
            } else if blocks.contains(name), name == "br" || (!out.isEmpty && !out.hasSuffix("\n")) {
                while out.last == " " { out.removeLast() }
                out.append("\n")
            }
        }
        add(rest)
        return finished(out)
    }

    private static func finished(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private static func entities(_ text: Substring) -> String {
        guard text.contains("&") else { return String(text) }
        let known: [String: Character] = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{A0}"]
        var out = "", rest = text
        while let mark = rest.firstIndex(of: "&") {
            out += rest[..<mark]
            rest = rest[rest.index(after: mark)...]
            let name = rest.prefix(10).prefix { $0 != ";" }
            guard rest.dropFirst(name.count).first == ";" else { out.append("&"); continue }
            let number = name.first != "#" ? nil : name.dropFirst().first.map { $0 == "x" || $0 == "X" } == true ? UInt32(name.dropFirst(2), radix: 16) : UInt32(name.dropFirst())
            if let character = known[String(name)] ?? number.flatMap(Unicode.Scalar.init).map(Character.init) {
                out.append(character)
                rest = rest.dropFirst(name.count + 1)
            } else { out.append("&") }
        }
        return out + rest
    }

    /// The text of `data` in the character set `charset` (its IANA name, as mails write it).
    public static func string(_ data: Data, charset: String?) -> String {
        let name = (charset ?? "").trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'")).lowercased()
        switch name {
        case "", "us-ascii", "ascii", "utf-8", "utf8", "unknown-8bit", "x-unknown", "default":
            // Old Japanese mail programs name no character set. JIS is ASCII to a reader that does not look for its sequences.
            if name != "utf-8", name != "utf8", data.range(of: Data([0x1B, 0x24])) != nil { return japaneseJIS(data) }
            return String(decoding: data, as: UTF8.self)
        case "iso-2022-jp", "iso-2022-jp-1", "iso-2022-jp-2", "iso-2022-jp-3", "iso-2022-jp-ms", "cp50220", "cp50221", "csiso2022jp":
            return japaneseJIS(data)
        case "shift_jis", "shift-jis", "sjis", "x-sjis", "ms_kanji", "windows-31j", "cp932", "ms932":
            // Windows' own Shift_JIS: ① and ㈱ are in mails that say Shift_JIS.
            return read(data) { String(data: $0, encoding: dosJapanese) ?? decode($0, iana: "shift_jis") }
        case "iso-8859-1", "latin1", "windows-1252", "cp1252":
            // As browsers and mail programs do: the quotes and dashes of Windows are in mails that say Latin 1.
            return data.split(separator: 0x0A, omittingEmptySubsequences: false).map {
                String(data: Data($0), encoding: .windowsCP1252) ?? String(data: Data($0), encoding: .isoLatin1) ?? ""
            }.joined(separator: "\n")
        case "gb2312", "gbk", "x-gbk", "cp936":
            // Mails that say GB 2312 use the characters that came later.
            return read(data) { decode($0, iana: "gb18030") }
        default:
            // Two or four bytes a character: no lines to be found in them.
            if name.hasPrefix("utf-16") || name.hasPrefix("utf-32") || name.hasPrefix("ucs-") { return decode(data, iana: name) ?? String(decoding: data, as: UTF8.self) }
            guard CFStringConvertIANACharSetNameToEncoding(name as CFString) != kCFStringEncodingInvalidId else { return String(decoding: data, as: UTF8.self) }
            return read(data) { decode($0, iana: name) }
        }
    }

    private static func japaneseJIS(_ data: Data) -> String {
        read(data) { decode($0, iana: "iso-2022-jp-1") ?? decode($0, iana: "iso-2022-jp") }
    }

    /// All of it, or line by line: one wrong byte must not take the rest with it. The end of a line may be cut off.
    private static func read(_ data: Data, _ decode: (Data) -> String?) -> String {
        if let text = decode(data) { return text }
        // Whoever sent this in UTF-8 named the wrong character set.
        if let text = String(data: data, encoding: .utf8), !text.unicodeScalars.contains("\u{1B}") { return text }
        return data.split(separator: 0x0A, omittingEmptySubsequences: false).map { line -> String in
            if line.allSatisfy({ $0 < 0x80 && $0 != 0x1B }) { return String(decoding: line, as: UTF8.self) }
            for cut in 0..<min(4, line.count + 1) {
                if let text = decode(Data(line.dropLast(cut))) { return cut > 0 ? text + "\u{FFFD}" : text }
            }
            return String(String.UnicodeScalarView(line.map { $0 < 0x80 ? Unicode.Scalar($0) : "\u{FFFD}" }))
        }.joined(separator: "\n")
    }

    private static let dosJapanese = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosJapanese.rawValue)))

    private static func decode(_ data: Data, iana name: String) -> String? {
        let encoding = CFStringConvertIANACharSetNameToEncoding(name as CFString)
        guard encoding != kCFStringEncodingInvalidId else { return nil }
        return String(data: data, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding)))
    }

    // MARK: Transfer encodings

    /// The bytes of a base64 text. Line breaks and other foreign characters are passed over, a cut-off end is kept as far as
    /// it goes, and padding inside (two texts joined) does not end it.
    public static func base64(_ text: Data) -> Data {
        var out = Data(capacity: text.count / 4 * 3 + 3)
        var bits: UInt32 = 0
        var count = 0
        func flush() {
            if count >= 2 { out.append(UInt8(truncatingIfNeeded: bits >> UInt32(count * 6 - 8))) }
            if count == 3 { out.append(UInt8(truncatingIfNeeded: bits >> 2)) }
            bits = 0
            count = 0
        }
        for byte in text {
            let value: UInt32
            switch byte {
            case 0x41...0x5A: value = UInt32(byte) - 0x41
            case 0x61...0x7A: value = UInt32(byte) - 0x61 + 26
            case 0x30...0x39: value = UInt32(byte) - 0x30 + 52
            case 0x2B: value = 62
            case 0x2F: value = 63
            case 0x3D: flush(); continue
            default: continue
            }
            bits = bits << 6 | value
            count += 1
            if count == 4 {
                out.append(UInt8(truncatingIfNeeded: bits >> 16))
                out.append(UInt8(truncatingIfNeeded: bits >> 8))
                out.append(UInt8(truncatingIfNeeded: bits))
                bits = 0
                count = 0
            }
        }
        flush()
        return out
    }

    /// The bytes of a quoted-printable text. `=` before anything but two hexadecimal digits or a line end stays as it is.
    /// `header`: `_` is a space (RFC 2047).
    public static func quotedPrintable(_ text: Data, header: Bool = false) -> Data {
        let bytes = [UInt8](text)
        var out = Data(capacity: bytes.count)
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if byte == 0x5F, header { out.append(0x20); index += 1; continue }
            guard byte == 0x3D else { out.append(byte); index += 1; continue }
            if index + 2 < bytes.count, let high = hex(bytes[index + 1]), let low = hex(bytes[index + 2]) {
                out.append(high << 4 | low)
                index += 3
                continue
            }
            // A soft line break; blanks before the line end were added on the way.
            var end = index + 1
            while end < bytes.count, bytes[end] == 0x20 || bytes[end] == 0x09 { end += 1 }
            if end == bytes.count { break }
            if bytes[end] == 0x0D || bytes[end] == 0x0A {
                if bytes[end] == 0x0D, end + 1 < bytes.count, bytes[end + 1] == 0x0A { end += 1 }
                index = end + 1
                continue
            }
            out.append(byte)
            index += 1
        }
        return out
    }

    private static func hex(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: byte - 0x30
        case 0x41...0x46: byte - 0x41 + 10
        case 0x61...0x66: byte - 0x61 + 10
        default: nil
        }
    }

    /// `data` as base64 in lines of 76 characters, each ended by CR LF.
    static func base64Lines(_ data: Data) -> Data {
        guard !data.isEmpty else { return Data() }
        return data.base64EncodedData(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed]) + Data("\r\n".utf8)
    }

    // MARK: Encoded words (RFC 2047)

    /// A header's value for people: `=?charset?B?…?=` and `=?charset?Q?…?=` decoded. Neighbours of one character set are put
    /// together as bytes first: many programs cut a character, or a JIS sequence, in two.
    public static func decodeWords(_ value: String) -> String {
        guard value.contains("=?") else { return value }
        let bytes = Array(value.utf8)
        var out = ""
        var pending: (charset: String, bytes: Data)?
        var plain = 0       // where the text not yet taken begins
        var index = 0
        var end = 0         // the next "?=" at or after a word's text: looked for once, however many words begin
        func flush() {
            if let words = pending { out += string(words.bytes, charset: words.charset) }
            pending = nil
        }
        while index + 1 < bytes.count {
            guard bytes[index] == 0x3D, bytes[index + 1] == 0x3F, let head = wordHead(bytes, at: index) else { index += 1; continue }
            end = max(end, head.text)
            while end + 1 < bytes.count, bytes[end] != 0x3F || bytes[end + 1] != 0x3D { end += 1 }
            // An encoded word is 75 bytes; many are longer.
            guard end + 1 < bytes.count, end - head.text <= 4096, !bytes[head.text..<end].contains(where: { $0 == 0x0A || $0 == 0x0D }) else { index += 1; continue }
            let content = Data(bytes[head.text..<end])
            let word = head.isBase64 ? base64(content) : quotedPrintable(content, header: true)
            let before = bytes[plain..<index]
            // White space between two encoded words is only there to fold the line.
            if pending == nil || !before.allSatisfy({ $0 == 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D }) {
                flush()
                out += String(decoding: before, as: UTF8.self)
            } else if pending?.charset != head.charset {
                flush()
            }
            var joined = pending?.bytes ?? Data()
            pending = nil // no copy of what is there for each word
            joined.append(word)
            pending = (head.charset, joined)
            index = end + 2
            plain = index
        }
        flush()
        return out + String(decoding: bytes[plain...], as: UTF8.self)
    }

    /// `=?charset?B?` at `start`: where its text begins.
    private static func wordHead(_ bytes: [UInt8], at start: Int) -> (charset: String, isBase64: Bool, text: Int)? {
        let window = bytes[(start + 2)..<min(bytes.count, start + 70)]
        guard let mark = window.firstIndex(of: 0x3F), mark > start + 2, mark + 2 < bytes.count, bytes[mark + 2] == 0x3F else { return nil }
        let name = bytes[(start + 2)..<mark]
        guard name.allSatisfy({ (0x21...0x7E).contains($0) }) else { return nil }
        let kind = bytes[mark + 1] | 0x20
        guard kind == 0x62 || kind == 0x71 else { return nil }
        // `charset*language` (RFC 2231).
        let charset = String(decoding: name.prefix { $0 != 0x2A }, as: UTF8.self).lowercased()
        return (charset, kind == 0x62, mark + 3)
    }

    /// `text` for a header: as it is when it is plain ASCII that no reader takes for an encoded word, else UTF-8 in encoded
    /// words of at most 75 characters, cut between characters.
    static func encodeWords(_ text: String) -> String {
        if text.utf8.allSatisfy({ (0x20...0x7E).contains($0) }), !text.contains("=?") { return text }
        var words: [String] = []
        var chunk = Data()
        for character in text {
            let bytes = Data(String(character).utf8)
            // 45 bytes are 60 characters of base64; `=?UTF-8?B?` and `?=` are 12.
            for piece in stride(from: 0, to: bytes.count, by: 45).map({ bytes.dropFirst($0).prefix(45) }) {
                if chunk.count + piece.count > 45 { words.append(chunk.base64EncodedString()); chunk = Data() }
                chunk.append(piece)
            }
        }
        if !chunk.isEmpty { words.append(chunk.base64EncodedString()) }
        return words.map { "=?UTF-8?B?\($0)?=" }.joined(separator: "\r\n ")
    }
}
