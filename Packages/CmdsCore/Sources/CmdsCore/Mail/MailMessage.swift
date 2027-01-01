import Foundation

/// A mail to send (#1443).
public struct MailMessage: Equatable, Sendable {
    public struct Attachment: Equatable, Sendable {
        public var name: String
        /// `image/png`; anything that is not a type is sent as unknown bytes.
        public var type: String
        public var data: Data

        public init(name: String, type: String, data: Data) {
            self.name = name
            self.type = type
            self.data = data
        }
    }

    public enum Problem: Error, Equatable {
        case noRecipient
        /// Not an address, or one with other than ASCII characters (they need an extension few servers have).
        case address(String)
        /// A line break or control character in a header's value: it would add headers of its own.
        case header(String)
    }

    public var from: MailAddress
    public var to: [MailAddress]
    public var cc: [MailAddress] = []
    /// In the envelope only, never in the mail.
    public var bcc: [MailAddress] = []
    public var subject: String
    public var text: String
    public var attachments: [Attachment] = []
    /// The Message-ID this answers, with its brackets, and those before it.
    public var inReplyTo: String?
    public var references: [String] = []

    public init(from: MailAddress, to: [MailAddress], subject: String, text: String) {
        self.from = from
        self.to = to
        self.subject = subject
        self.text = text
    }

    /// Everyone the server is told to deliver to, each once.
    public var recipients: [String] {
        var seen = Set<String>()
        return (to + cc + bcc).map(\.address).filter { seen.insert($0.lowercased()).inserted }
    }

    /// The mail as bytes, lines ended by CR LF. `id` and `boundary` are made by the caller's random numbers: without spaces.
    /// `isDraft`: for the person's own Drafts folder. It may have no recipient yet, and names those under Bcc, who would be lost.
    public func data(date: Date = Date(), id: String = UUID().uuidString, boundary: String = "=_\(UUID().uuidString)",
                     timeZone: TimeZone = .current, isDraft: Bool = false) throws -> Data {
        guard isDraft || !recipients.isEmpty else { throw Problem.noRecipient }
        for address in [from] + to + cc + bcc { try Self.check(address) }
        var head = ""
        func add(_ name: String, _ value: String) { head += "\(name): \(value)\r\n" }
        add("Date", Self.date(date, timeZone: timeZone))
        add("From", try Self.header([from]))
        if !to.isEmpty { add("To", try Self.header(to)) }
        if !cc.isEmpty { add("Cc", try Self.header(cc)) }
        if isDraft, !bcc.isEmpty { add("Bcc", try Self.header(bcc)) }
        guard Self.isPlain(subject) else { throw Problem.header("Subject") }
        add("Subject", MailText.encodeWords(subject))
        add("Message-ID", Self.messageID(id, from: from.address))
        if let inReplyTo {
            guard Self.isID(inReplyTo) else { throw Problem.header("In-Reply-To") }
            add("In-Reply-To", inReplyTo)
        }
        // The newest: a long thread's list would become longer than a header may be.
        let ids = references.suffix(20)
        if !ids.isEmpty {
            guard ids.allSatisfy(Self.isID) else { throw Problem.header("References") }
            add("References", ids.joined(separator: "\r\n "))
        }
        add("MIME-Version", "1.0")
        var out = Data(head.utf8)
        let body = Self.textPart(text)
        guard !attachments.isEmpty else { return out + body }
        out += Data("Content-Type: multipart/mixed; boundary=\"\(boundary)\"\r\n\r\n".utf8)
        out += Data("--\(boundary)\r\n".utf8) + body
        for attachment in attachments {
            out += Data("\r\n--\(boundary)\r\n".utf8) + (try Self.part(attachment))
        }
        return out + Data("\r\n--\(boundary)--\r\n".utf8)
    }

    // MARK: Pieces

    private static func textPart(_ text: String) -> Data {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        let body = Data(lines.joined(separator: "\r\n").utf8)
        let plain = body.allSatisfy { $0 < 0x80 && $0 != 0 } && lines.allSatisfy { $0.utf8.count <= 900 }
        let head = "Content-Type: text/plain; charset=\(plain ? "us-ascii" : "utf-8")\r\nContent-Transfer-Encoding: \(plain ? "7bit" : "base64")\r\n\r\n"
        return Data(head.utf8) + (plain ? body : MailText.base64Lines(body))
    }

