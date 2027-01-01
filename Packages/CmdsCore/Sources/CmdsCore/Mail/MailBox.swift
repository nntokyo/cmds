import Foundation

/// An account's folder as a mail pane shows it (#1444): keeps one connection, follows what changes, and works without one from what is
/// kept on the Mac. It never sends mail.
///
/// Repeats: after a lost connection it tries again after 5 s, then twice as long each time, 15 minutes at most; back at 5 s after a
/// connection that held for a minute. Opening a mail, a search and a mark end a pause only when they lose
/// the connection under way; `refresh`, another folder and `showOlder` always do. A refused sign-in and an invalid certificate end it: a person has to look, then `start` again. It ends with `stop`.
public actor MailBox {
    public enum State: Equatable, Sendable {
        case stopped
        case connecting
        case ready
        /// Tried again by itself.
        case offline(MailProblem)
        /// Not tried again by itself.
        case needsPerson(MailProblem)
        /// None is saved for the account.
        case needsPassword
        /// The Keychain did not give it. Not tried again by itself.
        case passwordUnreadable
    }

    public struct Snapshot: Equatable, Sendable {
        public var state: State = .stopped
        public var folders: [MailFolder] = []
        var account: UUID?
        public var folder: MailFolder?
        /// What the numbers of `entries` count with.
        public var uidValidity: UInt32?
        /// Newest last, as in the folder.
        public var entries: [MailEntry] = []
        /// Older mails are at the server.
        public var hasOlder = false
        /// Of this folder only while `state` is `.ready`: before, it is what the last one was.
        public var isReadOnly = false
        /// The server can move mails at all.
        var moves = false
        /// Mails can be moved out of this folder.
        public var canMove: Bool { moves && !isReadOnly }
        /// Counts how often `state` became `.ready`: a list of states may pass over the time between two.
        public internal(set) var round = 0
        /// Another one each time `state` became `.ready`, also in another box: both count their rounds from the start.
        var connection = UUID()
        /// Mails that came since the folder was first read, not read yet.
        public var arrived: [MailEntry] = []

        public init() {}

        /// Where the numbers of `entries` hold, for what a person does with them.
        public var place: Place? { folder.map { Place(account: account, folder: $0, uidValidity: uidValidity, connection: uidValidity == nil ? connection : nil) } }
    }

    /// A folder as numbered at the time a person saw it. Another one may be open by now, where the same number is another mail.
    public struct Place: Hashable, Sendable {
        var account: UUID?
        public var folder: MailFolder
        var uidValidity: UInt32?
        /// Where the server's numbers are not for good: the connection they were seen on. On the next one they may be other mails.
        var connection: UUID?

        public static func == (left: Place, right: Place) -> Bool {
            left.account == right.account && left.folder.raw == right.folder.raw && left.uidValidity == right.uidValidity && left.connection == right.connection
        }

        public func hash(into hasher: inout Hasher) {
            hasher.combine(account)
            hasher.combine(folder.raw)
            hasher.combine(uidValidity)
            hasher.combine(connection)
        }
    }

    /// Read at first, and with each `showOlder`.
    static let page = 200
    static let firstWait: Double = 5
    static let longestWait: Double = 15 * 60
    /// A connection that held so long was a good one: the next wait is the first again. Not once the folder was read: a server that hangs up
    /// right after it would be signed in to every 5 s, day and night.
    static let steady: Double = 60
    /// A server that does not tell by itself is asked this often.
    static let askEvery: Double = 5 * 60
    static let changeWait: Double = 1

    private let account: MailAccount
    private let cache: MailCache
    private let password: @Sendable () async throws -> String?
    private let connect: MailAccountCheck.Connect
    private let sleep: @Sendable (Double) async throws -> Void
    private let clock: @Sendable () -> Date
    private let changed: @Sendable (Snapshot) -> Void

    private var now = Snapshot() { didSet { if now != oldValue { changed(now) } } }
    private var worker: Task<Void, Never>?
    private var client: IMAPClient?
    private var open: IMAPClient.Folder?
    /// How many of the newest mails are wanted.
    private var wanted = MailBox.page
    private var pause: Task<Void, Never>?
    /// Someone wants a new look: the next wait does not begin.
    private var isWoken = false
    /// Starts and stops, one after the other: two at once would leave a worker that nobody ends.
    private var turn: Task<Void, Never>?
    private var fetching: Task<Data?, Error>?

    public init(_ account: MailAccount, cache: MailCache, password: @escaping @Sendable () async throws -> String?,
                connect: @escaping MailAccountCheck.Connect = MailAccountCheck.connect,
                sleep: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) },
                clock: @escaping @Sendable () -> Date = { Date() },
                changed: @escaping @Sendable (Snapshot) -> Void) {
        self.clock = clock
        self.account = account
        self.cache = cache
        self.password = password
        self.connect = connect
        self.sleep = sleep
        self.changed = changed
        now.account = account.id
    }

    public var snapshot: Snapshot { now }

    // MARK: Start and stop

    /// Shows `folder` (nil: the inbox), first from what is kept, and follows it.
    public func start(_ folder: MailFolder? = nil) async {
        await inTurn { me in
            await me.halt()
            await me.begin(folder)
        }
    }

    public func stop() async { await inTurn { await $0.halt() } }

    private func inTurn(_ work: @escaping @Sendable (MailBox) async -> Void) async {
        let before = turn
        let task = Task {
            await before?.value
            await work(self)
        }
        turn = task
        await task.value
    }

    private func begin(_ folder: MailFolder?) {
        if let folder { show(kept: folder) }
        now.state = .connecting
        worker = Task { [weak self] in await self?.work() }
    }

    private func halt() async {
        guard let worker else { return }
        self.worker = nil
        worker.cancel()
        // A large mail must not hold up the end; a mark goes to its end.
        fetching?.cancel()
        pause?.cancel()
        await client?.signOut()
        await worker.value
        now.state = .stopped
    }

    /// Another folder.
    public func show(_ folder: MailFolder) async {
        guard folder.raw != now.folder?.raw else { return }
        show(kept: folder)
        await wake()
    }

    public func showOlder() async {
        guard now.hasOlder else { return }
        wanted = now.entries.count + Self.page
        await wake()
    }

    /// Looks now, for a person who does not want to wait.
    public func refresh() async { await wake() }

    private func show(kept folder: MailFolder) {
        let kept = cache.list(of: folder)
        wanted = max(Self.page, min(kept?.entries.count ?? 0, 5000))
        var next = now
        next.folder = folder
        next.entries = kept?.entries ?? []
        next.uidValidity = kept?.uidValidity
        // Not "no mail here" before it was read.
        if next.state == .ready { next.state = .connecting }
        next.hasOlder = kept.map { !$0.isComplete } ?? false
        next.arrived = []
        now = next
        open = nil
    }

    /// Ends a pause, or a wait for the server: the next round reads.
    private func wake() async {
        isWoken = true
        pause?.cancel()
        await client?.makeRoom()
    }

    // MARK: The worker

    private func work() async {
        var wait = Self.firstWait
        while !Task.isCancelled {
            var signedIn: Date?
            do {
                now.state = .connecting
                let saved: String?
                do { saved = try await password() } catch { now.state = .passwordUnreadable; return }
                guard let password = saved else { now.state = .needsPassword; return }
                let client = IMAPClient(try await connect(account.incoming))
                self.client = client
                defer { self.client = nil; open = nil }
                do {
                    try await client.signIn(user: account.user, password: password)
                    signedIn = clock()
                    try await follow(client)
                } catch {
                    await client.signOut()
                    throw error
                }
            } catch {
                if Task.isCancelled { return }
                let problem = error as? MailProblem ?? .protocolError
                switch problem {
                case .signInRefused, .certificate: now.state = .needsPerson(problem); return
                default: now.state = .offline(problem)
                }
                if let signedIn, clock().timeIntervalSince(signedIn) >= Self.steady { wait = Self.firstWait }
                await rest(wait)
                wait = min(wait * 2, Self.longestWait)
            }
        }
    }

    /// Ends early by `wake`.
    private func rest(_ seconds: Double) async {
        defer { isWoken = false }
        guard !isWoken else { return }
        let sleep = sleep
        let pause = Task { _ = try? await sleep(seconds) }
        self.pause = pause
        await withTaskCancellationHandler { await pause.value } onCancel: { pause.cancel() }
        if self.pause == pause { self.pause = nil }
    }

    private func follow(_ client: IMAPClient) async throws {
        now.folders = try await client.folders().filter(\.holdsMessages)
        now.moves = await client.canMove
        // Known by its name from the last start: now with what the server says of it. One that is gone: the inbox.
        if let folder = now.folder, !now.folders.contains(folder) { now.folder = now.folders.first { $0.raw == folder.raw } }
        if now.folder == nil { show(kept: now.folders.first { $0.use == .inbox } ?? MailFolder(raw: "INBOX", delimiter: nil, flags: [])) }
        while !Task.isCancelled {
            guard let folder = now.folder else { return }
            isWoken = false
            let began = Date()
            try await read(folder, client)
            guard now.folder?.raw == folder.raw, let open else { continue }
            if now.state != .ready {
                var next = now
                (next.state, next.round, next.connection) = (.ready, now.round + 1, UUID())
                now = next
            }
            guard !isWoken else { continue }
            if await client.canWait {
                do {
                    // A server that tells of a change with every answer: once a second at most.
                    if try await client.waitForChange(in: open, isWanted: { [weak self] in await self?.isWoken ?? true }), -began.timeIntervalSinceNow < 1 { await rest(Self.changeWait) }
                } catch MailProblem.refused { await rest(Self.askEvery) } catch MailProblem.folderNotOpen {}
            } else {
                await rest(Self.askEvery)
            }
        }
    }

    /// What is new, what is gone, and the flags of the rest.
    private func read(_ folder: MailFolder, _ client: IMAPClient) async throws {
        let open: IMAPClient.Folder
        if let known = self.open, known.raw == folder.raw { open = known } else { open = try await client.open(folder) }
        // Another folder was asked for meanwhile: looked at after each wait below, else its place would get what is here.
        guard now.folder?.raw == folder.raw else { return }
        // The newest this box itself has shown: the list on the disk may be newer, another pane writes it too.
        let seen = now.entries.map(\.uid).max()
        let uids = try await client.search(in: open)
        let shown = Array(uids.suffix(wanted))
        guard now.folder?.raw == folder.raw else { return }
        var kept: [UInt32: MailEntry] = [:]
        let list = cache.list(of: folder)
        // By what this box itself holds: another pane may have written the new numbering to the disk already, and the mails here still have
        // their old numbers.
        let isKnown = open.uidValidity != nil && now.uidValidity == open.uidValidity
        if isKnown {
            for entry in now.entries { kept[entry.uid] = entry }
        } else {
            // Numbered anew: what is kept under the old numbers goes before anyone can ask for it by a new one.
            if open.uidValidity == nil || list?.uidValidity != open.uidValidity { try? cache.keep(.init(uidValidity: open.uidValidity, entries: [], isComplete: false), of: folder) }
            var next = now
            (next.entries, next.uidValidity) = ([], open.uidValidity)
            now = next
        }
        self.open = open
        let known = shown.filter { kept[$0] != nil }
        for (uid, flags) in try await client.flags(of: known, in: open) { kept[uid]?.take(flags) }
        guard now.folder?.raw == folder.raw else { return }
        var new: [MailEntry] = []
        // Newest first, so that a slow line shows them first; in parts, so that a large folder does not come as one answer.
        let missing = Array(shown.filter { kept[$0] == nil }.reversed())
        for start in stride(from: 0, to: missing.count, by: 100) {
            let part = Array(missing[start..<min(start + 100, missing.count)])
            for entry in try await client.overview(part, in: open).compactMap(MailEntry.init) {
                kept[entry.uid] = entry
                new.append(entry)
            }
            guard now.folder?.raw == folder.raw else { return }
            if missing.count > 100 { now.entries = kept.values.sorted { $0.uid < $1.uid } }
        }
        var next = now
        next.entries = shown.compactMap { kept[$0] }
        next.hasOlder = uids.count > shown.count
        next.isReadOnly = open.isReadOnly
        // Not at the first look at a folder: those were there before.
        // An empty list that is not complete: noted before the first look came to its end.
        if isKnown, list?.isComplete == true || list?.entries.isEmpty == false { next.arrived += new.filter { $0.isUnread && $0.uid > (seen ?? list?.entries.last?.uid ?? 0) } }
        let unread = Set(next.entries.filter(\.isUnread).map(\.uid))
        next.arrived.removeAll { !unread.contains($0.uid) }
        now = next
        try? cache.keep(.init(uidValidity: open.uidValidity, entries: next.entries, isComplete: !next.hasOlder), of: folder)
    }

    // MARK: What a person does

    private func connected(_ place: Place) throws -> (IMAPClient, IMAPClient.Folder) {
        guard let client, let open else { throw MailProblem.lost }
        guard place.account == account.id, now.folder?.raw == place.folder.raw, open.raw == place.folder.raw, open.uidValidity == place.uidValidity,
              place.uidValidity != nil || place.connection == now.connection else { throw MailProblem.folderNotOpen }
        return (client, open)
    }

    /// To its end, also when the one who asked no longer wants it: half of a talk would end the connection.
    private nonisolated func whole<Value: Sendable>(_ work: @escaping @Sendable () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        return try await Task { try await work() }.value
    }

    /// The worker may be in a pause of minutes, where a server has no IDLE: it would not know that the connection is gone.
    private func noticing<Value: Sendable>(_ work: () async throws -> Value) async throws -> Value {
        do { return try await work() } catch {
            if MailProblem.endedTheConnection(error) { await wake() }
            throw error
        }
    }

    /// The whole mail, kept or from the server; nil: it is gone.
    public func mail(_ uid: UInt32, in place: Place) async throws -> Data? {
        if place.uidValidity != nil, cache.list(of: place.folder)?.uidValidity == place.uidValidity, let kept = cache.mail(uid, of: place.folder) { return kept }
        // One at a time: with the arrow keys held down, those passed over are never asked for.
        while let fetching {
            _ = await fetching.result
            try Task.checkCancellation()
        }
        let (client, open) = try connected(place)
        let task = Task { try await client.mail(uid, in: open) }
        fetching = task
        defer { fetching = nil }
        guard let data = try await noticing({ try await task.value }) else { return nil }
        if place.uidValidity != nil, cache.list(of: place.folder)?.uidValidity == place.uidValidity { try? cache.keep(data, uid, of: place.folder) }
        return data
    }

    public func setFlag(_ flag: String, _ on: Bool, of uids: [UInt32], in place: Place) async throws {
        // Before that, without numbers for good, the list may be of this connection and its place of the last one.
        if place.uidValidity == nil, now.state != .ready { throw MailProblem.folderNotOpen }
        let (client, open) = try connected(place)
        try await noticing { try await whole { try await client.setFlag(flag, on, of: uids, in: open) } }
        // A read on its way still has the flags from before.
        isWoken = true
        guard now.place == place else { return }
        var next = now
        for index in next.entries.indices where uids.contains(next.entries[index].uid) {
            switch flag {
            case "\\Seen": next.entries[index].isUnread = !on
            case "\\Flagged": next.entries[index].isFlagged = on
            case "\\Answered": next.entries[index].isAnswered = on
            default: break
            }
        }
        if flag == "\\Seen", on { next.arrived.removeAll { uids.contains($0.uid) } }
        now = next
    }

    /// Whatever goes wrong, the folder is read again and shows what is true.
    public func move(_ uids: [UInt32], in place: Place, to target: MailFolder) async throws {
        guard target.isAnother(than: place.folder) else { throw MailProblem.folderNotOpen }
        // Before that, without numbers for good, the list may be of this connection and its place of the last one.
        if place.uidValidity == nil, now.state != .ready { throw MailProblem.folderNotOpen }
        let (client, open) = try connected(place)
        // A copy would go out of it, and nothing be taken away.
        guard !open.isReadOnly else { throw MailProblem.readOnly }
        do {
            try await whole { try await client.move(uids, in: open, to: target) }
        } catch {
            await wake()
            switch error as? MailProblem {
            case .refused, .notSupported, .folderNotOpen, .readOnly, .inBothFolders: throw error
            default: throw MailProblem.perhapsMoved
            }
        }
        // A read on its way still has them.
        isWoken = true
        cache.forget(uids, of: place.folder)
        guard now.place == place else { return }
        var next = now
        next.entries.removeAll { uids.contains($0.uid) }
        next.arrived.removeAll { uids.contains($0.uid) }
        now = next
    }

    /// At the server; newest first, `page` of them at most.
    public func search(_ query: MailSearch, in place: Place) async throws -> (entries: [MailEntry], isCut: Bool) {
        let (client, open) = try connected(place)
        let all = try await noticing({ try await whole { try await client.search(query, in: open) } }), uids = all.suffix(Self.page)
        guard now.place == place else { throw MailProblem.folderNotOpen }
        let kept = Dictionary(now.entries.map { ($0.uid, $0) }, uniquingKeysWith: { $1 })
        let unknown = uids.filter { kept[$0] == nil }
        let missing = try await noticing({ try await whole { try await client.overview(unknown, in: open) } }).compactMap(MailEntry.init)
        let found = Dictionary(missing.map { ($0.uid, $0) }, uniquingKeysWith: { $1 })
        return (uids.reversed().compactMap { kept[$0] ?? found[$0] }, all.count > uids.count)
    }
}
