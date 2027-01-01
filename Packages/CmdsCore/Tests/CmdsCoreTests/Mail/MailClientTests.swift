import XCTest
@testable import CmdsCore

/// A server that follows a script: for each line it expects, what it answers. Nothing touches the network.
private final class ScriptedServer: MailTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var out: Data
    private var steps: [(expects: String, answers: String)]
    private var _sent = Data()
    private(set) var closed = false
    var sent: String { lock.withLock { String(decoding: _sent, as: UTF8.self) } }

    init(greeting: String, _ steps: [(String, String)]) {
        out = Data(greeting.utf8)
        self.steps = steps.map { (expects: $0.0, answers: $0.1) }
    }

    func send(_ data: Data) async throws {
        try lock.withLock {
            // As the real connection does.
            if Task.isCancelled { closed = true; throw MailProblem.lost }
            _sent.append(data)
            let text = String(decoding: data, as: UTF8.self)
            guard let step = steps.first else { throw isLostAtTheEnd ? MailProblem.lost : Unexpected(got: text, wanted: "nothing more") }
            guard text.hasPrefix(step.expects) else { throw Unexpected(got: text, wanted: step.expects) }
            steps.removeFirst()
            out.append(Data(step.answers.utf8))
        }
        // The answer is there before the one who sent knows that it was sent.
        let end = Date().addingTimeInterval(10)
        while holdsDone, data == Data("DONE\r\n".utf8), end.timeIntervalSinceNow > 0 { try await Task.sleep(nanoseconds: 1_000_000) }
    }

    private var _holdsDone = false
    var holdsDone: Bool {
        get { lock.withLock { _holdsDone } }
        set { lock.withLock { _holdsDone = newValue } }
    }

    var isLostAtTheEnd = false

    func say(_ text: String) { lock.withLock { out.append(Data(text.utf8)) } }

    /// Waits for what comes, as a real connection does.
    var isPatient = false

    func receive(within seconds: Double) async throws -> Data {
        let end = Date().addingTimeInterval(seconds)
        while isPatient, end.timeIntervalSinceNow > 0, lock.withLock({ out.isEmpty && !closed }) { try await Task.sleep(nanoseconds: 1_000_000) }
        return try lock.withLock {
            guard !out.isEmpty else { throw steps.isEmpty ? MailProblem.lost : MailProblem.timedOut }
            defer { out = Data() }
            return out
        }
    }

    func close() { lock.withLock { closed = true } }

    struct Unexpected: Error { let got: String, wanted: String }
}

final class MailClientTests: XCTestCase {
    private let ready = "* OK [CAPABILITY IMAP4rev1 AUTH=PLAIN] hi\r\n"
    private let signedIn = [("C1 AUTHENTICATE PLAIN\r\n", "+ \r\n"), ("AHUAcA==\r\n", "C1 OK done\r\n")]

    private func client(_ steps: [(String, String)], offers: String = "UIDPLUS MOVE IDLE") async throws -> (IMAPClient, ScriptedServer) {
        let server = ScriptedServer(greeting: ready, signedIn + [("C2 CAPABILITY\r\n", "* CAPABILITY IMAP4rev1 \(offers)\r\nC2 OK\r\n")] + steps)
        let client = IMAPClient(server)
        try await client.signIn(user: "u", password: "p")
        return (client, server)
    }

    private func problem(_ work: () async throws -> Void) async -> MailProblem? {
        do { try await work() } catch { return error as? MailProblem ?? .cannotConnect("\(error)") }
        return nil
    }

    private let inbox = MailFolder(raw: "INBOX", delimiter: "/", flags: [])
    private let trash = MailFolder(raw: "Trash", delimiter: "/", flags: [])
    private let opening = ("C3 SELECT \"INBOX\"\r\n", "* 2 EXISTS\r\n* OK [UIDVALIDITY 7]\r\nC3 OK\r\n")

    /// With the inbox open: the next command is C4.
    private func opened(_ steps: [(String, String)], offers: String = "UIDPLUS MOVE IDLE") async throws -> (IMAPClient, ScriptedServer, IMAPClient.Folder) {
        let (client, server) = try await client([opening] + steps, offers: offers)
        return (client, server, try await client.open(inbox))
    }

