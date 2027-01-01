import XCTest
@testable import CmdsCore

/// A mail server in memory: enough of IMAP for one account.
private final class SmallServer: MailTransport, @unchecked Sendable {
    /// What stays when a connection ends.
    final class Store: @unchecked Sendable {
        let lock = NSLock()
        var folders: [String: [(uid: UInt32, flags: Set<String>)]] = ["INBOX": [], "Trash": []]
        var password = "p"
        var idles = true
        var commands: [String] = []
        weak var last: SmallServer?
        var isDown = false
        /// Hangs up when it is asked to wait.
        var hangsUp = false
        /// The answer to a command with this word waits for `release`.
        var hold: String?
        /// Before the numbers of a search.
        var searchPrefix = ""
        /// 0: it says none.
        var validity = 7
        var all: [SmallServer] = []
        /// What the subjects begin with.
        var words = ""
        /// How it moves mails.
        var moves = "MOVE"
        /// What it says no to.
        var refuses: String?
        /// Ends the connection instead of an answer, the command done or not.
        var dies: (word: String, done: Bool)?
        var isReadOnly = false

        func add(_ uid: UInt32, to folder: String = "INBOX", _ flags: Set<String> = []) {
            lock.withLock { folders[folder, default: []].append((uid, flags)) }
            last?.tell("* \(lock.withLock { folders[folder]!.count }) EXISTS\r\n")
        }
        func count(_ word: String) -> Int { lock.withLock { commands.filter { $0.contains(word) }.count } }
    }

    private let store: Store
    private let lock = NSLock()
    private var out = Data("* OK [CAPABILITY IMAP4rev1 AUTH=PLAIN] hi\r\n".utf8)
    private var folder = "INBOX", idle: String?, signIn: String?, isClosed = false

    init(_ store: Store) { self.store = store; store.last = self; store.lock.withLock { store.all.append(self) } }

    /// Only while it waits, as servers do between commands.
    func tell(_ line: String) { lock.withLock { if idle != nil { out.append(Data(line.utf8)) } } }
    func close() { lock.withLock { isClosed = true } }
    func release() {
        lock.withLock {
            store.lock.withLock { store.hold = nil }
            if let line = held { held = nil; answer(line) }
        }
    }
    var isHolding: Bool { lock.withLock { held != nil } }
    private var held: String?

