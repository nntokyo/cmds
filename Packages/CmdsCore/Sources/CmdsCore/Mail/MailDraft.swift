import Foundation

/// A mail that is written and not sent yet, or perhaps sent (#1445). It is on the Mac from the first word on.
public struct MailDraft: Codable, Equatable, Identifiable, Sendable {
    public enum State: String, Codable, Sendable {
        case writing
        /// The server is being told. Found at a start: cmds ended meanwhile, see `perhapsSent`.
        case sending
        /// The connection ended before the server's answer. Never sent again by itself.
        case perhapsSent
        /// Only the copy in the Sent folder is missing.
        case sent
    }

    public struct File: Codable, Equatable, Identifiable, Sendable {
        /// Its name in the draft's folder.
        public var id: UUID
        public var name: String
        public var type: String
        public var size: Int
    }

    public var id = UUID()
    public var account: UUID
    /// As typed: `Taro <taro@a.example>, b@b.example`.
    public var to = ""
    public var cc = ""
    public var bcc = ""
    public var subject = ""
    public var text = ""
    public var files: [File] = []
    /// Names of files that were chosen and are not in it, until the person has taken note.
    public var missing: [String]?
    public var inReplyTo: String?
    public var references: [String] = []
    public var changed = Date()
    public internal(set) var state = State.writing
    /// Of the mail itself, given once: sent again by a person after `perhapsSent`, the receiver's server can tell it is the same.
    public internal(set) var messageID: String?
    var sentAt: Date?

    public init(account: UUID) { self.account = account }

    // MARK: Answers

    public enum Answer: Equatable, Sendable { case sender, all, forward }

    static let maxQuoted = 200_000

    /// The words around a quoted mail, in the person's language.
    public struct Words: Sendable {
        /// "On … Taro wrote:"
        public var wrote: String
        /// The lines above a forwarded mail: "---------- Forwarded message ----------", "From: …".
        public var forwarded: String

        /// "[The mail was longer.]"
        public var shortened: String

        public init(wrote: String, forwarded: String, shortened: String) {
            self.shortened = shortened
            self.wrote = wrote
            self.forwarded = forwarded
        }
    }

    /// An answer to `mail`, or `mail` for someone else. `own`: the account's addresses, which get no copy.
    public init(_ answer: Answer, to mail: MailPart, account: MailAccount, own: Set<String> = [], words: Words) {
        self.init(account: account.id)
        let own = Set((own + [account.address]).map { $0.lowercased() })
        let from = MailAddress.list(mail.headers["From"] ?? "")
        let answerTo = MailAddress.list(mail.headers["Reply-To"] ?? "")
        let receivers = MailAddress.list(mail.headers["To"] ?? "")
        // To a mail of one's own: to those it went to.
        // Not one that asks for its answer elsewhere: a form on a website writes in one's own name, for a customer.
        let isOwn = !from.isEmpty && (from + answerTo).allSatisfy { own.contains($0.address.lowercased()) }
        let target = isOwn ? receivers : answerTo.isEmpty ? from : answerTo
        switch answer {
        case .sender: to = Self.list(target)
        case .all:
            to = Self.list(target)
            let known = Set(target.map { $0.address.lowercased() }).union(own)
            cc = Self.list(((isOwn ? [] : receivers) + MailAddress.list(mail.headers["Cc"] ?? "")).filter { !known.contains($0.address.lowercased()) })
        case .forward: break
        }
        let old = mail.headers.text("Subject") ?? ""
        subject = Self.subject(old, forward: answer == .forward)
        let content = mail.content
        let body = content.text ?? content.html.map { MailText.plain(html: $0) } ?? ""
        // Said in the mail itself: the person sees it before it goes, and so does who gets it.
        let isShort = body.unicodeScalars.count > Self.maxQuoted || content.isIncomplete
        let quoted = String(String.UnicodeScalarView(body.unicodeScalars.prefix(Self.maxQuoted))).trimmingCharacters(in: .newlines) + (isShort ? "\n\(words.shortened)" : "")
        if answer == .forward {
            text = "\n\n\(words.forwarded)\n\n\(quoted)\n"
        } else {
            text = "\n\n\(words.wrote)\n" + quoted.split(separator: "\n", omittingEmptySubsequences: false)
                .map { $0.hasPrefix(">") ? ">\($0)" : "> \($0)" }.joined(separator: "\n") + "\n"
            // Ids that are none would make the mail impossible to send.
            if let id = Self.ids(mail.headers["Message-ID"]).first {
                inReplyTo = id
                references = Array((Self.ids(mail.headers["References"]) + [id]).suffix(20))
            }
        }
    }