    private static func part(_ attachment: Attachment) throws -> Data {
        guard isPlain(attachment.name) else { throw Problem.header("filename") }
        let token = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!#$&^_.+-")
        let kinds = attachment.type.split(separator: "/", omittingEmptySubsequences: false)
        let isType = kinds.count == 2 && kinds.allSatisfy { !$0.isEmpty && $0.count < 100 && $0.unicodeScalars.allSatisfy(token.contains) }
        // Parts inside would be read as the mail's own.
        let type = isType && !["multipart", "message"].contains(kinds[0].lowercased()) ? attachment.type : "application/octet-stream"
        // RFC 2231 is the standard; Gmail and Outlook read it.
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        let encoded = attachment.name.addingPercentEncoding(withAllowedCharacters: safe) ?? "attachment"
        let name = encoded == attachment.name ? "filename=\"\(attachment.name)\"" : numbered(encoded)
        let head = "Content-Type: \(type)\r\nContent-Transfer-Encoding: base64\r\nContent-Disposition: attachment;\r\n \(name)\r\n\r\n"
        return Data(head.utf8) + MailText.base64Lines(attachment.data)
    }

    /// `filename*0*=UTF-8''…; filename*1*=…`: a header's line may not be longer than 998 characters, and should be below 78.
    private static func numbered(_ encoded: String) -> String {
        if encoded.utf8.count <= 60 { return "filename*=UTF-8''\(encoded)" }
        var parts: [String] = []
        var rest = Substring(encoded)
        while !rest.isEmpty {
            var piece = rest.prefix(54)
            // Not in the middle of `%E3`.
            if rest.count > 54, let percent = piece.suffix(2).firstIndex(of: "%") { piece = piece[..<percent] }
            parts.append("filename*\(parts.count)*=\(parts.isEmpty ? "UTF-8''" : "")\(piece)")
            rest = rest[piece.endIndex...]
        }
        return parts.joined(separator: ";\r\n ")
    }

    private static func header(_ addresses: [MailAddress]) throws -> String {
        try addresses.map { address in
            guard let name = address.name, !name.isEmpty else { return address.address }
            guard isPlain(name) else { throw Problem.header(address.address) }
            let encoded = MailText.encodeWords(name)
            guard encoded == name else { return "\(encoded) <\(address.address)>" }
            return "\"\(name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\" <\(address.address)>"
        }.joined(separator: ",\r\n ")
    }

    static func check(_ address: MailAddress) throws {
        let halves = address.address.split(separator: "@", omittingEmptySubsequences: false)
        let forbidden = Set("()<>[]:;,\\\" ".utf8)
        guard halves.count == 2, halves.allSatisfy({ !$0.isEmpty }), address.address.utf8.count <= 254,
              address.address.utf8.allSatisfy({ (0x21...0x7E).contains($0) && !forbidden.contains($0) }) else { throw Problem.address(address.address) }
    }

    private static func isPlain(_ value: String) -> Bool {
        value.unicodeScalars.allSatisfy { $0.value >= 0x20 && !(0x7F..<0xA0).contains($0.value) && $0.value != 0x2028 && $0.value != 0x2029 }
    }

    static func messageID(_ id: String, from address: String) -> String { "<\(id)@\(address.split(separator: "@").last ?? "localhost")>" }

    static func isID(_ value: String) -> Bool {
        value.utf8.count <= 900 && value.first == "<" && value.last == ">" && value.utf8.allSatisfy { (0x21...0x7E).contains($0) }
    }

    static func date(_ date: Date, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return formatter.string(from: date)
    }

    private static let dateReaders = ["d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm Z", "d MMM yy HH:mm:ss Z"].map { format in
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        formatter.isLenient = false
        return formatter
    }

    /// The time of a `Date` header; nil when it is none.
    public static func date(from value: String) -> Date? {
        // Without the day's name and a comment, `GMT` and the like as numbers.
        var text = value.split(separator: "(").first.map(String.init) ?? ""
        if let comma = text.firstIndex(of: ",") { text = String(text[text.index(after: comma)...]) }
        var words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard (4...6).contains(words.count) else { return nil }
        let zones = ["GMT": "+0000", "UT": "+0000", "UTC": "+0000", "Z": "+0000", "EST": "-0500", "EDT": "-0400", "CST": "-0600", "CDT": "-0500",
                     "MST": "-0700", "MDT": "-0600", "PST": "-0800", "PDT": "-0700", "JST": "+0900"]
        if words.count == 4 { words.append("+0000") }
        words[4] = zones[words[4].uppercased()] ?? words[4]
        for formatter in dateReaders {
            if words[2].count == 2, formatter.dateFormat?.contains(" yy ") != true { continue }
            if let date = formatter.date(from: words.prefix(5).joined(separator: " ")) { return date }
        }
        return nil
    }
}
