import Foundation

/// A mail, or a part of one: its header and either its bytes or the parts in it (#1443).
public struct MailPart: Sendable {
    /// A mail of more parts, or parts in parts, was made to do harm: the rest stays one block of bytes.
    static let maxDepth = 20
    static let maxParts = 1000

    public let headers: MailHeaders
    /// `text/plain` and so on, in small letters.
    public let type: String
    let typeParameters: [String: String]
    let disposition: MailParameters?
    /// As they came, still in the transfer encoding.
    let raw: Data
    public private(set) var parts: [MailPart] = []
    /// It has more parts than are read.
    private var isCut = false

    /// Reads a whole mail.
    public init(_ data: Data) {
        var budget = Self.maxParts
        self.init(data, depth: 0, standard: "text/plain", budget: &budget)
    }

    private init(_ data: Data, depth: Int, standard: String, budget: inout Int) {
        var bodyStart = data.endIndex
        headers = MailHeaders(data, end: &bodyStart)
        raw = data[bodyStart...]
        let content = MailParameters(headers["Content-Type"] ?? standard)
        let isType = content.value.split(separator: "/", omittingEmptySubsequences: false).count == 2
        type = isType ? content.value : standard
        typeParameters = content.parameters
        disposition = headers["Content-Disposition"].map(MailParameters.init)
        guard type.hasPrefix("multipart/"), depth < Self.maxDepth, let boundary = typeParameters["boundary"], !boundary.isEmpty, boundary.utf8.count <= 200 else { return }
        for piece in Self.split(raw, boundary: boundary) {
            guard budget > 0 else { isCut = true; return }
            budget -= 1
            parts.append(MailPart(piece, depth: depth + 1, standard: type == "multipart/digest" ? "message/rfc822" : "text/plain", budget: &budget))
        }
    }

    /// The pieces between the lines `--boundary`; without the closing one (a cut-off mail) up to the end.
    private static func split(_ data: Data, boundary: String) -> [Data] {
        let mark = Data("--\(boundary)".utf8)
        var pieces: [Data] = []
        var start: Data.Index?
        var line = data.startIndex
        while line < data.endIndex {
            let newline = data[line...].firstIndex(of: 0x0A) ?? data.endIndex
            let next = newline < data.endIndex ? data.index(after: newline) : newline
            if data[line..<newline].starts(with: mark) {
                let after = data[line..<newline].dropFirst(mark.count)
                let closes = after.starts(with: [0x2D, 0x2D])
                if closes || after.allSatisfy({ $0 == 0x20 || $0 == 0x09 || $0 == 0x0D }) {
                    if let start { pieces.append(data[start..<endOfPiece(data, from: start, mark: line)]) }
                    start = nil
                    if closes || pieces.count > maxParts { return pieces }
                    start = next
                }
            }
            line = next
        }
        if let start, start < data.endIndex { pieces.append(data[start...]) }
        return pieces
    }

    /// The line end before a boundary belongs to the boundary.
    private static func endOfPiece(_ data: Data, from start: Data.Index, mark: Data.Index) -> Data.Index {
        var end = mark
        if end > start, data[data.index(before: end)] == 0x0A { end = data.index(before: end) }
        if end > start, data[data.index(before: end)] == 0x0D { end = data.index(before: end) }
        return end
    }

    // MARK: Content

    /// Its bytes, decoded.
    public var data: Data {
        switch (headers["Content-Transfer-Encoding"] ?? "").trimmingCharacters(in: .whitespaces).lowercased() {
        case "base64": MailText.base64(raw)
        case "quoted-printable": MailText.quotedPrintable(raw)
        default: Data(raw)
        }
    }

    /// The text of a `text/…` part, line ends as `\n`.
    public var text: String {
        let text = MailText.string(data, charset: typeParameters["charset"]).replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        guard type == "text/plain", typeParameters["format"]?.lowercased() == "flowed" else { return text }
        return Self.unflowed(text, deletesSpace: typeParameters["delsp"]?.lowercased() == "yes")
    }

    /// `Content-ID` without its brackets: what the HTML's `cid:` pictures name.
    public var contentID: String? {
        headers["Content-ID"]?.trimmingCharacters(in: CharacterSet(charactersIn: " \t<>"))
    }

    /// The name to save it under, safe for a folder; nil when it has none.
    public var fileName: String? {
        guard let name = disposition?.parameters["filename"] ?? typeParameters["name"] else { return nil }
        return Self.safeFileName(MailText.decodeWords(name))
    }