    // MARK: A link to an address

    /// Of a whole link. Cut, a receiver could become another one, so a longer link is none to follow.
    static let maxLink = 20_000
    /// As many as a field of ten lines shows at once, also in a narrow pane: a hostile link must not hide one below the edge.
    static let maxLinkReceivers = 10, maxLinkField = 360, maxLinkSubject = 300

    /// The mail a `mailto:` link (RFC 6068) asks for: receivers, subject and text. Everything else in it is left out,
    /// above all a file to attach. Nil when `url` is none, too long, or names too many receivers or ones that cannot
    /// be read. The writer sees each field, and sends it or not.
    public init?(mailto url: URL, account: UUID) {
        let link = url.absoluteString
        guard url.scheme?.lowercased() == "mailto", link.utf8.count <= Self.maxLink, let colon = link.firstIndex(of: ":") else { return nil }
        self.init(account: account)
        let parts = link[link.index(after: colon)...].prefix { $0 != "#" }.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        var receivers = ["to": [Self.linked(parts[0])]], words = [String](), texts = [String]()
        for field in parts.count > 1 ? parts[1].split(separator: "&") : [] {
            let pair = field.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2 else { continue }
            let name = Self.linked(pair[0]).lowercased(), value = Self.linked(pair[1])
            switch name {
            case "to", "cc", "bcc": receivers[name, default: []].append(value)
            case "subject": words = [value]
            case "body": texts.append(value)
            default: break
            }
        }
        var count = 0
        func read(_ name: String) -> String? {
            let value = (receivers[name] ?? []).joined(separator: ",").split(whereSeparator: \.isNewline).joined(separator: " ")
            let all = MailAddress.list(value)
            count += all.count
            // Without the names: one can look like another address.
            let field = Self.list(all.map { MailAddress(address: $0.address) })
            return Self.withoutAddress(value).isEmpty && field.count <= Self.maxLinkField ? field : nil
        }
        guard let to = read("to"), let cc = read("cc"), let bcc = read("bcc"), count <= Self.maxLinkReceivers else { return nil }
        (self.to, self.cc, self.bcc) = (to, cc, bcc)
        guard !mistakes.contains(where: { if case .address = $0 { true } else { false } }) else { return nil }
        subject = String(words.joined().split { $0.isWhitespace || MailAddress.isBlank($0) }.joined(separator: " ").prefix(Self.maxLinkSubject))
        text = Self.withoutGaps(texts.joined(separator: "\n"))
    }

    /// Without `%…`; a `+` stays one. No control characters and none that turn the direction of a text.
    private static func linked(_ value: Substring) -> String {
        let plain = (value.removingPercentEncoding ?? String(value)).replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        return String(String.UnicodeScalarView(plain.unicodeScalars.filter {
            $0 == "\n" || $0 == "\t" || ![.control, .format].contains($0.properties.generalCategory) || $0 == "\u{200D}"
        }))
    }