    func testReadsAFolder() async throws {
        let (client, server) = try await client([
            ("C3 LIST", "* LIST () \"/\" INBOX\r\n* LIST (\\Trash) \"/\" {5}\r\nTrash\r\nC3 OK\r\n"),
            ("C4 SELECT \"INBOX\"\r\n", "* 2 EXISTS\r\n* OK [UIDVALIDITY 7] x\r\nC4 OK [READ-ONLY] x\r\n"),
            ("C5 UID SEARCH ALL\r\n", "* SEARCH 9 4\r\nC5 OK\r\n"),
            ("C6 UID FETCH 4,9 (", "* 1 FETCH (UID 4 FLAGS ())\r\n* 1 FETCH (UID 4 FLAGS () BODY[HEADER] {4}\r\nA: b)\r\nC6 OK\r\n"),
        ])
        let folders = try await client.folders()
        XCTAssertEqual(folders.map(\.use), [.inbox, .trash])
        let folder = try await client.open(folders[0])
        XCTAssertEqual(folder, .init(raw: "INBOX", uidValidity: 7, count: 2, isReadOnly: true))
        let uids = try await client.search(in: folder)
        XCTAssertEqual(uids, [4, 9])
        let mails = try await client.overview(uids, in: folder)
        XCTAssertEqual(mails.map(\.uid), [4], "one message, the change of its flags is not another")
        XCTAssertFalse(server.closed)
    }

    func testAWrongPasswordIsToldAndTheConnectionStays() async throws {
        let server = ScriptedServer(greeting: ready, [signedIn[0], ("AHUAcA==\r\n", "C1 NO [AUTHENTICATIONFAILED] Invalid\u{1B}[2J credentials\r\n")])
        let problem = await problem { try await IMAPClient(server).signIn(user: "u", password: "p") }
        XCTAssertEqual(problem, .signInRefused("Invalid[2J credentials"), "without the control characters")
        XCTAssertFalse(server.closed)
        let busy = ScriptedServer(greeting: ready, [signedIn[0], ("AHUAcA==\r\n", "C1 NO [UNAVAILABLE] later\r\n")])
        let trouble = await self.problem { try await IMAPClient(busy).signIn(user: "u", password: "p") }
        XCTAssertEqual(trouble, .refused("later"), "not the password's fault")
    }

    func testNoSignInThatTheServerForbids() async throws {
        let server = ScriptedServer(greeting: "* OK [CAPABILITY IMAP4rev1 LOGINDISABLED] hi\r\n", [])
        let problem = await problem { try await IMAPClient(server).signIn(user: "u", password: "p") }
        XCTAssertEqual(problem, .notSupported("LOGIN"))
        XCTAssertEqual(server.sent, "", "the password was not sent")
    }

    func testTextOfTheUserCannotEndACommand() async throws {
        var query = MailSearch()
        query.text = "a\"\\\r\nC9 DELETE INBOX"
        query.after = 5
        let (client, server, folder) = try await opened([("C4 UID SEARCH TEXT {20}\r\n", "+ go\r\n"), ("a\"\\", "* SEARCH 6\r\nC4 OK\r\n")])
        let found = try await client.search(query, in: folder)
        XCTAssertEqual(found, [6])
        XCTAssertTrue(server.sent.contains("{20}\r\na\"\\\r\nC9 DELETE INBOX UID 6:*\r\n"), "as counted bytes")
        guard case .text(let quoted) = IMAPClient.string("a\"b\\") else { return XCTFail() }
        XCTAssertEqual(quoted, "\"a\\\"b\\\\\"")
    }

