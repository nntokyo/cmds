import XCTest
@testable import CmdsCore

final class MailMessageTests: XCTestCase {
    private func message(_ subject: String = "Hi", _ text: String = "Hello") -> MailMessage {
        MailMessage(from: .init(name: "山田 太郎", address: "yamada@example.com"), to: [.init(name: "Doe, \"J\"", address: "j@example.com")], subject: subject, text: text)
    }

    func testWhatIsWrittenIsRead() throws {
        let subject = "お問い合わせの件について、長い件名でも一文字も失われないことを確かめるための試験です 😀👨‍👩‍👧"
        var mail = message(subject, "一行目\n二行目")
        mail.cc = [.init(address: "c@example.com")]
        mail.bcc = [.init(address: "secret@example.com")]
        mail.inReplyTo = "<1@example.com>"
        mail.references = ["<0@example.com>", "<1@example.com>"]
        mail.attachments = [.init(name: "とても長い名前の請求書のファイル（控え）2026年12月.pdf", type: "application/pdf", data: Data(repeating: 7, count: 1000))]
        let data = try mail.data(id: "id")
        let read = MailPart(data)
        XCTAssertEqual(read.headers.text("Subject"), subject)
        XCTAssertEqual(MailAddress.list(read.headers["From"] ?? ""), [mail.from])
        XCTAssertEqual(MailAddress.list(read.headers["To"] ?? ""), mail.to)
        XCTAssertEqual(read.headers["Message-ID"], "<id@example.com>")
        XCTAssertEqual(read.headers["References"], "<0@example.com> <1@example.com>")
        XCTAssertEqual(read.content.text, "一行目\n二行目")
        XCTAssertEqual(read.content.attachments.map(\.fileName), [mail.attachments[0].name])
        XCTAssertEqual(read.content.attachments.first?.data, mail.attachments[0].data)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("secret"), "Bcc is for the server only")
        XCTAssertEqual(mail.recipients, ["j@example.com", "c@example.com", "secret@example.com"])
        XCTAssertTrue(data.allSatisfy { $0 < 0x80 })
        for line in String(decoding: data, as: UTF8.self).components(separatedBy: "\r\n") { XCTAssertLessThanOrEqual(line.utf8.count, 100, line) }
    }

    func testNoHeaderCanBeAdded() {
        XCTAssertThrowsError(try message("Hi\r\nBcc: x@example.com").data()) { XCTAssertEqual($0 as? MailMessage.Problem, .header("Subject")) }
        var mail = message()
        mail.to = [.init(name: "a\nBcc: x@example.com", address: "a@example.com")]
        XCTAssertThrowsError(try mail.data())
        for address in ["a@b\r\nRCPT TO:<x@y>", "a@b>", "a", "a@@b", "", "あ@example.com"] {
            mail.to = [.init(address: address)]
            XCTAssertThrowsError(try mail.data(), address)
        }
        mail = message()
        mail.inReplyTo = "<a>\r\nX: y"
        XCTAssertThrowsError(try mail.data())
        mail = message()
        mail.attachments = [.init(name: "a.txt", type: "text/plain\r\nX: y", data: Data())]
        XCTAssertNoThrow(try XCTAssertEqual(MailPart(mail.data()).content.attachments.first?.type, "application/octet-stream"))
        mail.to = []
        XCTAssertThrowsError(try mail.data()) { XCTAssertEqual($0 as? MailMessage.Problem, .noRecipient) }
    }

    func testDates() {
        let date = Date(timeIntervalSince1970: 1_798_712_345)
        XCTAssertEqual(MailMessage.date(from: MailMessage.date(date, timeZone: TimeZone(secondsFromGMT: 32400) ?? .current)), date)
        XCTAssertEqual(MailMessage.date(from: "Thu, 1 Jan 1970 00:00:10 GMT (UTC)"), Date(timeIntervalSince1970: 10))
        XCTAssertEqual(MailMessage.date(from: "1 Jan 70 00:00:10 +0000"), Date(timeIntervalSince1970: 10))
        XCTAssertNil(MailMessage.date(from: "yesterday"))
    }
}
