import Foundation

/// What an IMAP server says (#1443), as far as cmds uses it. Unknown answers are `other`: servers add their own.
enum IMAPAnswer: Equatable {
    enum Status: String {
        case ok = "OK", no = "NO", bad = "BAD", bye = "BYE", preauth = "PREAUTH"
    }

    /// `A12 OK [CODE …] text`: the end of a command, or untagged (`tag` nil).
    case status(tag: String?, Status, code: [String], text: String)
    /// `+`: go on with what the command announced.
    case goOn(String)
    case capability(Set<String>)
    case folder(MailFolder)
    /// Numbers of the messages found.
    case search([UInt32])
    case exists(Int)
    /// By place in the folder; the places after it move up.
    case expunge(Int)
    case message(place: Int, MailFetched)
    case other

    init(_ answer: MailStream.Answer) {
        let line = answer.line
        if line.hasPrefix("+") {
            self = .goOn(line.dropFirst().trimmingCharacters(in: .whitespaces))
            return
        }
        let words = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
        guard words.count >= 2 else { self = .other; return }
        if let status = Status(rawValue: words[1].uppercased()), words[0] == "*" || words[0].allSatisfy({ $0.isLetter || $0.isNumber }) {
            var text = words.count > 2 ? String(words[2]) : ""
            var code: [String] = []
            if text.first == "[", let end = text.firstIndex(of: "]") {
                code = text[text.index(after: text.startIndex)..<end].split(separator: " ").map(String.init)
                text = text[text.index(after: end)...].trimmingCharacters(in: .whitespaces)
            }
            self = .status(tag: words[0] == "*" ? nil : String(words[0]), status, code: code, text: text.mailWithoutControls)
            return
        }
        guard words[0] == "*" else { self = .other; return }
        self = Self.untagged(Array(IMAPValue.values(answer).dropFirst()))
    }

    private static func untagged(_ values: [IMAPValue]) -> IMAPAnswer {
        guard let first = values.first else { return .other }
        if let number = first.number, values.count > 1 {
            if values[1].isAtom("EXISTS") { return .exists(Int(number)) }
            if values[1].isAtom("EXPUNGE") { return .expunge(Int(number)) }
            if values[1].isAtom("FETCH"), values.count > 2, let items = values[2].items { return .message(place: Int(number), MailFetched(items)) }
            return .other
        }
        if first.isAtom("CAPABILITY") { return .capability(Set(values.dropFirst().compactMap { $0.text?.uppercased() })) }
        if first.isAtom("SEARCH") { return .search(values.dropFirst().compactMap(\.number)) }
        if first.isAtom("LIST") || first.isAtom("XLIST"), values.count >= 4, let flags = values[1].items, let name = values[3].text {
            return .folder(MailFolder(raw: name, delimiter: values[2].text, flags: Set(flags.compactMap { $0.text?.lowercased() })))
        }
        return .other
    }
}

/// A folder of the account.
public struct MailFolder: Equatable, Sendable {
    public enum Use: String, Codable, Sendable {
        case inbox, sent, drafts, archive, trash, junk, all
    }

    /// The name on the wire, for commands.
    let raw: String
    /// For people.
    public let name: String
    /// Between a folder and the one in it; nil: no folders in folders.
    public let delimiter: String?
    public let use: Use?
    /// Only holds other folders.
    public let holdsMessages: Bool

    /// For a saved session: what the server calls it.
    public var savedName: String { raw }

    /// Another folder of the account; `==` also compares what the server says of it, which is not known before it answered.
    public func isAnother(than other: MailFolder?) -> Bool { raw != other?.raw }

    /// Known by its name alone, until the server's list is there.
    public init(savedName: String) { self.init(raw: savedName, delimiter: nil, flags: []) }

    init(raw: String, delimiter: String?, flags: Set<String>) {
        self.raw = raw
        self.delimiter = delimiter
        name = MailFolder.decode(raw).mailWithoutControls
        holdsMessages = flags.isDisjoint(with: ["\\noselect", "\\nonexistent"])
        let uses: [(String, Use)] = [("\\sent", .sent), ("\\drafts", .drafts), ("\\archive", .archive), ("\\trash", .trash), ("\\junk", .junk),
                                     ("\\spam", .junk), ("\\all", .all), ("\\allmail", .all), ("\\inbox", .inbox)]
        use = raw.caseInsensitiveCompare("INBOX") == .orderedSame ? .inbox : uses.first { flags.contains($0.0) }?.1
    }

    /// Folder names are UTF-16 in a base64 of their own, between `&` and `-` (RFC 3501 5.1.3). A name that is not so stays.
    static func decode(_ raw: String) -> String {
        guard raw.contains("&") else { return raw }
        var out = ""
        var rest = Substring(raw)
        while let start = rest.firstIndex(of: "&") {
            out += rest[..<start]
            let after = rest[rest.index(after: start)...]
            guard let end = after.firstIndex(of: "-") else { return out + rest[start...] }
            let code = after[..<end]
            if code.isEmpty {
                out += "&"
            } else {
                let bytes = MailText.base64(Data(code.replacingOccurrences(of: ",", with: "/").utf8))
                guard bytes.count >= 2, bytes.count % 2 == 0, let text = String(data: bytes, encoding: .utf16BigEndian) else { return raw }
                out += text
            }
            rest = after[after.index(after: end)...]
        }
        return out + rest
    }

    static func encode(_ name: String) -> String {
        var out = ""
        var other: [UInt16] = []
        func flush() {
            guard !other.isEmpty else { return }
            let bytes = Data(other.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] })
            out += "&" + bytes.base64EncodedString().replacingOccurrences(of: "=", with: "").replacingOccurrences(of: "/", with: ",") + "-"
            other = []
        }
        for scalar in name.unicodeScalars {
            if (0x20...0x7E).contains(scalar.value) {
                flush()
                out += scalar == "&" ? "&-" : String(scalar)
            } else {
                other += Array(String(scalar).utf16)
            }
        }
        flush()
        return out
    }
}

/// What a FETCH brought of one message.
public struct MailFetched: Equatable, Sendable {
    public var uid: UInt32?
    /// `\Seen`, `\Flagged`; nil: not asked for.
    public var flags: Set<String>?
    public var size: Int?
    /// When it arrived at the server.
    public var received: Date?
    /// By section in capitals: `` (all of it), `HEADER`, `TEXT`, `1.2`.
    public var sections: [String: Data] = [:]
    /// It answers a question for sections, also when the server has nothing for them.
    var hasSections = false

    init(_ items: [IMAPValue]) {
        var index = 0
        while index + 1 < items.count {
            guard let name = items[index].text?.uppercased() else { index += 1; continue }
            let value = items[index + 1]
            index += 2
            switch name {
            case "UID": uid = value.number
            case "FLAGS": flags = Set((value.items ?? []).compactMap(\.text))
            case "RFC822.SIZE": size = value.number.map(Int.init)
            case "INTERNALDATE": received = value.text.flatMap(Self.date)
            default:
                // `BODY[HEADER]<0>`: from the first byte on, when only a part was asked for.
                guard name.hasPrefix("BODY["), let end = name.lastIndex(of: "]") else { continue }
                hasSections = true
                guard let data = value.data else { continue }
                sections[String(name[name.index(name.startIndex, offsetBy: 5)..<end])] = data
            }
        }
    }

    /// `17-Jul-1996 02:44:25 -0700`.
    private static let dates: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "d-MMM-yyyy HH:mm:ss Z"
        return formatter
    }()

    private static func date(_ text: String) -> Date? {
        dates.date(from: text.trimmingCharacters(in: .whitespaces))
    }
}
