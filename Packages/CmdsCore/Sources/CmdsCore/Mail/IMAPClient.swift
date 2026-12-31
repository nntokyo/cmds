import Foundation

/// Speaks IMAP over a connection (#1443; RFC 3501 with SPECIAL-USE, UIDPLUS, MOVE and IDLE). One command at a time.
///
/// Messages are named by UID, never by their place: places move while others delete. A UID counts only with the folder's
/// `uidValidity`; when that changes, everything known of the folder is void.
public actor IMAPClient {
    /// What the server said when a folder was opened.
    public struct Folder: Equatable, Sendable {
        public var uidValidity: UInt32?
        public var count = 0
        /// The server lets nothing be changed.
        public var isReadOnly = false
    }

    private let transport: any MailTransport
    private let gate = MailGate()
    private var stream = MailStream(hasLiterals: true)
    private var arrived: [IMAPAnswer] = []
    private var capabilities: Set<String> = []
    private var number = 0
    /// After an answer that broke the protocol, or one not waited for to its end, nothing on it can be told apart any more.
    private var isUseless = false
    var timeout = 60.0

    public init(_ transport: any MailTransport) { self.transport = transport }

    // MARK: Signing in

    /// Reads the greeting and signs in. The connection must be encrypted already.
    public func signIn(user: String, password: String) async throws {
        try await exclusively { me in
            guard case .status(nil, let status, let code, let text) = try await me.next() else { throw MailProblem.protocolError }
            guard status == .ok else { throw status == .bye ? MailProblem.refused(text) : MailProblem.notSupported("IMAP") }
            me.take(code)
            if me.capabilities.isEmpty { try await me.askCapabilities() }
            do {
                if me.capabilities.contains("AUTH=PLAIN") {
                    let secret = Data("\0\(user)\0\(password)".utf8).base64EncodedString()
                    try await me.run([.text("AUTHENTICATE PLAIN")], then: secret)
                } else {
                    guard !me.capabilities.contains("LOGINDISABLED") else { throw MailProblem.notSupported("LOGIN") }
                    try await me.run([.text("LOGIN "), Self.string(user), .text(" "), Self.string(password)])
                }
            } catch MailProblem.refused(let text) {
                throw MailProblem.signInRefused(text)
            }
            // A server may offer more after the sign-in.
            try await me.askCapabilities()
        }
    }

    public func signOut() async {
        _ = try? await exclusively { me in try await me.run([.text("LOGOUT")]) }
        transport.close()
    }

    private func askCapabilities() async throws {
        for case .capability(let names) in try await run([.text("CAPABILITY")]) { capabilities = names }
    }

    private func take(_ code: [String]) {
        if code.first?.uppercased() == "CAPABILITY" { capabilities = Set(code.dropFirst().map { $0.uppercased() }) }
    }

    // MARK: Folders and messages

    public func folders() async throws -> [MailFolder] {
        try await exclusively { me in
            let special = me.capabilities.contains("SPECIAL-USE") && me.capabilities.contains("LIST-EXTENDED")
            return try await me.run([.text(special ? "LIST \"\" \"*\" RETURN (SPECIAL-USE)" : "LIST \"\" \"*\"")]).compactMap {
                if case .folder(let folder) = $0 { folder } else { nil }
            }
        }
    }

    public func open(_ folder: MailFolder) async throws -> Folder {
        try await exclusively { me in
            var out = Folder()
            for answer in try await me.run([.text("SELECT "), Self.string(folder.raw)]) {
                switch answer {
                case .exists(let count): out.count = count
                case .status(_, _, let code, _):
                    if code.first == "UIDVALIDITY", code.count > 1 { out.uidValidity = UInt32(code[1]) }
                    if code.first == "READ-ONLY" { out.isReadOnly = true }
                default: break
                }
            }
            return out
        }
    }

    /// The UIDs of the open folder's messages that `query` finds, or all of them; oldest first.
    public func search(_ query: MailSearch = .init()) async throws -> [UInt32] {
        try await exclusively { me in
            var out: [UInt32] = []
            for case .search(let uids) in try await me.run([.text("UID SEARCH ")] + query.pieces) { out += uids }
            return out.sorted()
        }
    }

    /// Flags, size, time and header of messages. Does not mark them as read.
    public func overview(_ uids: [UInt32]) async throws -> [MailFetched] {
        guard !uids.isEmpty else { return [] }
        return try await fetch(uids, "(UID FLAGS RFC822.SIZE INTERNALDATE BODY.PEEK[HEADER])")
    }

    /// A whole mail, `limit` bytes at most. nil: it is gone.
    public func mail(_ uid: UInt32, limit: Int = 50 * 1024 * 1024) async throws -> Data? {
        try await fetch([uid], "(UID BODY.PEEK[]<0.\(limit)>)").first { $0.uid == uid }?.sections[""]
    }

    private func fetch(_ uids: [UInt32], _ what: String) async throws -> [MailFetched] {
        let set = Self.set(uids)
        return try await exclusively { me in
            // A flag that changes meanwhile comes as a FETCH too, without the rest.
            try await me.run([.text("UID FETCH \(set) \(what)")]).compactMap {
                if case .message(_, let mail) = $0, mail.uid != nil, !mail.sections.isEmpty { mail } else { nil }
            }
        }
    }

    public func setFlag(_ flag: String, _ on: Bool, of uids: [UInt32]) async throws {
        guard !uids.isEmpty else { return }
        guard ["\\Seen", "\\Flagged", "\\Answered", "\\Draft"].contains(flag) else { throw MailProblem.notSupported(flag) }
        let set = Self.set(uids)
        try await exclusively { me in _ = try await me.run([.text("UID STORE \(set) \(on ? "+" : "-")FLAGS.SILENT (\(flag))")]) }
    }

    /// Without MOVE: a copy, then only these are deleted. A server that cannot delete single messages (no UIDPLUS) is asked for
    /// nothing: EXPUNGE there would delete everything another program marked.
    public func move(_ uids: [UInt32], to folder: MailFolder) async throws {
        guard !uids.isEmpty else { return }
        let set = Self.set(uids)
        try await exclusively { me in
            if me.capabilities.contains("MOVE") {
                _ = try await me.run([.text("UID MOVE \(set) "), Self.string(folder.raw)])
            } else if me.capabilities.contains("UIDPLUS") {
                _ = try await me.run([.text("UID COPY \(set) "), Self.string(folder.raw)])
                _ = try await me.run([.text("UID STORE \(set) +FLAGS.SILENT (\\Deleted)")])
                _ = try await me.run([.text("UID EXPUNGE \(set)")])
            } else {
                throw MailProblem.notSupported("MOVE")
            }
        }
    }

    /// Puts a mail into a folder (a copy of what was sent, a draft).
    public func append(_ mail: Data, to folder: MailFolder, flags: [String] = ["\\Seen"]) async throws {
        try await exclusively { me in
            _ = try await me.run([.text("APPEND "), Self.string(folder.raw), .text(" (\(flags.joined(separator: " "))) "), .literal(mail)])
        }
    }

    /// Whether the server tells of new mail by itme.
    public var canWait: Bool { capabilities.contains("IDLE") }

    /// Waits until something changes in the open folder, `seconds` at most (a server may end a wait of 30 minutes). False:
    /// nothing did.
    public func waitForChange(seconds: Double = 25 * 60) async throws -> Bool {
        try await exclusively { me in
            let tag = me.nextTag()
            try await me.transport.send(Data("\(tag) IDLE\r\n".utf8))
            var changed = false
            while true {
                let answer = try await me.next()
                if case .goOn = answer { break }
                if case .status(tag, _, _, let text) = answer { throw MailProblem.refused(text) }
                if Self.isChange(answer) { changed = true }
            }
            let end = Date().addingTimeInterval(seconds)
            while !changed, end.timeIntervalSinceNow > 0 {
                do { changed = Self.isChange(try await me.next(within: end.timeIntervalSinceNow)) } catch MailProblem.timedOut { break }
            }
            try await me.transport.send(Data("DONE\r\n".utf8))
            _ = try await me.answers(to: tag)
            return changed
        }
    }

    private static func isChange(_ answer: IMAPAnswer) -> Bool {
        switch answer {
        case .exists, .expunge, .message: true
        default: false
        }
    }

    // MARK: Commands

    enum Piece {
        case text(String)
        case literal(Data)
    }

    /// A text of the user or the server in a command: quoted, or as counted bytes. It can never end the command.
    static func string(_ text: String) -> Piece {
        guard text.utf8.count < 500, text.utf8.allSatisfy({ (0x20...0x7E).contains($0) }) else { return .literal(Data(text.utf8)) }
        return .text("\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"")
    }

    /// `1:3,7`.
    static func set(_ uids: [UInt32]) -> String {
        var runs: [(UInt32, UInt32)] = []
        for uid in uids.sorted() {
            if let last = runs.last, uid == last.1 { continue }
            if let last = runs.last, last.1 < .max, uid == last.1 + 1 { runs[runs.count - 1].1 = uid } else { runs.append((uid, uid)) }
        }
        return runs.map { $0.0 == $0.1 ? "\($0.0)" : "\($0.0):\($0.1)" }.joined(separator: ",")
    }

    private func nextTag() -> String {
        number += 1
        return "C\(number)"
    }

    /// Sends a command and gives what came until its end, the end's own status last. `secret`: sent when the server asks for it.
    @discardableResult
    private func run(_ pieces: [Piece], then secret: String? = nil) async throws -> [IMAPAnswer] {
        let tag = nextTag()
        var line = Data("\(tag) ".utf8)
        var before: [IMAPAnswer] = []
        for piece in pieces {
            switch piece {
            case .text(let text): line.append(Data(text.utf8))
            case .literal(let data):
                line.append(Data("{\(data.count)}\r\n".utf8))
                try await transport.send(line)
                before += try await untilAsked(tag)
                line = data
            }
        }
        line.append(Data("\r\n".utf8))
        try await transport.send(line)
        if let secret {
            before += try await untilAsked(tag)
            try await transport.send(Data("\(secret)\r\n".utf8))
        }
        return before + (try await answers(to: tag))
    }

    /// Until the server asks for more; a refusal of the command instead is thrown.
    private func untilAsked(_ tag: String) async throws -> [IMAPAnswer] {
        var out: [IMAPAnswer] = []
        while true {
            let answer = try await next()
            if case .goOn = answer { return out }
            if case .status(tag, _, _, let text) = answer { throw MailProblem.refused(text) }
            out.append(answer)
        }
    }

    private func answers(to tag: String) async throws -> [IMAPAnswer] {
        var out: [IMAPAnswer] = []
        while true {
            let answer = try await next()
            switch answer {
            case .status(tag, let status, let code, let text):
                guard status == .ok else { throw MailProblem.refused(text) }
                take(code)
                return out + [answer]
            case .goOn:
                // A sign-in the server answers with a further question: an empty line ends it.
                try await transport.send(Data("\r\n".utf8))
            default: out.append(answer)
            }
            // A server that never comes to an end.
            guard out.count < 1_000_000 else { throw MailProblem.protocolError }
        }
    }

    private func next(within seconds: Double? = nil) async throws -> IMAPAnswer {
        while arrived.isEmpty {
            let data = try await transport.receive(within: seconds ?? timeout)
            do { arrived = try stream.add(data).map(IMAPAnswer.init) } catch { throw MailProblem.protocolError }
        }
        return arrived.removeFirst()
    }

    private func exclusively<Value: Sendable>(_ work: @Sendable (isolated IMAPClient) async throws -> Value) async throws -> Value {
        await gate.enter()
        guard !isUseless else { await gate.leave(); throw MailProblem.lost }
        do {
            let value = try await work(self)
            await gate.leave()
            return value
        } catch {
            switch error as? MailProblem {
            case .refused, .signInRefused, .notSupported: break
            default:
                isUseless = true
                transport.close()
            }
            await gate.leave()
            throw error
        }
    }
}

/// What to look for in a folder. All that is set must fit.
public struct MailSearch: Equatable, Sendable {
    /// In the header or the text.
    public var text: String?
    public var from: String?
    public var subject: String?
    public var isUnread: Bool?
    public var isFlagged: Bool?
    public var since: Date?
    /// Only newer ones than this UID.
    public var after: UInt32?

    public init() {}

    var pieces: [IMAPClient.Piece] {
        var out: [IMAPClient.Piece] = []
        func add(_ name: String, _ value: String?) {
            guard let value, !value.isEmpty else { return }
            out += [.text(out.isEmpty ? name + " " : " \(name) "), IMAPClient.string(value)]
        }
        func add(_ name: String) { out.append(.text(out.isEmpty ? name : " " + name)) }
        add("TEXT", text)
        add("FROM", from)
        add("SUBJECT", subject)
        if let isUnread { add(isUnread ? "UNSEEN" : "SEEN") }
        if let isFlagged { add(isFlagged ? "FLAGGED" : "UNFLAGGED") }
        if let since {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "d-MMM-yyyy"
            add("SINCE \(formatter.string(from: since))")
        }
        if let after, after < .max { add("UID \(after + 1):*") }
        if out.isEmpty { return [.text("ALL")] }
        return [text, from, subject].contains { !($0 ?? "").utf8.allSatisfy { $0 < 0x80 } } ? [.text("CHARSET UTF-8 ")] + out : out
    }
}