    func testMovingWithoutMoveDeletesOnlyThese() async throws {
        let (client, _, folder) = try await opened([("C4 UID COPY 4:5 \"Trash\"", "C4 OK\r\n"), ("C5 UID STORE 4:5 +FLAGS.SILENT (\\Deleted)", "C5 OK\r\n"),
                                                    ("C6 UID EXPUNGE 4:5\r\n", "* 1 EXPUNGE\r\nC6 OK\r\n")], offers: "UIDPLUS")
        try await client.move([5, 4], in: folder, to: trash)
        let (mover, moved, open) = try await opened([("C4 UID MOVE 4 \"Trash\"\r\n", "C4 OK\r\n")])
        try await mover.move([4], in: open, to: trash)
        XCTAssertFalse(moved.sent.contains("Deleted"))
        let (plain, server, same) = try await opened([], offers: "IDLE")
        let before = server.sent
        let problem = await problem { try await plain.move([4], in: same, to: self.trash) }
        XCTAssertEqual(problem, .notSupported("MOVE"))
        XCTAssertEqual(server.sent, before, "nothing was asked for")
    }

    func testACopyThatFailsDeletesNothing() async throws {
        let (client, server, folder) = try await opened([("C4 UID COPY", "C4 NO [TRYCREATE] no such folder\r\n")], offers: "UIDPLUS")
        let problem = await problem { try await client.move([4], in: folder, to: self.trash) }
        XCTAssertEqual(problem, .refused("no such folder"))
        XCTAssertFalse(server.sent.contains("Deleted"))
    }

    /// A long conversation goes in parts: once one of them moved, "not moved" would be wrong.
    func testAPartThatIsRefusedAfterAnotherMoved() async throws {
        let (client, _, folder) = try await opened([("C4 UID MOVE ", "C4 OK\r\n"), ("C5 UID MOVE ", "C5 NO not now\r\n"), ("C6 UID MOVE ", "C6 OK\r\n")])
        let problem = await problem { try await client.move((1...400).map { $0 * 2 }, in: folder, to: self.trash) }
        XCTAssertEqual(problem, .perhapsMoved)
        // The server only said no: the next one goes over the same connection.
        try await client.move([900], in: folder, to: trash)
    }

    /// A connection that died without a word, as while the Mac slept: what a person asks for does not wait as long as the wait for changes.
    func testASilentServerEndsTheWaitThatIsInTheWay() async throws {
        let server = ScriptedServer(greeting: ready, signedIn + [("C2 CAPABILITY", "* CAPABILITY IMAP4rev1 AUTH=PLAIN IDLE\r\nC2 OK\r\n"), opening, ("C4 IDLE\r\n", "+ idling\r\n"), ("DONE\r\n", "")])
        let client = IMAPClient(server, timeout: 0.2)
        try await client.signIn(user: "u", password: "p")
        let folder = try await client.open(inbox)
        server.isPatient = true
        let began = Date()
        let change = Task { try await client.waitForChange(in: folder, seconds: 20) }
        try await until(server, sent: "IDLE")
        let asked = await problem { _ = try await client.mail(4, in: folder) }
        let ended = await problem { _ = try await change.value }
        XCTAssertEqual(ended, .lost)
        XCTAssertEqual(asked, .lost)
        XCTAssertLessThan(-began.timeIntervalSinceNow, 10)
    }

    /// The one who ended a wait goes on late, when the next wait has begun: its limit is not for that one.
    func testTheLimitOfAnEndedWaitIsNotForTheNext() async throws {
        let server = ScriptedServer(greeting: ready, signedIn + [("C2 CAPABILITY", "* CAPABILITY IMAP4rev1 AUTH=PLAIN IDLE\r\nC2 OK\r\n"), opening,
                                                                 ("C4 IDLE\r\n", "+ idling\r\n"), ("DONE\r\n", "C4 OK\r\n"), ("C5 IDLE\r\n", "+ idling\r\n"), ("DONE\r\n", "C5 OK\r\n")])
        let client = IMAPClient(server, timeout: 0.2)
        try await client.signIn(user: "u", password: "p")
        let folder = try await client.open(inbox)
        server.isPatient = true
        async let first = client.waitForChange(in: folder, seconds: 20)
        try await until(server, sent: "C4 IDLE")
        // Until the wait stands: before, `makeRoom` has nothing to end.
        try await untilWaiting(client)
        server.holdsDone = true
        async let room: Void = client.makeRoom()
        _ = try await first
        async let second = client.waitForChange(in: folder, seconds: 20)
        try await until(server, sent: "C5 IDLE")
        try await untilWaiting(client)
        server.holdsDone = false
        await room
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertFalse(server.closed, "a healthy connection")
        server.say("* 3 EXISTS\r\n")
        let changed = try await second
        XCTAssertTrue(changed)
    }