    func receive(within seconds: Double) async throws -> Data {
        let end = Date().addingTimeInterval(seconds)
        while true {
            if let data = try lock.withLock({ () throws -> Data? in
                if isClosed || Task.isCancelled { throw MailProblem.lost }
                if out.isEmpty { return nil }
                defer { out = Data() }
                return out
            }) { return data }
            if end.timeIntervalSinceNow <= 0 { throw MailProblem.timedOut }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
    }

    func send(_ data: Data) async throws {
        try lock.withLock {
            if isClosed || Task.isCancelled { throw MailProblem.lost }
            for line in String(decoding: data, as: UTF8.self).components(separatedBy: "\r\n") where !line.isEmpty { answer(line) }
        }
    }

    private func say(_ text: String) { out.append(Data((text + "\r\n").utf8)) }

    private func answer(_ line: String) {
        if let tag = signIn {
            signIn = nil
            say(Data(base64Encoded: line) == Data("\0u\0\(store.password)".utf8) ? "\(tag) OK" : "\(tag) NO wrong")
            return
        }
        if let word = store.lock.withLock({ store.hold }), line.contains(word) { held = line; return }
        if line == "DONE" { say("\(idle ?? "?") OK"); idle = nil; return }
        let words = line.components(separatedBy: " "), tag = words[0], rest = words.dropFirst().joined(separator: " ")
        store.lock.withLock { store.commands.append(rest) }
        if let word = store.lock.withLock({ store.refuses }), rest.hasPrefix(word) { return say("\(tag) NO not now") }
        let dies = store.lock.withLock { store.dies }.flatMap { rest.hasPrefix($0.word) ? $0 : nil }
        if let dies, !dies.done { isClosed = true; return }
        defer { if dies != nil { isClosed = true; out = Data() } }
        func mails() -> [(uid: UInt32, flags: Set<String>)] { store.lock.withLock { store.folders[folder]! } }
        func uids(_ set: String) -> [UInt32] {
            set.components(separatedBy: ",").flatMap { part -> [UInt32] in
                let ends = part.components(separatedBy: ":").compactMap(UInt32.init)
                return ends.count == 2 ? Array(ends.min()!...ends.max()!) : ends
            }
        }
        if rest.hasPrefix("AUTHENTICATE") { signIn = tag; return say("+ ") }
        if rest.hasPrefix("CAPABILITY") { say("* CAPABILITY IMAP4rev1 \(store.moves)\(store.idles ? " IDLE" : "")") }
        if rest.hasPrefix("LIST") { say("* LIST () \"/\" INBOX"); say("* LIST (\\Trash) \"/\" Trash") }
        if rest.hasPrefix("SELECT") {
            folder = rest.contains("Trash") ? "Trash" : "INBOX"
            let validity = store.lock.withLock { store.validity }
            say("* \(mails().count) EXISTS"); if validity > 0 { say("* OK [UIDVALIDITY \(validity)]") }
            if store.lock.withLock({ store.isReadOnly }) { return say("\(tag) OK [READ-ONLY]") }
        }
        if rest.hasPrefix("UID MOVE") || rest.hasPrefix("UID COPY") {
            let wanted = Set(uids(words[3]))
            store.lock.withLock {
                let chosen = store.folders[folder]!.filter { wanted.contains($0.uid) }
                store.folders["Trash"]! += chosen.map { ($0.uid + 100, $0.flags) }
                if rest.hasPrefix("UID MOVE") { store.folders[folder]!.removeAll { wanted.contains($0.uid) } }
            }
        }
        if rest.hasPrefix("UID EXPUNGE") {
            let wanted = Set(uids(words[3]))
            store.lock.withLock { store.folders[folder]!.removeAll { wanted.contains($0.uid) && $0.flags.contains("\\Deleted") } }
        }
        if rest.hasPrefix("UID SEARCH") { say("* SEARCH " + store.lock.withLock { store.searchPrefix } + mails().map { "\($0.uid)" }.joined(separator: " ")) }
        if rest.hasPrefix("UID FETCH") {
            let wanted = Set(uids(words[3]))
            for (index, mail) in mails().enumerated() where wanted.contains(mail.uid) {
                let header = "From: a@a.example\r\nSubject: \(store.lock.withLock { store.words })mail \(mail.uid)\r\n\r\n"
                let part = rest.contains("HEADER") ? " BODY[HEADER] {\(header.utf8.count)}\r\n\(header)" : rest.contains("BODY.PEEK[]") ? " BODY[]<0> {4}\r\nmail" : ""
                say("* \(index + 1) FETCH (UID \(mail.uid) FLAGS (\(mail.flags.joined(separator: " ")))\(part))")
            }
        }
        if rest.hasPrefix("UID STORE") {
            let wanted = Set(uids(words[3])), flags = Set(words[5...].joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: "()")).components(separatedBy: " "))
            store.lock.withLock {
                for index in store.folders[folder]!.indices where wanted.contains(store.folders[folder]![index].uid) {
                    if words[4].hasPrefix("+") { store.folders[folder]![index].flags.formUnion(flags) } else { store.folders[folder]![index].flags.subtract(flags) }
                }
            }
        }
        if rest == "IDLE" {
            if store.lock.withLock({ store.hangsUp }) { isClosed = true; return }
            idle = tag
            return say("+ ")
        }
        say("\(tag) OK")
    }
}

final class MailBoxTests: XCTestCase {
    private let account = MailAccount(name: "A", address: "u@a.example", user: "u", incoming: .init(host: "h", port: 993), outgoing: .init(host: "h", port: 465))
    private var support: URL!

