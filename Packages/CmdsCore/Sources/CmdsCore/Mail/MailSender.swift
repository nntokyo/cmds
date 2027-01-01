import Foundation

/// Sends drafts (#1445), only when a person said so, one at a time. Never twice by itself: before the server hears of a mail the draft
/// says "sending" on the disk, and what ends without the server's answer stays as `perhapsSent` for the person to decide.
public actor MailSender {
    public enum Outcome: Equatable, Sendable {
        /// The server took it. `isCopied` false: the copy in the Sent folder is still to be made (`copyAgain`).
        case sent(isCopied: Bool)
        case perhapsSent
    }

    public enum Refusal: Error, Equatable {
        /// It is being sent, or was.
        case notADraft
        case mistakes([MailDraft.Mistake])
        /// Chosen and not attached: the draft at the server would not say so.
        case missingFiles
        case noDraftsFolder
    }

    /// The server may put its own copy into the Sent folder: looked for after this, before cmds makes one.
    static let copyWait: Double = 3

    private let drafts: MailDrafts
    private let connect: MailAccountCheck.Connect
    private let sleep: @Sendable (Double) async throws -> Void
    private var busy: Set<UUID> = []

    public init(_ drafts: MailDrafts, connect: @escaping MailAccountCheck.Connect = MailAccountCheck.connect,
                sleep: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }) {
        self.drafts = drafts
        self.connect = connect
        self.sleep = sleep
    }

    /// `again`: the person wants one that is `perhapsSent` to go once more. Throws when it was not sent: it is a draft as before.
    public func send(_ id: UUID, from account: MailAccount, password: String, again: Bool = false) async throws -> Outcome {
        // Read here and not handed in: two panes can show the same draft.
        guard !busy.contains(id), var draft = drafts.draft(id), draft.account == account.id,
              draft.state == .writing || (again && draft.state == .perhapsSent) else { throw Refusal.notADraft }
        guard draft.mistakes.isEmpty else { throw Refusal.mistakes(draft.mistakes) }
        busy.insert(id)
        defer { busy.remove(id) }
        let before = draft.state
        let message = try draft.message(from: account) { try drafts.data($0, of: draft) }
        if draft.messageID == nil { draft.messageID = UUID().uuidString }
        draft.sentAt = Date()
        let bytes = try Self.bytes(message, draft)
        draft.state = .sending
        // Not written, not sent: a crash would leave no trace of it.
        try drafts.update(draft)
        let (connect, sending) = (connect, message)
        do {
            // Not cancelled with the one who asks: half of a talk leaves open whether it was sent.
            try await Task {
                let client = SMTPClient(try await connect(account.outgoing))
                try await client.send(sending, user: account.user, password: password, greets: !account.outgoing.startsTLS, data: bytes)
            }.value
        } catch {
            // One that was perhaps sent before stays so, also when this try did not reach the server.
            draft.state = error as? MailProblem == .perhapsSent ? .perhapsSent : before
            try? drafts.update(draft)
            if error as? MailProblem == .perhapsSent { return .perhapsSent }
            throw error
        }
        draft.state = .sent
        try? drafts.update(draft)
        return .sent(isCopied: await copy(draft, bytes, account, password))
    }

    /// The copy of a mail that was sent, once more. It sends nothing.
    public func copyAgain(_ id: UUID, from account: MailAccount, password: String) async -> Bool {
        guard !busy.contains(id), let draft = drafts.draft(id), draft.account == account.id, draft.state == .sent else { return false }
        busy.insert(id)
        defer { busy.remove(id) }
        guard let message = try? draft.message(from: account, data: { try drafts.data($0, of: draft) }), let bytes = try? Self.bytes(message, draft) else { return false }
        return await copy(draft, bytes, account, password)
    }

    /// Puts the draft into the account's Drafts folder, to be finished in another program, and takes it off this Mac (#1445). It sends nothing
    /// and deletes nothing at the server. False: nobody knows whether it is there; the draft stays. Throws when it is not there.
    /// `hasMore`: asked before it goes from this Mac; what was typed after the move began is only here, and then it stays, with its files.
    public func moveToServer(_ id: UUID, from account: MailAccount, password: String, hasMore: @Sendable () async -> Bool = { false }) async throws -> Bool {
        guard !busy.contains(id), let draft = drafts.draft(id), draft.account == account.id, draft.state == .writing else { throw Refusal.notADraft }
        // What is no address is left out of a mail: it would be lost.
        let mistakes = draft.mistakes.filter { $0 != .noRecipient }
        guard mistakes.isEmpty else { throw Refusal.mistakes(mistakes) }
        guard draft.missing?.isEmpty ?? true else { throw Refusal.missingFiles }
        busy.insert(id)
        defer { busy.remove(id) }
        // A new one each time: the last try may be there with an older text.
        let (connect, number) = (connect, UUID().uuidString)
        let bytes = try draft.message(from: account) { try drafts.data($0, of: draft) }.data(id: number, boundary: "=_\(number)", isDraft: true)
        let isThere = try await Task { () throws -> Bool in
            let client = IMAPClient(try await connect(account.incoming))
            defer { Task { await client.signOut() } }
            try await client.signIn(user: account.user, password: password)
            guard let folder = try await client.folders().first(where: { $0.use == .drafts }) else { throw Refusal.noDraftsFolder }
            do { try await client.append(bytes, to: folder, flags: ["\\Seen", "\\Draft"]) } catch {
                if case MailProblem.refused = error { throw error }
                return await Self.isThere(MailMessage.messageID(number, from: account.address), in: .drafts, account, password, connect) == true
            }
            return true
        }.value
        if isThere, await !hasMore() { try? drafts.remove(id) }
        return isThere
    }

    /// Over a connection of its own. nil: it could not be looked at.
    private static func isThere(_ messageID: String, in use: MailFolder.Use, _ account: MailAccount, _ password: String, _ connect: MailAccountCheck.Connect) async -> Bool? {
        guard let transport = try? await connect(account.incoming) else { return nil }
        let client = IMAPClient(transport)
        defer { Task { await client.signOut() } }
        do {
            try await client.signIn(user: account.user, password: password)
            guard let folder = try await client.folders().first(where: { $0.use == use }) else { return nil }
            var query = MailSearch()
            query.messageID = messageID
            return try await !client.search(query, in: client.open(folder)).isEmpty
        } catch { return nil }
    }

    /// Whether one that was perhaps sent is in the account's Sent folder; then it was, and the draft goes. False says nothing: not every
    /// server puts a copy there. nil: it could not be looked at. It sends nothing.
    public func isInSent(_ id: UUID, from account: MailAccount, password: String) async -> Bool? {
        guard !busy.contains(id), let draft = drafts.draft(id), draft.account == account.id, draft.state == .perhapsSent, let messageID = draft.messageID else { return nil }
        busy.insert(id)
        defer { busy.remove(id) }
        let connect = connect
        let isThere = await Task { await Self.isThere(MailMessage.messageID(messageID, from: account.address), in: .sent, account, password, connect) }.value
        if isThere == true { try? drafts.remove(id) }
        return isThere
    }

    private static func bytes(_ message: MailMessage, _ draft: MailDraft) throws -> Data {
        let id = draft.messageID ?? draft.id.uuidString
        return try message.data(date: draft.sentAt ?? draft.changed, id: id, boundary: "=_\(id)")
    }

    /// True: it is in the Sent folder, or the account has none; then the draft goes.
    private func copy(_ draft: MailDraft, _ bytes: Data, _ account: MailAccount, _ password: String) async -> Bool {
        let (connect, sleep, id) = (connect, sleep, MailMessage.messageID(draft.messageID ?? draft.id.uuidString, from: account.address))
        let isThere = await Task { () -> Bool in
            guard let transport = try? await connect(account.incoming) else { return false }
            let client = IMAPClient(transport)
            defer { Task { await client.signOut() } }
            do {
                try await client.signIn(user: account.user, password: password)
                guard let sent = try await client.folders().first(where: { $0.use == .sent }) else { return true }
                try? await sleep(Self.copyWait)
                var query = MailSearch()
                query.messageID = id
                let folder = try await client.open(sent)
                if try await client.search(query, in: folder).isEmpty { try await client.append(bytes, to: sent) }
                return true
            } catch { return false }
        }.value
        if isThere { try? drafts.remove(draft.id) }
        return isThere
    }
}