    var isAttachment: Bool {
        if disposition?.value == "attachment" { return true }
        if parts.isEmpty, type == "text/plain" || type == "text/html" { return fileName != nil && disposition?.value != "inline" }
        return parts.isEmpty && !type.hasPrefix("multipart/")
    }

    /// Paragraphs put together again that were cut into lines for sending (RFC 3676).
    static func unflowed(_ text: String, deletesSpace: Bool) -> String {
        var out: [String] = []
        var open: (depth: Int, text: String)?
        func close() {
            if let line = open { out.append(String(repeating: ">", count: line.depth) + (line.depth > 0 ? " " : "") + line.text) }
            open = nil
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let quote = line.prefix { $0 == ">" }
            var content = line.dropFirst(quote.count)
            // Stuffed: a space before a line that begins with a space, ">" or "From ".
            if content.first == " " { content = content.dropFirst() }
            let flows = content.last == " " && content != "-- "
            let piece = flows && deletesSpace ? String(content.dropLast()) : String(content)
            if open?.depth == quote.count, content != "-- " { open?.text += piece } else { close(); open = (quote.count, piece) }
            if !flows { close() }
        }
        close()
        return out.joined(separator: "\n")
    }

    /// A name that stays in the folder it is saved to and shows its real ending.
    static func safeFileName(_ name: String) -> String {
        var clean = name.mailWithoutControls.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: "\\", with: "_").trimmingCharacters(in: .whitespaces)
        clean = String(clean.drop { $0 == "." })
        if clean.utf8.count > 200 {
            // The end stays: it says what the file is.
            var ending = clean.lastIndex(of: ".").map { String(clean[$0...]) } ?? ""
            if ending.utf8.count > 20 { ending = "" }
            var stem = ""
            for character in clean {
                guard stem.utf8.count + String(character).utf8.count + ending.utf8.count <= 200 else { break }
                stem.append(character)
            }
            clean = stem + ending
        }
        return clean.isEmpty ? "attachment" : clean
    }

    // MARK: The whole mail

    /// What a mail shows: its text, its HTML, and the rest as files.
    public struct Content: Sendable {
        public var text: String?
        public var html: String?
        /// In the order of the mail; pictures that only the HTML shows (`cid:`) are among them.
        public var attachments: [MailPart] = []
        /// Parts could not be told apart or were too many: something is missing, or shown as it came.
        public var isIncomplete = false
    }

    public var content: Content {
        var out = Content()
        let body = collect(into: &out)
        (out.text, out.html) = (body.text, body.html)
        return out
    }

    /// What a person has to see of one part. Attachments and what is missing go into `out`.
    ///
    /// Only the parts of `multipart/alternative` say the same thing, of which one is enough. All others follow each other: a text before or
    /// after an HTML part (a list's footer, a gateway's note, or the message itself) is shown too.
    private func collect(into out: inout Content) -> (text: String?, html: String?) {
        if isCut { out.isIncomplete = true }
        guard parts.isEmpty else {
            let bodies = parts.map { $0.collect(into: &out) }.filter { $0.text != nil || $0.html != nil }
            guard type != "multipart/alternative" else {
                func says(_ text: String?) -> Bool { text?.contains { !$0.isWhitespace } == true }
                // The last is the best one.
                let html = bodies.last { says($0.html) }?.html ?? bodies.last { $0.html != nil && !bodies.contains { says($0.text) } }?.html
                return (bodies.first { $0.html == nil && says($0.text) }?.text ?? bodies.first { says($0.text) }?.text, html)
            }
            let hasText = bodies.contains { $0.text != nil }, hasHTML = bodies.contains { $0.html != nil }
            return (hasText ? bodies.map { $0.text ?? MailText.plain(html: $0.html ?? "") }.joined(separator: "\n") : nil,
                    hasHTML ? bodies.map { $0.html ?? "<pre>\(PreviewHTML.escape($0.text ?? ""))</pre>" }.joined(separator: "\n") : nil)
        }
        if type.hasPrefix("multipart/") {
            // No boundary, a wrong one, or too deep: better its raw text than an empty mail.
            out.isIncomplete = true
            return (MailText.string(Data(raw), charset: nil), nil)
        }
        if isAttachment {
            out.attachments.append(self)
            return (nil, nil)
        }
        return type == "text/html" ? (nil, text) : type == "text/plain" ? (text, nil) : (nil, nil)
    }
}
