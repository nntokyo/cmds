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
            _sent.append(data)
            guard let step = steps.first else { return }
            let text = String(decoding: data, as: UTF8.self)
            guard text.hasPrefix(step.expects) else { throw Unexpected(got: text, wanted: step.expects) }
            steps.removeFirst()
            out.append(Data(step.answers.utf8))
        }
    }

    func receive(within seconds: Double) async throws -> Data {
        try lock.withLock {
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
        XCTAssertEqual(folder, .init(uidValidity: 7, count: 2, isReadOnly: true))
        let uids = try await client.search()
        XCTAssertEqual(uids, [4, 9])
        let mails = try await client.overview(uids)
        XCTAssertEqual(mails.map(\.uid), [4], "one message, the change of its flags is not another")
        XCTAssertFalse(server.closed)
    }

    func testAWrongPasswordIsToldAndTheConnectionStays() async throws {
        let server = ScriptedServer(greeting: ready, [signedIn[0], ("AHUAcA==\r\n", "C1 NO [AUTHENTICATIONFAILED] Invalid\u{1B}[2J credentials\r\n")])
        let problem = await problem { try await IMAPClient(server).signIn(user: "u", password: "p") }
        XCTAssertEqual(problem, .signInRefused("Invalid[2J credentials"), "without the control characters")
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
        let (client, server) = try await client([("C3 UID SEARCH TEXT {20}\r\n", "+ go\r\n"), ("a\"\\", "* SEARCH 6\r\nC3 OK\r\n")])
        let found = try await client.search(query)
        XCTAssertEqual(found, [6])
        XCTAssertTrue(server.sent.contains("{20}\r\na\"\\\r\nC9 DELETE INBOX UID 6:*\r\n"), "as counted bytes")
        guard case .text(let quoted) = IMAPClient.string("a\"b\\") else { return XCTFail() }
        XCTAssertEqual(quoted, "\"a\\\"b\\\\\"")
    }

    func testMovingWithoutMoveDeletesOnlyThese() async throws {
        let (client, _) = try await client([("C3 UID COPY 4:5 \"INBOX\"", "C3 OK\r\n"), ("C4 UID STORE 4:5 +FLAGS.SILENT (\\Deleted)", "C4 OK\r\n"),
                                            ("C5 UID EXPUNGE 4:5\r\n", "* 1 EXPUNGE\r\nC5 OK\r\n")], offers: "UIDPLUS")
        try await client.move([5, 4], to: inbox)
        let (plain, server) = try await self.client([], offers: "IDLE")
        let before = server.sent
        let problem = await problem { try await plain.move([4], to: self.inbox) }
        XCTAssertEqual(problem, .notSupported("MOVE"))
        XCTAssertEqual(server.sent, before, "nothing was asked for")
    }

    func testACopyThatFailsDeletesNothing() async throws {
        let (client, server) = try await client([("C3 UID COPY", "C3 NO [TRYCREATE] no such folder\r\n")], offers: "UIDPLUS")
        let problem = await problem { try await client.move([4], to: self.inbox) }
        XCTAssertEqual(problem, .refused("no such folder"))
        XCTAssertFalse(server.sent.contains("Deleted"))
    }

    func testWaiting() async throws {
        let (client, _) = try await client([("C3 IDLE\r\n", "+ idling\r\n* 5 EXISTS\r\n"), ("DONE\r\n", "C3 OK\r\n"), ("C4 IDLE\r\n", "+ idling\r\n"), ("DONE\r\n", "C4 OK\r\n")])
        let changed = try await client.waitForChange()
        XCTAssertTrue(changed)
        let nothing = try await client.waitForChange(seconds: 0.01)
        XCTAssertFalse(nothing)
    }

    func testALostConnectionIsNotUsedAgain() async throws {
        let (client, server) = try await client([])
        let first = await problem { _ = try await client.search() }
        XCTAssertEqual(first, .lost)
        XCTAssertTrue(server.closed)
        let sent = server.sent
        let second = await problem { _ = try await client.search() }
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
            + toRecipients + [("RCPT TO:<b@example.com>\r\n", "250 ok\r\n"), ("DATA\r\n", "354 go\r\n"), ("Date: ", "250 queued\r\n"), ("QUIT\r\n", "")])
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
        let server = ScriptedServer(greeting: "220 hi\r\n", [("EHLO", "250-x\r\n250 AUTH PLAIN\r\n")] + toRecipients + [("RCPT", "250 ok\r\n"), ("DATA\r\n", "354 go\r\n"), ("Date: ", "")])
        let problem = await problem { try await SMTPClient(server).send(self.mail, user: "u", password: "p", greets: true) }
        XCTAssertEqual(problem, .perhapsSent)
    }

    // MARK: Accounts

    private let account = MailAccount(name: "Me", address: "me@example.com", user: "u", incoming: .init(host: "in.example.com", port: 993),
                                      outgoing: .init(host: "out.example.com", port: 587, startsTLS: true))

    private func check(incoming: [(String, String)], outgoing: [(String, String)] = []) async -> MailAccountCheck.Failure? {
        let ready = ready
        do {
            _ = try await MailAccountCheck.run(account, password: "p") { server in
                guard server.host != "gone" else { throw MailProblem.cannotConnect(server.host) }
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
            let sent = String(decoding: SMTPClient.stuffed(Data(text.utf8)), as: UTF8.self)
            XCTAssertEqual(sent.components(separatedBy: "\r\n.\r\n").count, 2, text.debugDescription)
            XCTAssertTrue(sent.hasSuffix("\r\n.\r\n"), text.debugDescription)
            XCTAssertFalse(sent.replacingOccurrences(of: "\r\n", with: "").contains { $0 == "\r" || $0 == "\n" }, text.debugDescription)
        }
    }
}
