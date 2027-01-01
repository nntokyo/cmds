import XCTest
@testable import CmdsCore

final class IMAPReadingTests: XCTestCase {
    private func answers(_ text: String, inPiecesOf size: Int = .max) throws -> [IMAPAnswer] {
        var stream = MailStream(hasLiterals: true)
        var data = Data(text.utf8)
        var out: [IMAPAnswer] = []
        while !data.isEmpty {
            out += try stream.add(data.prefix(size)).map(IMAPAnswer.init)
            data = data.dropFirst(size)
        }
        return out
    }

    private let session = "* OK [CAPABILITY IMAP4rev1 IDLE] ready\r\n* CAPABILITY IMAP4rev1 MOVE\r\n"
        + "* LIST (\\HasNoChildren \\Sent) \"/\" \"&kAFP4W4IMH8wojCkMMYw4A-\"\r\n* 23 EXISTS\r\n* SEARCH 4 8 15\r\n"
        + "* 12 FETCH (UID 99 FLAGS (\\Seen $Label) INTERNALDATE \"17-Jul-1996 02:44:25 -0700\" BODY[HEADER.FIELDS (SUBJECT)] {13}\r\nSubject: a)\r\n RFC822.SIZE 44827)\r\n"
        + "+ go on\r\nA1 OK [READ-WRITE] done\r\nA2 NO [AUTHENTICATIONFAILED] wrong\r\n* 3 EXPUNGE\r\n* X-NEW 1\r\n"

    func testAnswersHoweverTheyArrive() throws {
        let whole = try answers(session)
        XCTAssertEqual(whole.count, 11)
        XCTAssertEqual(whole[0], .status(tag: nil, .ok, code: ["CAPABILITY", "IMAP4rev1", "IDLE"], text: "ready"))
        XCTAssertEqual(whole[1], .capability(["IMAP4REV1", "MOVE"]))
        guard case .folder(let sent) = whole[2], case .message(let place, let mail) = whole[5] else { return XCTFail("\(whole)") }
        XCTAssertEqual(sent.name, "送信済みアイテム")
        XCTAssertEqual(sent.use, .sent)
        XCTAssertEqual(whole[3], .exists(23))
        XCTAssertEqual(whole[4], .search([4, 8, 15]))
        XCTAssertEqual(place, 12)
        XCTAssertEqual(mail.uid, 99)
        XCTAssertEqual(mail.flags, ["\\Seen", "$Label"])
        XCTAssertEqual(mail.size, 44827)
        XCTAssertEqual(mail.received, Date(timeIntervalSince1970: 837_596_665))
        XCTAssertEqual(mail.sections, ["HEADER.FIELDS (SUBJECT)": Data("Subject: a)\r\n".utf8)])
        XCTAssertEqual(whole[6], .goOn("go on"))
        XCTAssertEqual(whole[7], .status(tag: "A1", .ok, code: ["READ-WRITE"], text: "done"))
        XCTAssertEqual(whole[8], .status(tag: "A2", .no, code: ["AUTHENTICATIONFAILED"], text: "wrong"))
        XCTAssertEqual(whole[9], .expunge(3))
        XCTAssertEqual(whole[10], .other)
        for size in [1, 2, 7, 64] { XCTAssertEqual(try answers(session, inPiecesOf: size), whole, "in pieces of \(size)") }
    }

    func testAServerCannotFillTheMemory() {
        XCTAssertThrowsError(try answers("* 1 FETCH (BODY[] {99999999999}\r\n")) { XCTAssertEqual($0 as? MailStream.Problem, .tooLarge) }
        XCTAssertThrowsError(try answers("* 1 FETCH (BODY[] {99999999999999999999999}\r\n")) { XCTAssertEqual($0 as? MailStream.Problem, .tooLarge) }
        XCTAssertThrowsError(try answers(String(repeating: "x", count: 8 * 1024 * 1024 + 1))) { XCTAssertEqual($0 as? MailStream.Problem, .lineTooLong) }
        var stream = MailStream(hasLiterals: true)
        stream.maxAnswer = 1000
        XCTAssertThrowsError(try stream.add(Data(String(repeating: "* {90}\r\n" + String(repeating: "y", count: 90), count: 20).utf8)))
    }

    func testListsInListsHaveAnEnd() throws {
        _ = try answers("* LIST " + String(repeating: "(", count: 200_000) + "\r\n")
        _ = try answers("* 1 FETCH " + String(repeating: ")", count: 1000) + "\r\n* \"open\r\n")
    }

    func testFolderNames() {
        for name in ["INBOX", "A & B", "受信トレイ/仕事", "😀", "a-b"] { XCTAssertEqual(MailFolder.decode(MailFolder.encode(name)), name) }
        XCTAssertEqual(MailFolder.encode("A & B"), "A &- B")
        XCTAssertEqual(MailFolder.decode("a&b"), "a&b", "not encoded")
        XCTAssertEqual(MailFolder(raw: "inbox", delimiter: "/", flags: []).use, .inbox)
        XCTAssertFalse(MailFolder(raw: "[Gmail]", delimiter: "/", flags: ["\\noselect"]).holdsMessages)
    }

    func testRandomInput() {
        var random = SystemRandomNumberGenerator()
        let good = Array(session.utf8)
        for _ in 0..<500 {
            var bytes = good
            for _ in 0..<Int.random(in: 1...12, using: &random) { bytes[Int.random(in: 0..<bytes.count, using: &random)] = UInt8.random(in: 0...255, using: &random) }
            var stream = MailStream(hasLiterals: true)
            _ = try? stream.add(Data(bytes)).map(IMAPAnswer.init)
        }
    }
}