    /// At most two empty lines and eight spaces in a row: words far below or beside the rest would be sent unseen.
    private static func withoutGaps(_ text: String) -> String {
        var out = "", blanks = 0, empty = 0
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let isEmpty = line.allSatisfy { $0.isWhitespace || MailAddress.isBlank($0) }
            empty = isEmpty ? empty + 1 : 0
            guard empty <= 2 else { continue }
            blanks = 0
            for character in isEmpty ? "" : line {
                blanks = character.isWhitespace || MailAddress.isBlank(character) ? blanks + 1 : 0
                if blanks <= 8 { out.append(character) }
            }
            out.append("\n")
        }
        return String(out.dropLast())
    }

    // MARK: Its editor

    /// It may be changed: not while it waits or goes, and not when it was sent, perhaps or surely.
    public func isEditable(isBusy: Bool) -> Bool { !isBusy && state == .writing }

    /// What becomes of it when its editor goes: nobody wrote in it, so it goes too. A press on Send is the person's own as much as a word.
    /// `first`: as the editor got it; `wasKept`: it was under "Not sent" before.
    public func goesWithItsEditor(first: MailDraft, wasKept: Bool, sendWasPressed: Bool) -> Bool {
        self == first && state == .writing && !wasKept && !sendWasPressed
    }

    /// As it is saved when cmds ends. `attaching`: files that are not in it yet; they are asked about before it goes.
    public func atQuit(attaching: [String]) -> MailDraft {
        guard !attaching.isEmpty else { return self }
        var draft = self
        draft.missing = (missing ?? []) + attaching
        return draft
    }

    private static func list(_ addresses: [MailAddress]) -> String {
        var seen = Set<String>()
        return addresses.filter { seen.insert($0.address.lowercased()).inserted }.map { address in
            // The name as the reader shows it: a long or spaced one must not push the address out of the field.
            guard let name = address.shownName else { return address.address }
            return "\"\(name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\" <\(address.address)>"
        }.joined(separator: ", ")
    }

    /// One "Re:", however many there were.
    static func subject(_ old: String, forward: Bool) -> String {
        var rest = Substring(old.trimmingCharacters(in: .whitespaces))
        guard !forward else { return ["fwd:", "fw:"].contains { rest.lowercased().hasPrefix($0) } ? String(rest) : "Fwd: \(rest)" }
        while let mark = rest.range(of: #"^(re|aw|sv|返信)(\[\d{1,3}\])?\s{0,3}[:：]\s{0,10}"#, options: [.regularExpression, .caseInsensitive]) { rest = rest[mark.upperBound...] }
        return "Re: \(rest)"
    }

    private static func ids(_ value: String?) -> [String] {
        (value ?? "").split(separator: "<").compactMap { piece in piece.firstIndex(of: ">").map { "<\(piece[..<$0])>" } }.filter(MailMessage.isID)
    }

    // MARK: Before it is sent

    public enum Mistake: Equatable, Sendable {
        case noRecipient
        /// What stands there is not an address.
        case address(String)
    }

    /// Asked about, not refused.
    public enum Warning: Equatable, Sendable {
        case noSubject, missingAttachment
        /// Chosen, and not in the mail: too large, or not readable.
        case notAttached([String])
        case noReply(String)
    }

    public var mistakes: [Mistake] {
        var out: [Mistake] = []
        for field in [to, cc, bcc] {
            let list = MailAddress.list(field)
            for address in list where (try? MailMessage.check(address)) == nil { out.append(.address(address.address)) }
            // `taro` alone is dropped by the reader of lists: it would silently get nothing.
            for piece in Self.withoutAddress(field) { out.append(.address(piece)) }
        }
        if out.isEmpty, [to, cc, bcc].allSatisfy({ MailAddress.list($0).isEmpty }) { out.append(.noRecipient) }
        return out
    }

    /// The pieces between commas (outside quotes and brackets) that hold no address.
    private static func withoutAddress(_ field: String) -> [String] {
        var pieces = [""], quoted = false, escaped = false
        for character in field {
            if escaped { escaped = false } else if character == "\\" { escaped = true } else if character == "\"" { quoted.toggle() } else if !quoted, character == "," || character == ";" {
                pieces.append("")
                continue
            }
            pieces[pieces.count - 1].append(character)
        }
        return pieces.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty && !isOne($0) }
    }

    /// Exactly one address, and nothing the reader of lists would drop: `Taro <a@x> Jiro <b@x>` without its comma, or a bracket left open.
    static func isOne(_ piece: String) -> Bool {
        let found = MailAddress.list(piece)
        guard found.count == 1, let address = found.first?.address else { return false }
        var outside = "", quoted = false, escaped = false, comment = 0, angles = 0, isIn = false
        for character in piece {
            if escaped { escaped = false; continue }
            if character == "\\", quoted || comment > 0 { escaped = true; continue }
            if quoted { if character == "\"" { quoted = false }; continue }
            if comment > 0 { comment += character == "(" ? 1 : character == ")" ? -1 : 0; continue }
            if isIn { if character == ">" { isIn = false } else if character == "<" { return false }; continue }
            switch character {
            case "\"": quoted = true
            case "(": comment = 1
            case "<":
                angles += 1
                isIn = true
            // A name comes before its address.
            default:
                if angles > 0, !character.isWhitespace { return false }
                outside.append(character)
            }
        }
        guard !quoted, !escaped, comment == 0, !isIn, angles <= 1 else { return false }
        // Another address as the name, or before a colon, gets nothing.
        // A group's name (`team: a@x`) is none.
        if let colon = outside.lastIndex(of: ":"), !outside[..<colon].contains("@") { outside = String(outside[outside.index(after: colon)...]) }
        let name = outside.trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.contains("@") || name.caseInsensitiveCompare(address) == .orderedSame
    }

    public var warnings: [Warning] {
        var out: [Warning] = []
        if subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(.noSubject) }
        // What the person wrote, not what is quoted.
        let own = text.split(separator: "\n").filter { !$0.hasPrefix(">") }.joined(separator: "\n").lowercased()
        if files.isEmpty, own.range(of: #"\b(attached|attachment|enclosed)\b|添付"#, options: .regularExpression) != nil { out.append(.missingAttachment) }
        if let missing, !missing.isEmpty { out.append(.notAttached(missing)) }
        for address in MailAddress.list(to) + MailAddress.list(cc)
        where address.address.range(of: #"^(no|do[-_.]?not)[-_.]?reply\b"#, options: [.regularExpression, .caseInsensitive]) != nil {
            out.append(.noReply(address.address))
        }
        return out
    }

    /// `data`: of each file.
    func message(from account: MailAccount, data: (File) throws -> Data) rethrows -> MailMessage {
        var out = MailMessage(from: .init(name: account.name.isEmpty ? nil : account.name, address: account.address),
                              to: MailAddress.list(to), subject: subject.mailWithoutControls, text: text)
        out.cc = MailAddress.list(cc)
        out.bcc = MailAddress.list(bcc)
        out.inReplyTo = inReplyTo
        out.references = references
        out.attachments = try files.map { .init(name: $0.name, type: $0.type, data: try data($0)) }
        return out
    }
}