    override func setUpWithError() throws {
        support = FileManager.default.temporaryDirectory.appendingPathComponent("mailbox-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: support) }

    /// The waits asked for; each ends at once, but those of five minutes.
    private final class Waits: @unchecked Sendable {
        let lock = NSLock()
        var all: [Double] = []
        func wait(_ seconds: Double) async throws {
            lock.withLock { all.append(seconds) }
            if seconds == MailBox.askEvery || lock.withLock({ all.count }) > 12 { try await Task.sleep(nanoseconds: 60_000_000_000) }
        }
    }

    private func box(_ store: SmallServer.Store, password: String? = "p", waits: Waits = Waits(), clock: @escaping @Sendable () -> Date = { Date() }) -> MailBox {
        MailBox(account, cache: MailCache(support: support, account: account.id), password: { password },
                connect: { _ in
                    if store.lock.withLock({ store.isDown }) { throw MailProblem.cannotConnect("down") }
                    return SmallServer(store)
                }, sleep: { try await waits.wait($0) }, clock: clock, changed: { _ in })
    }

    /// A server that takes the sign-in and hangs up is asked less and less often; one that held for a while at once.
    func testAServerThatHangsUpAfterEachReading() async throws {
        let store = SmallServer.Store()
        store.add(1)
        store.hangsUp = true
        let waits = Waits(), soon = box(store, waits: waits)
        await soon.start()
        _ = try await until(soon, "tries") { _ in waits.lock.withLock { waits.all.count } > 6 }
        await soon.stop()
        XCTAssertEqual(Array(waits.all.prefix(6)), [5, 10, 20, 40, 80, 160])

        final class Clock: @unchecked Sendable {
            let lock = NSLock()
            var minutes = 0.0
            func now() -> Date { lock.withLock { minutes += 1; return Date(timeIntervalSince1970: minutes * 61) } }
        }
        let clock = Clock(), later = Waits(), held = box(store, waits: later, clock: { clock.now() })
        await held.start()
        _ = try await until(held, "tries") { _ in later.lock.withLock { later.all.count } > 3 }
        await held.stop()
        XCTAssertEqual(Array(later.all.prefix(3)), [5, 5, 5])
    }

    /// Two panes with one account write one list: each tells of the new mail.
    func testNewMailInTwoPanes() async throws {
        let store = SmallServer.Store()
        store.add(1)
        store.idles = false
        let one = box(store), two = box(store)
        for each in [one, two] {
            await each.start()
            _ = try await until(each, "read") { $0.state == .ready && $0.entries.map(\.uid) == [1] }
        }
        store.add(2)
        for each in [one, two] {
            await each.refresh()
            _ = try await until(each, "new") { $0.arrived.map(\.uid) == [2] }
            await each.stop()
        }
    }

    private func until(_ box: MailBox, _ what: String, _ test: (MailBox.Snapshot) -> Bool) async throws -> MailBox.Snapshot {
        for _ in 0..<5000 {
            let now = await box.snapshot
            if test(now) { return now }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        let now = await box.snapshot
        XCTFail("\(what): \(now)")
        return now
    }

    /// A folder known by its name from the last start is the server's own once that answered; one that is gone gives way to the inbox.
    func testStartsInASavedFolder() async throws {
        let store = SmallServer.Store()
        store.add(7, to: "Trash")
        let box = box(store)
        await box.start(MailFolder(savedName: "Trash"))
        var now = try await until(box, "read") { $0.state == .ready }
        XCTAssertEqual(now.folder?.use, .trash)
        XCTAssertEqual(now.folder?.savedName, "Trash")
        XCTAssertEqual(now.entries.map(\.uid), [7])

        await box.start(MailFolder(savedName: "Gone"))
        now = try await until(box, "inbox") { $0.state == .ready }
        XCTAssertEqual(now.folder?.use, .inbox)
        await box.stop()
    }

    func testReadsFollowsAndMoves() async throws {
        let store = SmallServer.Store()
        for uid in 1...3 as ClosedRange<UInt32> { store.add(uid, uid == 1 ? ["\\Seen"] : []) }
        let box = box(store)
        await box.start()
        var now = try await until(box, "read") { $0.state == .ready }
        XCTAssertEqual(now.entries.map(\.subject), ["mail 1", "mail 2", "mail 3"])
        XCTAssertEqual(now.arrived, [], "they were there before")
        XCTAssertEqual(now.folders.map(\.name), ["INBOX", "Trash"])

        // The server tells of a new one.
        _ = try await until(box, "waits") { _ in store.count("IDLE") > 0 }
        store.add(4)
        now = try await until(box, "new mail") { $0.entries.count == 4 }
        XCTAssertEqual(now.arrived.map(\.uid), [4])

        try await box.setFlag("\\Seen", true, of: [4], in: try XCTUnwrap(now.place))
        now = try await until(box, "read") { $0.entries.map(\.uid) == [1, 2, 3, 4] && $0.arrived.isEmpty && !$0.entries[3].isUnread }
        let mail = try await box.mail(3, in: try XCTUnwrap(now.place))
        XCTAssertEqual(mail, Data("mail".utf8))
        await box.stop()

        // Without a server: from what was kept.
        store.lock.withLock { store.isDown = true }
        let offline = self.box(store)
        await offline.start(now.folders[0])
        now = try await until(offline, "offline") { if case .offline = $0.state { true } else { false } }
        XCTAssertFalse(now.entries.isEmpty)
        let kept = try await offline.mail(3, in: try XCTUnwrap(now.place))
        XCTAssertEqual(kept, Data("mail".utf8))
        do { _ = try await offline.mail(1, in: try XCTUnwrap(now.place)); XCTFail("not kept") } catch { XCTAssertEqual(error as? MailProblem, .lost) }
        await offline.stop()
    }

    /// What a pane asks for again goes by this number (`MailOpening`): one more for a new connection, and for another folder on the same one.
    func testCountsHowOftenItIsReady() async throws {
        let store = SmallServer.Store()
        store.add(1)
        let box = box(store)
        await box.start()
        var now = try await until(box, "ready") { $0.state == .ready }
        XCTAssertEqual(now.round, 1)
        store.last?.close()
        now = try await until(box, "ready again") { $0.state == .ready && $0.round > 1 }
        XCTAssertEqual(now.round, 2)
        await box.show(try XCTUnwrap(now.folders.first { $0.use == .trash }))
        now = try await until(box, "the other folder") { $0.state == .ready && $0.folder?.use == .trash }
        XCTAssertEqual(now.round, 3)
        await box.stop()
    }

    /// Where a server has no IDLE the worker sleeps for minutes: a mail that finds the connection gone wakes it.
    func testAMailThatFindsTheConnectionGoneEndsThePause() async throws {
        let store = SmallServer.Store(), waits = Waits()
        store.idles = false
        store.add(1)
        let box = box(store, waits: waits)
        await box.start()
        let now = try await until(box, "ready") { _ in waits.lock.withLock { waits.all.contains(MailBox.askEvery) } }
        store.last?.close()
        do { _ = try await box.mail(1, in: try XCTUnwrap(now.place)); XCTFail("no connection") } catch { XCTAssertEqual(error as? MailProblem, .lost) }
        _ = try await until(box, "ready again") { $0.state == .ready && $0.round == 2 }
        let mail = try await box.mail(1, in: try XCTUnwrap(now.place))
        XCTAssertNotNil(mail)
        await box.stop()
    }

    /// The pane may be a connection behind: without numbers for good the mark could reach another mail.
    func testAMarkOfAnEarlierConnectionIsRefusedWithoutNumbersForGood() async throws {
        let store = SmallServer.Store()
        store.validity = 0
        store.add(1)
        let box = box(store)
        await box.start()
        let then = try await until(box, "read") { $0.state == .ready }
        let place = try XCTUnwrap(then.place)
        XCTAssertNil(place.uidValidity)
        store.last?.close()
        let now = try await until(box, "ready again") { $0.state == .ready && $0.round == then.round + 1 }
        do { try await box.setFlag("\\Seen", true, of: [1], in: place); XCTFail("marked") } catch { XCTAssertEqual(error as? MailProblem, .folderNotOpen) }
        XCTAssertEqual(store.count("UID STORE"), 0)
        try await box.setFlag("\\Seen", true, of: [1], in: try XCTUnwrap(now.place))
        XCTAssertEqual(store.count("UID STORE"), 1)
        await box.stop()
    }

    // MARK: Moves (#1472)

    private func opened(_ store: SmallServer.Store) async throws -> (MailBox, MailBox.Snapshot, MailFolder) {
        for uid in 1...3 { store.add(UInt32(uid)) }
        let box = box(store)
        await box.start()
        let now = try await until(box, "read") { $0.state == .ready && $0.entries.count == 3 }
        return (box, now, try XCTUnwrap(now.folders.first { $0.use == .trash }))
    }
    private func problem(_ work: () async throws -> Void) async -> MailProblem? {
        do { try await work() } catch { return error as? MailProblem ?? .cannotConnect("\(error)") }
        return nil
    }
    private func uids(_ store: SmallServer.Store, _ folder: String) -> [UInt32] { store.lock.withLock { store.folders[folder]!.map(\.uid) } }

    func testAMoveTakesOnlyTheseMails() async throws {
        for moves in ["MOVE", "UIDPLUS"] {
            let store = SmallServer.Store()
            store.moves = moves
            let (box, now, trash) = try await opened(store)
            XCTAssertTrue(now.canMove)
            try await box.move([2], in: try XCTUnwrap(now.place), to: trash)
            let after = await box.snapshot
            XCTAssertEqual(after.entries.map(\.uid), [1, 3])
            XCTAssertEqual(uids(store, "INBOX"), [1, 3])
            XCTAssertEqual(uids(store, "Trash"), [102])
            await box.stop()
        }
    }

    func testAServerThatCannotMoveSaysSo() async throws {
        let store = SmallServer.Store()
        store.moves = "ID"
        let (box, now, _) = try await opened(store)
        XCTAssertFalse(now.canMove)
        await box.stop()

        let locked = SmallServer.Store()
        locked.isReadOnly = true
        let (reader, then, _) = try await opened(locked)
        XCTAssertTrue(then.isReadOnly)
        XCTAssertFalse(then.canMove)
        await reader.stop()

        // Chosen while the pane did not know yet: a copy must not go out of it either.
        let copies = SmallServer.Store()
        (copies.isReadOnly, copies.moves) = (true, "UIDPLUS")
        let (copier, now2, trash) = try await opened(copies)
        let refused = await problem { try await copier.move([1], in: now2.place!, to: trash) }
        XCTAssertEqual(refused, .readOnly)
        XCTAssertEqual(copies.count("UID COPY"), 0)
        await copier.stop()
    }

    /// The folder was left, or numbered anew, before the move's time came: the same numbers are other mails.
    func testAMoveGoesWhereItWasChosenOrNowhere() async throws {
        let store = SmallServer.Store()
        let (box, now, trash) = try await opened(store)
        let place = try XCTUnwrap(now.place), inbox = try XCTUnwrap(now.folder)
        store.add(2, to: "Trash")
        await box.show(trash)
        _ = try await until(box, "the other folder") { $0.state == .ready && $0.folder?.raw == "Trash" && $0.entries.count == 1 }
        let left = await problem { try await box.move([2], in: place, to: trash) }
        XCTAssertEqual(left, .folderNotOpen)
        await box.show(inbox)
        store.lock.withLock { store.validity = 8 }
        store.last?.close()
        let anew = try await until(box, "numbered anew") { $0.state == .ready && $0.place != place && $0.folder?.raw == "INBOX" && $0.entries.count == 3 }
        let old = await problem { try await box.move([2], in: place, to: trash) }
        XCTAssertEqual(old, .folderNotOpen)
        XCTAssertEqual(store.count("UID MOVE"), 0)
        await box.stop()
    }

    func testWithoutNumbersForGoodAMoveDiesWithItsConnection() async throws {
        let store = SmallServer.Store()
        store.validity = 0
        let (box, then, trash) = try await opened(store)
        store.last?.close()
        let now = try await until(box, "ready again") { $0.state == .ready && $0.round == then.round + 1 }
        XCTAssertNotEqual(then.place, now.place)
        let late = await problem { try await box.move([1], in: then.place!, to: trash) }
        XCTAssertEqual(late, .folderNotOpen)
        XCTAssertEqual(store.count("UID MOVE"), 0)
        try await box.move([1], in: try XCTUnwrap(now.place), to: trash)
        XCTAssertEqual(uids(store, "INBOX"), [2, 3])
        await box.stop()
    }

    func testARefusedMoveLeavesTheMail() async throws {
        let store = SmallServer.Store()
        store.refuses = "UID MOVE"
        let (box, now, trash) = try await opened(store)
        _ = try await until(box, "waits") { _ in store.count("IDLE") > 0 }
        let reads = store.count("UID SEARCH")
        let refused = await problem { try await box.move([1], in: now.place!, to: trash) }
        XCTAssertEqual(refused, .refused("not now"))
        _ = try await until(box, "the folder is read again") { _ in store.count("UID SEARCH") > reads }
        let after = await box.snapshot
        XCTAssertEqual(after.entries.map(\.uid), [1, 2, 3])
        await box.stop()
    }

    func testALostConnectionLeavesItToTheServer() async throws {
        for (word, done) in [("UID MOVE", true), ("UID MOVE", false), ("UID EXPUNGE", true)] {
            let store = SmallServer.Store()
            if word == "UID EXPUNGE" { store.moves = "UIDPLUS" }
            store.dies = (word, done)
            let (box, now, trash) = try await opened(store)
            let lost = await problem { try await box.move([1], in: now.place!, to: trash) }
            XCTAssertEqual(lost, .perhapsMoved)
            let after = try await until(box, "read again") { $0.state == .ready && $0.round == now.round + 1 }
            XCTAssertEqual(after.entries.map(\.uid), done ? [2, 3] : [1, 2, 3], "what is true at the server")
            XCTAssertEqual(store.count(word), 1, "not tried again")
            await box.stop()
        }
    }

    func testACopyThatCannotBeTakenOutStaysInBoth() async throws {
        for word in ["UID STORE", "UID EXPUNGE"] {
            let store = SmallServer.Store()
            store.moves = "UIDPLUS"
            store.refuses = word
            let (box, now, trash) = try await opened(store)
            let both = await problem { try await box.move([1], in: now.place!, to: trash) }
            XCTAssertEqual(both, .inBothFolders)
            let same = await box.snapshot
            XCTAssertEqual(same.round, now.round, "the connection stays")
            XCTAssertEqual(uids(store, "INBOX"), [1, 2, 3])
            XCTAssertEqual(uids(store, "Trash"), [101])
            XCTAssertFalse(store.lock.withLock { store.folders["INBOX"]!.contains { $0.flags.contains("\\Deleted") } }, "another program would delete it later")
            await box.stop()
        }
    }

    func testOfflineNothingIsMovedOrMarked() async throws {
        let store = SmallServer.Store()
        let (box, now, trash) = try await opened(store)
        store.lock.withLock { store.isDown = true }
        store.last?.close()
        _ = try await until(box, "offline") { if case .offline = $0.state { true } else { false } }
        let moved = await problem { try await box.move([1], in: now.place!, to: trash) }
        XCTAssertEqual(moved, .lost)
        let marked = await problem { try await box.setFlag("\\Flagged", true, of: [1], in: now.place!) }
        XCTAssertEqual(marked, .lost)
        await box.stop()
    }

    func testMarksOfAPersonGoToTheseMailsAlone() async throws {
        let store = SmallServer.Store()
        let (box, now, _) = try await opened(store)
        for (flag, on) in [("\\Seen", true), ("\\Flagged", true), ("\\Seen", false), ("\\Flagged", false)] {
            try await box.setFlag(flag, on, of: [1, 3], in: now.place!)
            XCTAssertEqual(store.lock.withLock { store.folders["INBOX"]!.filter { $0.flags.contains(flag) }.map(\.uid) }, on ? [1, 3] : [])
            let after = await box.snapshot
            XCTAssertEqual(after.entries.filter { flag == "\\Seen" ? !$0.isUnread : $0.isFlagged }.map(\.uid), on ? [1, 3] : [])
        }
        await box.stop()
    }

    /// The second of the two questions of a search.
    func testASearchThatLosesTheConnectionEndsThePause() async throws {
        let store = SmallServer.Store(), waits = Waits()
        store.idles = false
        store.add(1)
        let box = box(store, waits: waits)
        await box.start()
        let now = try await until(box, "ready") { _ in waits.lock.withLock { waits.all.contains(MailBox.askEvery) } }
        let place = try XCTUnwrap(now.place)
        store.add(2)
        store.lock.withLock { store.hold = "UID FETCH" }
        let search = Task { try await box.search(.init(), in: place) }
        _ = try await until(box, "asked for the mail the list does not have") { _ in store.last?.isHolding == true }
        // Before the end of this connection: the next one is not to be held.
        store.lock.withLock { store.hold = nil }
        store.last?.close()
        do { _ = try await search.value; XCTFail("no connection") } catch { XCTAssertEqual(error as? MailProblem, .lost) }
        _ = try await until(box, "ready again") { $0.state == .ready && $0.round == 2 }
        await box.stop()
    }

    func testAnotherFolderAndOlderMails() async throws {
        let store = SmallServer.Store()
        for uid in 1...UInt32(MailBox.page + 50) { store.add(uid) }
        store.add(9, to: "Trash")
        let box = box(store)
        await box.start()
        var now = try await until(box, "read") { $0.state == .ready }
        XCTAssertEqual(now.entries.count, MailBox.page)
        XCTAssertEqual(now.entries.last?.uid, UInt32(MailBox.page + 50))
        XCTAssertTrue(now.hasOlder)
        _ = try await until(box, "waits") { _ in store.count("IDLE") > 0 }
        await box.showOlder()
        now = try await until(box, "older") { !$0.hasOlder }
        XCTAssertEqual(now.entries.count, MailBox.page + 50)
        XCTAssertEqual(now.arrived, [], "older ones are not new")
        await box.show(now.folders[1])
        now = try await until(box, "Trash") { $0.entries.map(\.uid) == [9] }
        await box.stop()
    }

    /// Another folder is asked for while the flags of this one are read: its list must not get this one's mails, on the screen or on the Mac.
    func testAnotherFolderWhileTheFlagsAreRead() async throws {
        let store = SmallServer.Store()
        for uid in 1...3 as ClosedRange<UInt32> { store.add(uid) }
        store.add(3, to: "Trash")
        let box = box(store)
        await box.start()
        var now = try await until(box, "waits") { $0.state == .ready && store.count("IDLE") > 0 }
        let (inbox, trash) = (try XCTUnwrap(now.folder), now.folders[1]), place = try XCTUnwrap(now.place)
        store.lock.withLock { store.hold = "(UID FLAGS)" }
        await box.refresh()
        let server = try XCTUnwrap(store.last)
        _ = try await until(box, "holds") { _ in server.isHolding }
        await box.show(trash)
        server.release()
        now = try await until(box, "Trash") { $0.state == .ready }
        XCTAssertEqual(now.entries.map(\.uid), [3])
        let cache = MailCache(support: support, account: account.id)
        XCTAssertEqual(cache.list(of: trash)?.entries.map(\.uid), [3])
        XCTAssertEqual(cache.list(of: inbox)?.entries.map(\.uid), [1, 2, 3])

        // What a person chose in the inbox does not reach the mail of that number here.
        for act in [{ try await box.setFlag("\\Seen", true, of: [3], in: place) },
                    { _ = try await box.mail(3, in: place) }, { _ = try await box.search(.init(), in: place) }] as [() async throws -> Void] {
            do { try await act(); XCTFail("was done") } catch { XCTAssertEqual(error as? MailProblem, .folderNotOpen) }
        }
        XCTAssertEqual(store.count("UID STORE"), 0)
        await box.stop()
    }

    /// A folder asked for just after the last read, before the wait began: it does not wait 25 minutes.
    func testAFolderAskedForBeforeTheWait() async throws {
        let store = SmallServer.Store()
        store.add(9, to: "Trash")
        store.lock.withLock { store.hold = "IDLE" }
        let box = box(store)
        await box.start()
        let server = try await { () async throws -> SmallServer in
            while store.last?.isHolding != true { try await Task.sleep(nanoseconds: 1_000_000) }
            return try XCTUnwrap(store.last)
        }()
        let folders = await box.snapshot.folders
        await box.show(folders[1])
        let before = await box.snapshot.state
        XCTAssertEqual(before, .connecting, "not an empty folder")
        server.release()
        _ = try await until(box, "Trash") { $0.entries.map(\.uid) == [9] }
        await box.stop()
    }

    /// A mail passed over with the arrow keys: the connection stays, and those between are not fetched.
    func testAMailNoLongerWantedKeepsTheConnection() async throws {
        let store = SmallServer.Store()
        for uid in 1...4 as ClosedRange<UInt32> { store.add(uid) }
        let box = box(store)
        await box.start()
        let ready = try await until(box, "waits") { $0.state == .ready && store.count("IDLE") > 0 }
        let place = try XCTUnwrap(ready.place)
        store.lock.withLock { store.hold = "BODY.PEEK[]" }
        let tasks = (1...3).map { uid in Task { try await box.mail(UInt32(uid), in: place) } }
        let server = try XCTUnwrap(store.last)
        _ = try await until(box, "holds") { _ in server.isHolding }
        tasks.forEach { $0.cancel() }
        try await Task.sleep(nanoseconds: 20_000_000)
        server.release()
        let mail = try await box.mail(4, in: place)
        XCTAssertEqual(mail, Data("mail".utf8))
        XCTAssertLessThanOrEqual(store.count("BODY.PEEK[]"), 2, "the first and the last")
        XCTAssertTrue(store.last === server, "one connection")
        await box.stop()
    }

    func testStartsAndStopsAtOnceLeaveNoWorker() async throws {
        let store = SmallServer.Store()
        let box = box(store)
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<20 { group.addTask { if index % 5 == 4 { await box.stop() } else { await box.start() } } }
        }
        await box.stop()
        try await Task.sleep(nanoseconds: 50_000_000)
        let count = store.count("UID SEARCH"), state = await box.snapshot.state
        XCTAssertEqual(state, .stopped)
        await box.refresh()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(store.count("UID SEARCH"), count)
    }

    /// Folder and numbering are the same in two accounts; the mails are not.
    func testAnotherAccountsMailsAreNotTouched() async throws {
        let store = SmallServer.Store()
        store.add(1)
        let mine = box(store)
        await mine.start()
        let now = try await until(mine, "read") { $0.state == .ready }
        let other = MailBox(MailAccount(name: "B", address: "b@b.example", user: "u", incoming: account.incoming, outgoing: account.outgoing), cache: MailCache(support: support, account: UUID()),
                            password: { "p" }, connect: { _ in SmallServer(store) }, changed: { _ in })
        await other.start()
        _ = try await until(other, "read") { $0.state == .ready }
        do { try await other.setFlag("\\Seen", true, of: [1], in: try XCTUnwrap(now.place)); XCTFail("marked") } catch { XCTAssertEqual(error as? MailProblem, .folderNotOpen) }
        XCTAssertEqual(store.count("UID STORE"), 0)
        await mine.stop()
        await other.stop()
    }

    /// A large mail on its way does not hold up the end.
    func testStopsWhileAMailIsFetched() async throws {
        let store = SmallServer.Store()
        store.add(1)
        let box = box(store)
        await box.start()
        let ready = try await until(box, "read") { $0.state == .ready }
        let place = try XCTUnwrap(ready.place)
        store.lock.withLock { store.hold = "BODY.PEEK[]" }
        let fetch = Task { try await box.mail(1, in: place) }
        let server = try XCTUnwrap(store.last)
        _ = try await until(box, "holds") { _ in server.isHolding }
        let start = Date()
        await box.stop()
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        do { _ = try await fetch.value; XCTFail("was cut") } catch {}
    }

    /// The server numbers the folder anew while two panes show it. The second one finds the new numbering on the disk, and must not take its own
    /// old mails for it: a row would open, and mark, another mail.
    func testNumberedAnewInTwoPanes() async throws {
        let store = SmallServer.Store()
        for uid in 1...3 { store.add(UInt32(uid)) }
        store.idles = false
        let one = box(store), two = box(store)
        for each in [one, two] {
            await each.start()
            _ = try await until(each, "read") { $0.state == .ready && $0.entries.map(\.subject) == ["mail 1", "mail 2", "mail 3"] }
        }
        store.lock.withLock { (store.validity, store.words) = (8, "new ") }
        for server in store.lock.withLock({ store.all }) { server.close() }
        for each in [two, one] {
            // The connection is found to be lost, and then made again.
            for _ in 0..<200 where await each.snapshot.uidValidity != 8 { await each.refresh(); try await Task.sleep(nanoseconds: 20_000_000) }
            let now = try await until(each, "anew") { $0.state == .ready && $0.uidValidity == 8 }
            XCTAssertEqual(now.entries.map(\.subject), ["new mail 1", "new mail 2", "new mail 3"])
        }
        let folder = await two.snapshot.folder
        let list = try XCTUnwrap(MailCache(support: support, account: account.id).list(of: try XCTUnwrap(folder)))
        XCTAssertEqual(list.entries.map(\.subject), ["new mail 1", "new mail 2", "new mail 3"])
        for each in [one, two] { await each.stop() }
    }

    /// The same number twice must not end cmds.
    func testAServerThatNamesAMailTwice() async throws {
        let store = SmallServer.Store()
        store.add(5)
        store.lock.withLock { store.searchPrefix = "5 5 " }
        let box = box(store)
        await box.start()
        let now = try await until(box, "read") { $0.state == .ready }
        XCTAssertEqual(now.entries.map(\.uid), [5])
        let found = try await box.search(.init(), in: try XCTUnwrap(now.place))
        XCTAssertEqual(found.entries.map(\.uid), [5])
        XCTAssertFalse(found.isCut)
        await box.stop()
    }

    /// The end of each repeat.
    func testWaitsLongerAndStopsWhereAPersonIsNeeded() async throws {
        let store = SmallServer.Store()
        store.isDown = true
        let waits = Waits()
        let down = box(store, waits: waits)
        await down.start()
        _ = try await until(down, "tries") { _ in waits.lock.withLock { waits.all.count } > 12 }
        XCTAssertEqual(waits.lock.withLock { waits.all }, [5, 10, 20, 40, 80, 160, 320, 640, 900, 900, 900, 900, 900])
        await down.stop()
        let state = await down.snapshot.state
        XCTAssertEqual(state, .stopped)

        store.isDown = false
        let refused = Waits(), wrong = box(store, password: "wrong", waits: refused)
        await wrong.start()
        _ = try await until(wrong, "refused") { if case .needsPerson(.signInRefused) = $0.state { true } else { false } }
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(store.count("AUTHENTICATE"), 1, "one try")
        XCTAssertEqual(refused.all, [])
        let none = box(store, password: nil)
        await none.start()
        _ = try await until(none, "none") { $0.state == .needsPassword }

        // A server that does not tell by itself.
        store.idles = false
        let asked = Waits(), asks = box(store, waits: asked)
        await asks.start()
        _ = try await until(asks, "asks later") { _ in asked.lock.withLock { asked.all } == [300] }
        store.add(5)
        await asks.refresh()
        _ = try await until(asks, "at once when asked to") { $0.entries.map(\.uid) == [5] }
        await asks.stop()
    }
}
