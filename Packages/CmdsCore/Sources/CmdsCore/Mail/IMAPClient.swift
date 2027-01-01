import Foundation

/// Speaks IMAP over a connection (#1443; RFC 3501 with SPECIAL-USE, UIDPLUS, MOVE and IDLE). One command at a time.
///
/// Messages are named by UID, never by their place: places move while others delete. A UID counts only with the folder's
/// `uidValidity`; when that changes, everything known of the folder is void.
public actor IMAPClient {
    /// What the server said when a folder was opened.
    public struct Folder: Equatable, Sendable {
        /// The server's name for it.
        public var raw = ""
        public var uidValidity: UInt32?
        public var count = 0
        /// The server lets nothing be changed.
        public var isReadOnly = false
    }

    private let transport: any MailTransport
    private let gate = MailGate()
    private var stream = MailStream(hasLiterals: true)
    private var arrived: [IMAPAnswer] = []
    private var read = 0
    private var capabilities: Set<String> = []
    private var number = 0
    /// After an answer that broke the protocol, or one not waited for to its end, nothing on it can be told apart any more.
    private var isUseless = false
    private let timeout: Double

    /// What one command may bring: a server that never comes to an end must not fill the memory or hold the connection for ever.
    var maxBytes = 100 * 1024 * 1024
    var maxAnswers = 1_000_000
    var maxSeconds = 30.0 * 60
    func limit(bytes: Int = .max, answers: Int = .max, seconds: Double = 60) { maxBytes = bytes; maxAnswers = answers; maxSeconds = seconds }
    private var bytes = 0
    private var answers = 0
    private var began = Date()

    private var current: Folder?
    /// The server tells of a change once, in the middle of whatever it is asked: kept until `waitForChange` has told it.
    private var hasChanged = false
    private var isFetching = false
    /// Others that want the connection while it waits for changes.
    private var others = 0
    private var isWaiting = false
    /// The wait for changes that has not come to its end, by number.
    private var wait: Int?
    private var waits = 0
    private var lastCode = ""
    private var farewell: String?

    public init(_ transport: any MailTransport) { self.init(transport, timeout: 60) }

    init(_ transport: any MailTransport, timeout: Double) { (self.transport, self.timeout) = (transport, timeout) }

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
                // The server's own trouble says nothing about the password.
                throw ["UNAVAILABLE", "INUSE", "SERVERBUG", "LIMIT"].contains(me.lastCode) ? MailProblem.refused(text) : .signInRefused(text)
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
            var out = Folder(raw: folder.raw)
            // A SELECT that fails leaves none open.
            me.current = nil
            for answer in try await me.run([.text("SELECT "), Self.string(folder.raw)]) {
                switch answer {
                case .exists(let count): out.count = count
                case .status(_, _, let code, _):
                    if code.first == "UIDVALIDITY", code.count > 1 { out.uidValidity = UInt32(code[1]) }
                    if code.first == "READ-ONLY" { out.isReadOnly = true }
                default: break
                }
            }
            me.current = out
            me.hasChanged = false
            return out
        }
    }

    /// Work in the folder that `open` gave. A UID means another message in another folder: when that one is not open any more,
    /// nothing is sent.
    private func inside<Value: Sendable>(_ folder: Folder, _ work: @Sendable (isolated IMAPClient) async throws -> Value) async throws -> Value {
        try await exclusively { me in
            guard let current = me.current, current.raw == folder.raw, current.uidValidity == folder.uidValidity else { throw MailProblem.folderNotOpen }
            return try await work(me)
        }
    }

    /// The UIDs of the folder's messages that `query` finds, or all of them; oldest first.
    public func search(_ query: MailSearch = .init(), in folder: Folder) async throws -> [UInt32] {
        guard query.after != .max else { return [] }
        return try await inside(folder) { me in
            var out: [UInt32] = []
            for case .search(let uids) in try await me.run([.text("UID SEARCH ")] + query.pieces) { out += uids }
            // `6:*` always has the last message in it, also when its number is 5.
            return Set(out).filter { $0 > query.after ?? 0 }.sorted()
        }
    }

    /// Flags, size, time and header of messages. Does not mark them as read.
    public func overview(_ uids: [UInt32], in folder: Folder) async throws -> [MailFetched] {
        guard !uids.isEmpty else { return [] }
        return try await fetch(uids, in: folder, "(UID FLAGS RFC822.SIZE INTERNALDATE BODY.PEEK[HEADER])")
    }

    /// Only the flags: for mails whose header is known.
    public func flags(of uids: [UInt32], in folder: Folder) async throws -> [UInt32: Set<String>] {
        guard !uids.isEmpty else { return [:] }
        return try await inside(folder) { me in
            var out: [UInt32: Set<String>] = [:]
            me.isFetching = true
            defer { me.isFetching = false }
            for set in Self.sets(uids) {
                for case .message(_, let mail) in try await me.run([.text("UID FETCH \(set) (UID FLAGS)")]) {
                    if let uid = mail.uid, let flags = mail.flags { out[uid] = flags } else { me.hasChanged = true }
                }
            }
            return out
        }
    }

    public static let longestMail = 50 * 1024 * 1024

    /// A whole mail; one of more than `limit` bytes is cut off there. nil: it is gone.
    public func mail(_ uid: UInt32, in folder: Folder, limit: Int = IMAPClient.longestMail) async throws -> Data? {
        try await fetch([uid], in: folder, "(UID BODY.PEEK[]<0.\(limit)>)").first { $0.uid == uid }?.sections[""]
    }

    private func fetch(_ uids: [UInt32], in folder: Folder, _ what: String) async throws -> [MailFetched] {
        try await inside(folder) { me in
            var out: [MailFetched] = []
            me.isFetching = true
            defer { me.isFetching = false }
            for set in Self.sets(uids) {
                for case .message(_, let mail) in try await me.run([.text("UID FETCH \(set) \(what)")]) {
                    // A flag that changes meanwhile comes as a FETCH too, without the rest.
                    if mail.uid != nil, mail.hasSections { out.append(mail) } else { me.hasChanged = true }
                }
            }
            return out
        }
    }

    private static let flags: Set = ["\\Seen", "\\Flagged", "\\Answered", "\\Draft"]

    public func setFlag(_ flag: String, _ on: Bool, of uids: [UInt32], in folder: Folder) async throws {
        guard Self.flags.contains(flag) else { throw MailProblem.notSupported(flag) }
        try await inside(folder) { me in
            for set in Self.sets(uids) { try await me.run([.text("UID STORE \(set) \(on ? "+" : "-")FLAGS.SILENT (\(flag))")]) }
        }
    }

    public var canMove: Bool { capabilities.contains("MOVE") || capabilities.contains("UIDPLUS") }

    /// Without MOVE: a copy, then only these are deleted. A server that cannot delete single messages (no UIDPLUS) is asked for
    /// nothing: EXPUNGE there would delete everything another program marked.
    public func move(_ uids: [UInt32], in folder: Folder, to target: MailFolder) async throws {
        try await inside(folder) { me in
            let moves = me.capabilities.contains("MOVE")
            guard me.canMove else { throw MailProblem.notSupported("MOVE") }
            var hasMoved = false
            for set in Self.sets(uids) {
                do {
                    if moves { try await me.run([.text("UID MOVE \(set) "), Self.string(target.raw)]) } else { try await me.copyAndTakeOut(set, to: target) }
                    hasMoved = true
                } catch let problem as MailProblem {
                    // Where the connection ended, the box says the same.
                    switch problem {
                    case .refused, .inBothFolders: throw hasMoved ? .perhapsMoved : problem
                    default: throw problem
                    }
                }
            }
        }
    }

    private func copyAndTakeOut(_ set: String, to target: MailFolder) async throws {
        try await run([.text("UID COPY \(set) "), Self.string(target.raw)])
        do {
            try await run([.text("UID STORE \(set) +FLAGS.SILENT (\\Deleted)")])
            try await run([.text("UID EXPUNGE \(set)")])
        } catch MailProblem.refused {
            // Another program would delete what still has the mark, perhaps after the person deleted the copy as the one too many.
            do { try await run([.text("UID STORE \(set) -FLAGS.SILENT (\\Deleted)")]) } catch MailProblem.refused {}
            throw MailProblem.inBothFolders
        }
    }

    /// Puts a mail into a folder (a copy of what was sent, a draft).
    public func append(_ mail: Data, to folder: MailFolder, flags: [String] = ["\\Seen"]) async throws {
        if let flag = flags.first(where: { !Self.flags.contains($0) }) { throw MailProblem.notSupported(flag) }
        try await exclusively { me in
            _ = try await me.run([.text("APPEND "), Self.string(folder.raw), .text(" (\(flags.joined(separator: " "))) "), .literal(mail)])
        }
    }

    /// Whether the server tells of new mail by itself.
    public var canWait: Bool { capabilities.contains("IDLE") }

    /// Waits until something changes in the folder, `seconds` at most (a server may end a wait of 30 minutes), or until the
    /// connection is wanted for something else. False: nothing did. A change that was told since the last wait ends it at once.
    /// Throws `refused` when the server will not wait: then it has to be asked from time to time.
    /// `isWanted` is asked once a wait could be ended: a `makeRoom` before that is not lost.
    /// One waits at a time: two would end each other's wait without a pause.
    public func waitForChange(in folder: Folder, seconds: Double = 25 * 60, isWanted: @escaping @Sendable () async -> Bool = { false }) async throws -> Bool {
        try await inside(folder) { me in
            defer { me.hasChanged = false }
            if me.hasChanged { return true }
            let tag = me.begin()
            try await me.transport.send(Data("\(tag) IDLE\r\n".utf8))
            _ = try await me.untilAsked(tag)
            me.isWaiting = true
            me.waits += 1
            me.wait = me.waits
            defer { (me.isWaiting, me.wait) = (false, nil) }
            let end = Date().addingTimeInterval(seconds)
            let isOver = await isWanted()
            while !isOver || !me.isWaiting, !me.hasChanged, me.others == 0, end.timeIntervalSinceNow > 0 {
                do {
                    switch try await me.next(within: end.timeIntervalSinceNow) {
                    case .status(tag, _, _, let text):
                        // Ended by the server, or by `makeRoom`.
                        if me.hasChanged || !me.isWaiting { return me.hasChanged }
                        throw MailProblem.refused(text)
                    default: break
                    }
                } catch MailProblem.timedOut { break }
            }
            if me.isWaiting {
                me.isWaiting = false
                try await me.transport.send(Data("DONE\r\n".utf8))
            }
            _ = try await me.answers(to: tag)
            return me.hasChanged
        }
    }

    /// Ends a wait for changes for someone who wants the connection.
    func makeRoom() async {
        guard isWaiting, let mine = wait else { return }
        isWaiting = false
        // Not cancelled with the task that asks: that would end the connection.
        await Task { [transport] in try? await transport.send(Data("DONE\r\n".utf8)) }.value
        // The one who waits has given the server minutes. One that does not end the wait now is gone, as after the Mac slept: without this, a
        // mail that is opened would wait for those minutes too.
        guard wait == mine else { return }
        Task { [weak self, timeout] in
            try? await Task.sleep(for: .seconds(timeout))
            await self?.endWait(mine)
        }
    }

    /// For tests.
    var isWaitingNow: Bool { isWaiting }

    private func endWait(_ number: Int) {
        if wait == number { transport.close() }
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

    /// In pieces: a server may take only so long a line.
    static func sets(_ uids: [UInt32]) -> [String] {
        let sorted = uids.sorted()
        return stride(from: 0, to: sorted.count, by: 200).map { set(Array(sorted[$0..<min($0 + 200, sorted.count)])) }
    }

    /// The tag of a new command.
    private func begin() -> String {
        number += 1
        bytes = 0
        answers = 0
        began = Date()
        return "C\(number)"
    }

    /// Sends a command and gives what came until its end, the end's own status last. `secret`: sent when the server asks for it.
    @discardableResult
    private func run(_ pieces: [Piece], then secret: String? = nil) async throws -> [IMAPAnswer] {
        let tag = begin()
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
        return before + (try await answers(to: tag, asksMore: secret != nil))
    }

    /// Until the server asks for more; a refusal of the command instead is thrown.
    private func untilAsked(_ tag: String) async throws -> [IMAPAnswer] {
        var out: [IMAPAnswer] = []
        while true {
            let answer = try await next()
            if case .goOn = answer { return out }
            if case .status(tag, _, let code, let text) = answer { throw refusal(code, text) }
            out.append(answer)
        }
    }

    /// `asksMore`: a sign-in the server answers with a further question; an empty line ends it.
    private func answers(to tag: String, asksMore: Bool = false) async throws -> [IMAPAnswer] {
        var out: [IMAPAnswer] = []
        var asksMore = asksMore
        while true {
            let answer = try await next()
            switch answer {
            case .status(tag, let status, let code, let text):
                guard status == .ok else { throw refusal(code, text) }
                take(code)
                return out + [answer]
            case .goOn:
                guard asksMore else { throw MailProblem.protocolError }
                asksMore = false
                try await transport.send(Data("\r\n".utf8))
            default: out.append(answer)
            }
        }
    }

    private func refusal(_ code: [String], _ text: String) -> MailProblem {
        lastCode = code.first?.uppercased() ?? ""
        return .refused(text)
    }

    private func next(within seconds: Double? = nil) async throws -> IMAPAnswer {
        while read == arrived.count {
            let data = try await transport.receive(within: seconds ?? timeout)
            bytes += data.count
            do { arrived = try stream.add(data).map(IMAPAnswer.init) } catch { throw MailProblem.protocolError }
            read = 0
        }
        answers += 1
        guard bytes <= maxBytes, answers <= maxAnswers else { throw MailProblem.protocolError }
        guard -began.timeIntervalSinceNow < maxSeconds else { throw MailProblem.timedOut }
        defer { read += 1 }
        switch arrived[read] {
        case .exists(let count):
            // Some servers say the number with every answer.
            if count != current?.count { hasChanged = true }
            current?.count = count
        case .expunge:
            hasChanged = true
            current?.count -= 1
        // Flags that another program changed. What was asked for looks the same: `fetch` tells them apart.
        case .message where !isFetching: hasChanged = true
        case .status(nil, .bye, _, let text): farewell = text
        default: break
        }
        return arrived[read]
    }

    private func exclusively<Value: Sendable>(_ work: @Sendable (isolated IMAPClient) async throws -> Value) async throws -> Value {
        // A task that is cancelled before its turn has sent nothing: the connection stays good for the others.
        try Task.checkCancellation()
        others += 1
        await makeRoom()
        await gate.enter()
        others -= 1
        if Task.isCancelled { await gate.leave(); throw CancellationError() }
        guard !isUseless else { await gate.leave(); throw MailProblem.lost }
        do {
            let value = try await work(self)
            await gate.leave()
            return value
        } catch {
            switch error as? MailProblem {
            // The server said no, and is there for the next one: also in the last two.
            case .refused, .signInRefused, .notSupported, .folderNotOpen, .perhapsMoved, .inBothFolders: break
            default:
                isUseless = true
                transport.close()
            }
            await gate.leave()
            // Why the server hung up, when it said so.
            if error as? MailProblem == .lost, let farewell, !farewell.isEmpty { throw MailProblem.hungUp(farewell) }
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
    /// With its brackets.
    var messageID: String?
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
        add("HEADER Message-ID", messageID)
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