/// The drafts of all accounts, in the support folder (#1445): one folder each, with its files, readable by the user alone.
public struct MailDrafts: Sendable {
    /// All files of a mail together: most servers take 25 MB, and base64 makes it a third larger.
    public static let maxFileBytes = 18 * 1024 * 1024

    public enum Problem: Error, Equatable { case tooLarge, gone, notAFile }

    /// A file to attach. Its size first: a film of 20 GB is not read to learn that it is too large.
    public static func read(_ file: URL) throws -> Data {
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else { throw Problem.notAFile }
        guard let size = values.fileSize, size <= maxFileBytes else { throw Problem.tooLarge }
        return try Data(contentsOf: file)
    }

    private let folder: URL

    public init(support: URL) { folder = support.appendingPathComponent("mail-drafts", isDirectory: true) }

    private func place(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString, isDirectory: true) }

    /// Newest first. One that cannot be read stays where it is and is left out.
    public func all(of account: UUID? = nil) -> [MailDraft] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).compactMap(UUID.init(uuidString:)).compactMap(draft)
            .filter { account == nil || $0.account == account }.sorted { ($0.changed, $0.id.uuidString) > ($1.changed, $1.id.uuidString) }
    }

    /// `sending` on the disk: cmds ended meanwhile, or the disk did not take how it went. It may have arrived, whoever reads it.
    public func draft(_ id: UUID) -> MailDraft? {
        guard let data = try? Data(contentsOf: place(id).appendingPathComponent("draft.json")), var draft = try? JSONDecoder().decode(MailDraft.self, from: data) else { return nil }
        if draft.state == .sending { draft.state = .perhapsSent }
        return draft
    }

    public func save(_ draft: MailDraft) throws {
        try FileManager.default.createDirectory(at: place(draft.id), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try PrivateFile.write(JSONEncoder().encode(draft), to: place(draft.id).appendingPathComponent("draft.json"))
    }

    /// A new state of one that is there. Its account may be removed while it is sent: then it must not come back.
    func update(_ draft: MailDraft) throws {
        guard FileManager.default.fileExists(atPath: place(draft.id).path) else { throw Problem.gone }
        try PrivateFile.write(JSONEncoder().encode(draft), to: place(draft.id).appendingPathComponent("draft.json"))
    }

    /// With its copy. Saves the draft.
    public func remove(_ file: MailDraft.File, from draft: inout MailDraft) throws {
        draft.files.removeAll { $0.id == file.id }
        try save(draft)
        try FileManager.default.removeItem(at: place(draft.id).appendingPathComponent(file.id.uuidString))
    }

    /// Copied: the file may change or go before the mail is sent. Saves the draft.
    public func add(_ data: Data, name: String, type: String, to draft: inout MailDraft) throws {
        guard draft.files.reduce(data.count, { $0 + $1.size }) <= Self.maxFileBytes else { throw Problem.tooLarge }
        let file = MailDraft.File(id: UUID(), name: MailPart.safeFileName(name), type: type, size: data.count)
        try save(draft)
        try PrivateFile.write(data, to: place(draft.id).appendingPathComponent(file.id.uuidString))
        draft.files.append(file)
        try save(draft)
    }

    func data(_ file: MailDraft.File, of draft: MailDraft) throws -> Data {
        let data = try Data(contentsOf: place(draft.id).appendingPathComponent(file.id.uuidString))
        guard data.count == file.size else { throw Problem.gone }
        return data
    }

    public func remove(_ id: UUID) throws {
        guard FileManager.default.fileExists(atPath: place(id).path) else { return }
        try FileManager.default.removeItem(at: place(id))
    }

    /// The account was removed.
    public func removeAll(of account: UUID) throws { for draft in all(of: account) { try remove(draft.id) } }
}