    private func untilWaiting(_ client: IMAPClient) async throws {
        let end = Date().addingTimeInterval(20)
        while await !client.isWaitingNow {
            guard end.timeIntervalSinceNow > 0 else { throw MailProblem.timedOut }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
    }

    private func until(_ server: ScriptedServer, sent text: String) async throws {
        let end = Date().addingTimeInterval(20)
        while !server.sent.contains(text) {
            guard end.timeIntervalSinceNow > 0 else { throw MailProblem.timedOut }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
    }

    func testWaiting() async throws {
        let (client, _, folder) = try await opened([
            ("C4 IDLE\r\n", "+ idling\r\n* 5 EXISTS\r\n"), ("DONE\r\n", "C4 OK\r\n"),
            ("C5 IDLE\r\n", "+ idling\r\n* 5 EXISTS\r\n"), ("DONE\r\n", "C5 OK\r\n"),
            ("C6 IDLE\r\n", "+ idling\r\n"), ("DONE\r\n", "* 6 EXISTS\r\nC6 OK\r\n"),
            ("C7 UID FETCH 4", "* 7 EXISTS\r\n* 1 FETCH (UID 4 BODY[] {1}\r\nx)\r\nC7 OK\r\n"),
            ("C8 IDLE\r\n", "+ idling\r\n* 7 EXISTS\r\nC8 OK not for so long\r\n"),
        ])
        var told = [try await client.waitForChange(in: folder)]
        told.append(try await client.waitForChange(in: folder, seconds: 0.01))
        XCTAssertEqual(told, [true, false], "the same number is no change")
        let late = try await client.waitForChange(in: folder, seconds: 0.01)
        XCTAssertTrue(late, "told after the wait had ended")
        let mail = try await client.mail(4, in: folder)
        XCTAssertEqual(mail, Data("x".utf8))
        let between = try await client.waitForChange(in: folder)
        XCTAssertTrue(between, "told while a mail was read; the server says it only once")
        let ended = await problem { _ = try await client.waitForChange(in: folder) }
        XCTAssertEqual(ended, .refused("not for so long"))
    }

    /// A wait does not keep others from the connection.
    func testAWaitMakesRoom() async throws {
        let server = ScriptedServer(greeting: ready, signedIn + [("C2 CAPABILITY\r\n", "C2 OK\r\n"), opening, ("C4 IDLE\r\n", "+ idling\r\n"), ("DONE\r\n", "C4 OK\r\n"), ("C5 UID SEARCH ALL", "* SEARCH 1\r\nC5 OK\r\n")])
        server.isPatient = true
        let client = IMAPClient(server)
        try await client.signIn(user: "u", password: "p")
        let folder = try await client.open(inbox)
        async let wait = client.waitForChange(in: folder, seconds: 20)
        try await until(server, sent: "IDLE")
        let began = Date()
        let found = try await client.search(in: folder)
        XCTAssertEqual(found, [1])
        XCTAssertLessThan(Date().timeIntervalSince(began), 5)
        let changed = try await wait
        XCTAssertFalse(changed)
    }

    func testATaskCancelledBeforeItsTurnLeavesTheConnection() async throws {
        let server = ScriptedServer(greeting: ready, signedIn + [("C2 CAPABILITY\r\n", "C2 OK\r\n"), opening, ("C4 IDLE\r\n", "+ idling\r\n"), ("DONE\r\n", ""), ("C5 UID SEARCH ALL", "* SEARCH 1\r\nC5 OK\r\n")])
        server.isPatient = true
        let client = IMAPClient(server)
        try await client.signIn(user: "u", password: "p")
        let folder = try await client.open(inbox)
        async let wait = client.waitForChange(in: folder, seconds: 20)
        try await until(server, sent: "IDLE")
        let unwanted = Task { try await client.mail(1, in: folder) }
        try await until(server, sent: "DONE")
        unwanted.cancel()
        async let found = client.search(in: folder)
        server.say("C4 OK\r\n")
        let answers = try await (wait, found)
        XCTAssertEqual(answers.1, [1])
        do { _ = try await unwanted.value; XCTFail("was cancelled") } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertFalse(server.closed)
    }

    func testWhatCountsAsAChange() async throws {
        let (client, _, folder) = try await opened([
            ("C4 UID FETCH 4", "* 1 FETCH (UID 4 BODY[HEADER] NIL)\r\nC4 OK\r\n"), ("C5 IDLE\r\n", "+ idling\r\n"), ("DONE\r\n", "C5 OK\r\n"),
            ("C6 UID SEARCH", "* 1 FETCH (FLAGS (\\Seen))\r\n* SEARCH 4\r\nC6 OK\r\n"),
        ])
        _ = try await client.overview([4], in: folder)
        let own = try await client.waitForChange(in: folder, seconds: 0.01)
        XCTAssertFalse(own, "the answer to its own question, even with nothing in it")
        _ = try await client.search(in: folder)
        let flags = try await client.waitForChange(in: folder)
        XCTAssertTrue(flags)
    }

    func testACommandHasATimeLimit() async throws {
        let (client, _, folder) = try await opened([("C4 UID SEARCH", "* OK still at it\r\n")])
        await client.limit(seconds: 0)
        let problem = await problem { _ = try await client.search(in: folder) }
        XCTAssertEqual(problem, .timedOut)
    }

    /// `6:*` has the last message in it even when that is 5.
    func testOnlyNewerOnesAreNew() async throws {
        let (client, server, folder) = try await opened([("C4 UID SEARCH UID 6:*\r\n", "* SEARCH 5\r\nC4 OK\r\n")])
        var query = MailSearch()
        query.after = 5
        let found = try await client.search(query, in: folder)
        XCTAssertEqual(found, [])
        query.after = .max
        let sent = server.sent
        let none = try await client.search(query, in: folder)
        XCTAssertEqual(none, [])
        XCTAssertEqual(server.sent, sent)
    }

    func testAMessageOfAnotherFolderIsNotTouched() async throws {
        let (client, server, folder) = try await opened([("C4 SELECT \"Trash\"", "* 9 EXISTS\r\n* OK [UIDVALIDITY 7]\r\nC4 OK\r\n"), ("C5 SELECT", "C5 NO gone\r\n")])
        _ = try await client.open(trash)
        let sent = server.sent
        let other = await problem { try await client.move([4], in: folder, to: self.trash) }
        XCTAssertEqual(other, .folderNotOpen)
        XCTAssertEqual(server.sent, sent)
        _ = await problem { _ = try await client.open(self.inbox) }
        let none = await problem { try await client.setFlag("\\Seen", true, of: [4], in: folder) }
        XCTAssertEqual(none, .folderNotOpen, "a folder that could not be opened leaves none open")
        XCTAssertFalse(server.closed)
    }

    func testAServerWithoutAnEnd() async throws {
        for answer in ["+ more\r\n", String(repeating: "* 1 EXISTS\r\n", count: 30), "* OK " + String(repeating: "x", count: 5000) + "\r\n"] {
            let (client, server, folder) = try await opened([("C4 UID SEARCH", answer), ("", answer)])
            await client.limit(bytes: 4000, answers: 20)
            let problem = await problem { _ = try await client.search(in: folder) }
            XCTAssertEqual(problem, .protocolError, String(answer.prefix(9)))
            XCTAssertTrue(server.closed)
        }
        let server = ScriptedServer(greeting: ready, [signedIn[0], ("AHUAcA==\r\n", "+ \r\n"), ("\r\n", "+ \r\n")])
        let problem = await problem { try await IMAPClient(server).signIn(user: "u", password: "p") }
        XCTAssertEqual(problem, .protocolError, "one further question, not two")
    }

    func testFlagsAndCopies() async throws {
        let many = Array(stride(from: UInt32(1), to: 600, by: 2))
        let (client, server, folder) = try await opened([("C4 UID STORE 1,3,", "C4 OK\r\n"), ("C5 UID STORE 401,", "C5 OK\r\n"), ("C6 APPEND \"Trash\" (\\Seen) {3}\r\n", "+ go\r\n"), ("a\r\n", "C6 OK\r\n")])
        try await client.setFlag("\\Seen", true, of: many, in: folder)
        XCTAssertTrue(server.sent.contains("399 +FLAGS.SILENT (\\Seen)\r\n"), "in lines a server takes")
        try await client.append(Data("a\r\n".utf8), to: trash)
        let sent = server.sent
        for flag in ["\\Deleted", "x)\r\nC9 DELETE INBOX"] {
            let set = await problem { try await client.setFlag(flag, true, of: [1], in: folder) }
            let append = await problem { try await client.append(Data(), to: self.trash, flags: [flag]) }
            XCTAssertEqual([set, append], [.notSupported(flag), .notSupported(flag)])
        }
        XCTAssertEqual(server.sent, sent)
    }

    func testTheReasonWhyTheServerHangsUp() async throws {
        let (client, _, folder) = try await opened([("C4 UID SEARCH", "* BYE Too many connections\r\n")])
        let problem = await problem { _ = try await client.search(in: folder) }
        XCTAssertEqual(problem, .hungUp("Too many connections"))
        let after = await self.problem { _ = try await client.folders() }
        XCTAssertEqual(after, .lost)
    }

    func testSignsInWithLogin() async throws {
        let server = ScriptedServer(greeting: "* OK [CAPABILITY IMAP4rev1] hi\r\n", [("C1 LOGIN \"u\" \"p\\\"\"\r\n", "C1 OK\r\n"), ("C2 CAPABILITY", "C2 OK\r\n")])
        try await IMAPClient(server).signIn(user: "u", password: "p\"")
        XCTAssertFalse(server.closed)
    }

    func testALostConnectionIsNotUsedAgain() async throws {
        let (client, server, folder) = try await opened([("C4 UID SEARCH", "")])
        let first = await problem { _ = try await client.search(in: folder) }
        XCTAssertEqual(first, .lost)
        XCTAssertTrue(server.closed)
        let sent = server.sent
        let second = await problem { _ = try await client.search(in: folder) }
        XCTAssertEqual(second, .lost)
        XCTAssertEqual(server.sent, sent)
    }

    func testSets() {
        XCTAssertEqual(IMAPClient.set([3, 1, 2, 2, 7, 9, 10]), "1:3,7,9:10")
        XCTAssertEqual(IMAPClient.set([.max, .max - 1]), "4294967294:4294967295")
    }

    // MARK: SMTP

    private var mail: MailMessage {
        var mail = MailMessage(from: .init(address: "me@example.com"), to: [.init(address: "a@example.com")], subject: "Hi", text: ".hidden\nend")
        mail.bcc = [.init(address: "b@example.com")]
        return mail
    }

    private let toRecipients = [("AUTH PLAIN AHUAcA==\r\n", "235 ok\r\n"), ("MAIL FROM:<me@example.com>\r\n", "250 ok\r\n"), ("RCPT TO:<a@example.com>\r\n", "250 ok\r\n")]

    func testSendsAMail() async throws {
        let server = ScriptedServer(greeting: "220 hi\r\n", [("EHLO [127.0.0.1]\r\n", "250-x\r\n250 AUTH LOGIN PLAIN\r\n")]
            + toRecipients + [("RCPT TO:<b@example.com>\r\n", "250 ok\r\n"), ("DATA\r\n", "354 go\r\n"), ("Date: ", ""), (".\r\n", "250 queued\r\n"), ("QUIT\r\n", "")])
        try await SMTPClient(server).send(mail, user: "u", password: "p", greets: true)
        XCTAssertTrue(server.sent.contains("\r\n\r\n..hidden\r\nend\r\n.\r\nQUIT\r\n"))
        XCTAssertTrue(server.closed)
    }

    /// STARTTLS: what is said before the encryption, and what is not taken from there.
    func testTheTalkBeforeTheEncryption() throws {
        for size in [1, 3, 1000] {
            var talk = SMTPStart()
            var said: [SMTPStart.Step] = []
            for answer in ["220-hi\r\n220 there\r\n", "250-x\r\n250-StartTLS\r\n250 SIZE 1\r\n", "220 go\r\n"] {
                var data = Data(answer.utf8)
                while !data.isEmpty { said.append(try talk.add(data.prefix(size))); data = data.dropFirst(size) }
            }
            XCTAssertEqual(said.filter { $0 != .wait }, [.send("EHLO [127.0.0.1]\r\n"), .send("STARTTLS\r\n"), .encrypt])
        }
        func ends(_ answers: [String]) -> SMTPStart.Problem? {
            var talk = SMTPStart()
            do { for answer in answers { _ = try talk.add(Data(answer.utf8)) } } catch { return error as? SMTPStart.Problem }
            return nil
        }
        XCTAssertEqual(ends(["220 hi\r\n", "250-x\r\n250 AUTH PLAIN\r\n"]), .notOffered)
        XCTAssertEqual(ends(["220 hi\r\n", "250 STARTTLS\r\n", "220 go\r\n250 AUTH PLAIN\r\n"]), .protocolError, "an answer put in before the encryption")
        XCTAssertEqual(ends(["220 hi\r\n", "250 STARTTLS\r\n", "220 go\r\n250"]), .protocolError, "or the beginning of one")
        XCTAssertEqual(ends(["554 no\r\n"]), .protocolError)
        XCTAssertEqual(ends([String(repeating: "x", count: 5000)]), .protocolError)
    }

    func testARefusedRecipientSendsNothing() async throws {
        let server = ScriptedServer(greeting: "220 hi\r\n", [("EHLO", "250-x\r\n250 AUTH PLAIN\r\n")] + toRecipients + [("RCPT TO:<b@example.com>\r\n", "550 no\r\n")])
        let problem = await problem { try await SMTPClient(server).send(self.mail, user: "u", password: "p", greets: true) }
        XCTAssertEqual(problem, .recipients(["b@example.com"]))
        XCTAssertFalse(server.sent.contains("DATA"))
    }

    func testAConnectionLostAfterTheMailIsSaid() async throws {
        let server = ScriptedServer(greeting: "220 hi\r\n", [("EHLO", "250-x\r\n250 AUTH PLAIN\r\n")] + toRecipients + [("RCPT", "250 ok\r\n"), ("DATA\r\n", "354 go\r\n"), ("Date: ", ""), (".\r\n", "")])
        let problem = await problem { try await SMTPClient(server).send(self.mail, user: "u", password: "p", greets: true) }
        XCTAssertEqual(problem, .perhapsSent)
        // Lost while the text was on its way: without the end mark it was not taken.
        let early = ScriptedServer(greeting: "220 hi\r\n", [("EHLO", "250-x\r\n250 AUTH PLAIN\r\n")] + toRecipients + [("RCPT", "250 ok\r\n"), ("DATA\r\n", "354 go\r\n")])
        early.isLostAtTheEnd = true
        let before = await self.problem { try await SMTPClient(early).send(self.mail, user: "u", password: "p", greets: true) }
        XCTAssertEqual(before, .lost)
        for (answer, code) in [("451 later", "451 later"), ("554 no", "554 no")] {
            let no = ScriptedServer(greeting: "220 hi\r\n", [("EHLO", "250-x\r\n250 AUTH PLAIN\r\n")] + toRecipients + [("RCPT", "250 ok\r\n"), ("DATA\r\n", "354 go\r\n"), ("Date: ", ""), (".\r\n", answer + "\r\n")])
            let refused = await self.problem { try await SMTPClient(no).send(self.mail, user: "u", password: "p", greets: true) }
            XCTAssertEqual(refused, .refused(code), "said no: not sent")
        }
    }

    func testSignsInWithAuthLogin() async throws {
        let server = ScriptedServer(greeting: "220 hi\r\n", [("EHLO", "250-x\r\n250 AUTH LOGIN\r\n"), ("AUTH LOGIN\r\n", "334 VXNlcm5hbWU6\r\n"), ("dQ==\r\n", "334 UGFzc3dvcmQ6\r\n"), ("cA==\r\n", "235 ok\r\n"), ("QUIT", "")])
        try await SMTPClient(server).checkSignIn(user: "u", password: "p", greets: true)
    }

    // MARK: Accounts

    private let account = MailAccount(name: "Me", address: "me@example.com", user: "u", incoming: .init(host: "in.example.com", port: 993),
                                      outgoing: .init(host: "out.example.com", port: 587, startsTLS: true))

    private func check(incoming: [(String, String)], outgoing: [(String, String)] = [], gone: String = "") async -> MailAccountCheck.Failure? {
        let ready = ready
        do {
            _ = try await MailAccountCheck.run(account, password: "p") { server in
                guard server.host != gone else { throw MailProblem.cannotConnect(server.host) }
                return server.port == 993 ? ScriptedServer(greeting: ready, incoming) : ScriptedServer(greeting: "", outgoing)
            }
        } catch { return error as? MailAccountCheck.Failure ?? .init(step: .folders, problem: .cannotConnect("\(error)")) }
        return nil
    }

    func testAnAccountIsTried() async {
        let good = signedIn + [("C2 CAPABILITY\r\n", "C2 OK\r\n"), ("C3 LIST", "* LIST () NIL INBOX\r\nC3 OK\r\n"), ("C4 LOGOUT", "* BYE\r\nC4 OK\r\n")]
        let hello = ("EHLO", "250-x\r\n250 AUTH PLAIN\r\n")
        let works = await check(incoming: good, outgoing: [hello, ("AUTH PLAIN", "235 ok\r\n"), ("QUIT", "")])
        XCTAssertNil(works)
        let refused = await check(incoming: [signedIn[0], ("AHUAcA==\r\n", "C1 NO wrong\r\n"), ("C2 LOGOUT", "C2 OK\r\n")])
        XCTAssertEqual(refused, .init(step: .incomingSignIn, problem: .signInRefused("wrong")))
        let sending = await check(incoming: good, outgoing: [hello, ("AUTH PLAIN", "535 no\r\n")])
        XCTAssertEqual(sending, .init(step: .outgoingSignIn, problem: .signInRefused("no")))
        for (host, step) in [("in.example.com", MailAccountCheck.Step.incomingConnection), ("out.example.com", .outgoingConnection)] {
            let gone = await check(incoming: good, gone: host)
            XCTAssertEqual(gone, .init(step: step, problem: .cannotConnect(host)))
        }
    }

    func testAPasswordDoesNotFollowTheFileToAnotherServer() throws {
        let secret = try JSONDecoder().decode(MailSecret.self, from: JSONEncoder().encode(MailSecret(password: "p", for: account)))
        var renamed = account
        renamed.name = "Other"
        XCTAssertEqual([account, renamed].map(secret.password(for:)), ["p", "p"])
        var changed = [account, account, account, account]
        changed[0].incoming.host = "evil.example.net"
        changed[1].outgoing.host = "evil.example.net"
        changed[2].user = "x"
        changed[3].outgoing.startsTLS = false
        XCTAssertEqual(changed.map(secret.password(for:)), [nil, nil, nil, nil])
    }

    func testMistakesInAnAccount() {
        XCTAssertEqual(account.mistakes, [])
        var wrong = account
        wrong.address = "me"
        wrong.user = "a\0b"
        wrong.incoming.host = "imap.example.com/x"
        wrong.outgoing.port = 0
        XCTAssertEqual(wrong.mistakes, [.address, .user, .incomingServer, .outgoingServer])
    }

    func testAMailCannotEndItself() {
        for text in ["a\n.\nMAIL FROM:<x>", "a\r.\rMAIL", "a\r\n.\r\nMAIL", ".", "a\r"] {
            let sent = String(decoding: SMTPClient.stuffed(Data(text.utf8)) + Data(".\r\n".utf8), as: UTF8.self)
            XCTAssertEqual(sent.components(separatedBy: "\r\n.\r\n").count, 2, text.debugDescription)
            XCTAssertTrue(sent.hasSuffix("\r\n.\r\n"), text.debugDescription)
            XCTAssertFalse(sent.replacingOccurrences(of: "\r\n", with: "").contains { $0 == "\r" || $0 == "\n" }, text.debugDescription)
        }
    }
}
