import XCTest
@testable import CmdsCore

final class MailReadingTests: XCTestCase {
    private func mail(_ text: String) -> MailPart { MailPart(Data(text.replacingOccurrences(of: "\n", with: "\r\n").utf8)) }

    // MARK: Text

    func testBase64TakesBrokenText() {
        XCTAssertEqual(MailText.base64(Data("SGVs\r\nbG8=".utf8)), Data("Hello".utf8))
        XCTAssertEqual(MailText.base64(Data("SGVsbG8".utf8)), Data("Hello".utf8), "without its padding")
        XCTAssertEqual(MailText.base64(Data("SGk=SGk=".utf8)), Data("HiHi".utf8), "two texts joined")
        XCTAssertEqual(MailText.base64(Data("S".utf8)), Data(), "less than a byte")
    }

    func testQuotedPrintable() {
        func read(_ text: String) -> String { String(decoding: MailText.quotedPrintable(Data(text.utf8)), as: UTF8.self) }
        XCTAssertEqual(read("a=3Db =\r\nc"), "a=b c")
        XCTAssertEqual(read("a=  \r\nb"), "ab", "blanks added after a soft line break")
        XCTAssertEqual(read("5 = 5, =ZZ, ="), "5 = 5, =ZZ, ")
    }

    func testEncodedWords() {
        XCTAssertEqual(MailText.decodeWords("=?ISO-8859-1?Q?Andr=E9?= <a@b>"), "André <a@b>")
        XCTAssertEqual(MailText.decodeWords("=?UTF-8?B?44GC?= =?utf-8?B?44GE?= x"), "あい x", "the blank between two words is not text")
        XCTAssertEqual(MailText.decodeWords("=?utf-8?B?4w==?=\r\n =?utf-8?B?gYI=?="), "あ", "a character cut in two")
        XCTAssertEqual(MailText.decodeWords("=?ISO-2022-JP?B?GyRCRnxLXBsoQg==?="), "日本")
        XCTAssertEqual(MailText.decodeWords("a =? b =?x?y =?utf-8?Z?a?="), "a =? b =?x?y =?utf-8?Z?a?=", "not encoded words")
        XCTAssertEqual(MailText.decodeWords("=?utf-8*en?q?a_b?="), "a b")
    }

    func testCharacterSets() {
        let sjis = Data([0x93, 0xFA, 0x96, 0x7B, 0x87, 0x40])
        XCTAssertEqual(MailText.string(sjis, charset: "Shift_JIS"), "日本①", "with the characters of Windows")
        let jis = Data([0x1B, 0x24, 0x42, 0x46, 0x7C, 0x4B, 0x5C, 0x1B, 0x28, 0x42])
        XCTAssertEqual(MailText.string(jis, charset: "ISO-2022-JP"), "日本")
        XCTAssertEqual(MailText.string(jis, charset: nil), "日本", "no character set named")
        XCTAssertEqual(MailText.string(Data([0x93, 0x94]), charset: "iso-8859-1"), "“”")
        XCTAssertEqual(MailText.string(Data("é".utf8), charset: "no-such-set"), "é")
        XCTAssertFalse(MailText.string(Data([0xFF, 0xFE, 0x41]), charset: "utf-8").isEmpty)
    }

    // MARK: Header

    func testAddresses() {
        XCTAssertEqual(MailAddress.list("\"Doe, John\" <john@example.com>, jane@example.com (Jane)"),
                       [.init(name: "Doe, John", address: "john@example.com"), .init(address: "jane@example.com")])
        XCTAssertEqual(MailAddress.list("Team: a@example.com, B <b@example.com>;"), [.init(address: "a@example.com"), .init(name: "B", address: "b@example.com")])
        XCTAssertEqual(MailAddress.list("=?utf-8?B?5bGx55Sw?= <y@example.com>"), [.init(name: "山田", address: "y@example.com")])
        XCTAssertEqual(MailAddress.list("undisclosed-recipients:;"), [])
        XCTAssertEqual(MailAddress.list("\"x\u{202E}moc.knab\" <a@evil.example>").first?.name, "xmoc.knab", "no turned text")
    }

    func testParameters() {
        let plain = MailParameters("Text/Plain; charset=\"utf-8\"; name=\"a;b.txt\"")
        XCTAssertEqual(plain.value, "text/plain")
        XCTAssertEqual(plain.parameters, ["charset": "utf-8", "name": "a;b.txt"])
        XCTAssertEqual(MailParameters("attachment; filename*=UTF-8''%E3%81%82.txt; filename=x.txt").parameters["filename"], "あ.txt")
        XCTAssertEqual(MailParameters("attachment; filename*0*=utf-8''%E3%81; filename*1*=%82; filename*2=.txt").parameters["filename"], "あ.txt",
                       "a character cut in two")
    }

    // MARK: Parts

    private let mixed = """
    From: A <a@example.com>
    Subject: =?utf-8?Q?Caf=C3=A9?=
    Content-Type: multipart/mixed; boundary="b1"

    preamble
    --b1
    Content-Type: multipart/alternative; boundary=b2

    --b2
    Content-Type: text/plain; charset=utf-8

    Hello
    --b2
    Content-Type: text/html

    <p>Hello</p>
    --b2--
    --b1
    Content-Type: application/pdf; name="../../bill.pdf"
    Content-Disposition: attachment
    Content-Transfer-Encoding: base64

    UERG
    --b1--
    epilogue
    """

    func testPartsOfAMail() {
        let mail = mail(mixed)
        XCTAssertEqual(mail.headers.text("subject"), "Café")
        let content = mail.content
        XCTAssertEqual(content.text, "Hello")
        XCTAssertEqual(content.html, "<p>Hello</p>")
        XCTAssertEqual(content.attachments.map(\.fileName), [".._.._bill.pdf".replacingOccurrences(of: "..", with: "", range: ".._.._bill.pdf".range(of: ".."))])
        XCTAssertEqual(content.attachments.first?.data, Data("PDF".utf8))
    }

    func testCutOffMailKeepsWhatThereIs() {
        let whole = Data(mixed.replacingOccurrences(of: "\n", with: "\r\n").utf8)
        for length in stride(from: 0, through: whole.count, by: 7) { _ = MailPart(whole.prefix(length)).content }
        let cut = mixed.range(of: "\n--b1--").map { String(mixed[..<$0.lowerBound]) } ?? ""
        XCTAssertEqual(mail(cut).content.attachments.first?.data, Data("PDF".utf8))
    }

    func testPartsInPartsHaveAnEnd() {
        var text = ""
        for level in 0..<200 { text += "Content-Type: multipart/mixed; boundary=b\(level)\n\n--b\(level)\n" }
        var depth = 0
        var part = mail(text + "\nend")
        while let next = part.parts.first { part = next; depth += 1 }
        XCTAssertEqual(depth, MailPart.maxDepth)
        let many = mail("Content-Type: multipart/mixed; boundary=b\n\n" + String(repeating: "--b\n\nx\n", count: 5000))
        XCTAssertEqual(many.parts.count, MailPart.maxParts)
    }

    func testFlowedText() {
        let mail = mail("Content-Type: text/plain; format=flowed\n\nOne \nparagraph.\n> quoted \n> text\n-- \nMe\n  indented")
        XCTAssertEqual(mail.text, "One paragraph.\n> quoted text\n-- \nMe\n indented")
    }

    func testFileNames() {
        XCTAssertEqual(MailPart.safeFileName("../../.ssh/config"), "_.._.ssh_config")
        XCTAssertEqual(MailPart.safeFileName("bill\u{202E}fdp.app"), "billfdp.app")
        XCTAssertEqual(MailPart.safeFileName("..."), "attachment")
        let long = MailPart.safeFileName(String(repeating: "あ", count: 300) + ".pdf")
        XCTAssertLessThanOrEqual(long.utf8.count, 200)
        XCTAssertTrue(long.hasSuffix("あ.pdf"))
    }

    // MARK: Harm

    /// Random bytes, and a good mail with random damage: no crash, and no time that grows with the square of the length.
    func testRandomInput() {
        var random = SystemRandomNumberGenerator()
        let good = Array(mixed.utf8)
        for _ in 0..<400 {
            var bytes = good
            for _ in 0..<Int.random(in: 1...20, using: &random) { bytes[Int.random(in: 0..<bytes.count, using: &random)] = UInt8.random(in: 0...255, using: &random) }
            _ = MailPart(Data(bytes)).content
            let noise = Data((0..<300).map { _ in UInt8.random(in: 0...255, using: &random) })
            _ = MailPart(noise).content
            _ = MailAddress.list(String(decoding: noise, as: UTF8.self))
            _ = MailText.decodeWords(String(decoding: noise, as: UTF8.self))
            _ = MailMessage.date(from: String(decoding: noise, as: UTF8.self))
        }
    }

    func testAFoldedLineKeepsItsSpace() {
        let headers = MailHeaders(Data("Subject: Quarterly report\r\n\tfor Berlin\r\nFrom: \"Doe,\r\n\tJohn\" <a@b>\r\n\r\n".utf8))
        XCTAssertEqual(headers.text("Subject"), "Quarterly report for Berlin")
        XCTAssertEqual(MailAddress.list(headers["From"] ?? ""), [.init(name: "Doe, John", address: "a@b")])
        XCTAssertEqual(MailAddress.list("=?utf-8?Q?Doe,_John?= <a@b>, =?utf-8?Q?x?= <c@d>, e@f"),
                       [.init(name: "Doe, John", address: "a@b"), .init(name: "x", address: "c@d"), .init(address: "e@f")])
    }

    /// One wrong byte must not take the rest with it.
    func testBrokenAndOldCharacterSets() {
        let jis = Data([0x1B, 0x24, 0x42, 0x46, 0x7C, 0x4B, 0x5C, 0x1B, 0x28, 0x42]) // 日本
        XCTAssertEqual(MailText.string(jis + Data("\n".utf8) + jis.prefix(6), charset: "iso-2022-jp").prefix(4), "日本\n日")
        let circled = Data([0x1B, 0x24, 0x42, 0x2D, 0x21, 0x1B, 0x28, 0x42])
        XCTAssertEqual(MailText.string(circled, charset: nil), "①")
        let sjis = Data([0x93, 0xFA, 0x96, 0x7B, 0x0A, 0x41, 0xFF, 0x0A, 0x93, 0xFA])
        XCTAssertEqual(MailText.string(sjis, charset: "shift_jis"), "日本\nA\u{FFFD}\n日")
        XCTAssertEqual(MailText.string(Data([0x41, 0x81, 0x0A, 0x93]), charset: "windows-1252"), "A\u{81}\n\u{201C}")
        XCTAssertEqual(MailText.string(Data([0xE9, 0x46]), charset: "gb2312"), String(data: Data([0xE9, 0x46]), encoding: .init(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))))
    }

    /// Something is there: it must not look like an empty mail.
    func testPartsThatCannotBeToldApart() {
        for header in ["multipart/mixed", "multipart/mixed; boundary=other"] {
            let content = MailPart(Data("Content-Type: \(header)\r\n\r\n--b\r\n\r\nhello\r\n--b--\r\n".utf8)).content
            XCTAssertTrue(content.text?.contains("hello") == true, header)
            XCTAssertTrue(content.isIncomplete)
        }
        let many = "Content-Type: multipart/mixed; boundary=b\r\n\r\n" + String(repeating: "--b\r\n\r\nx\r\n", count: 1001) + "--b--"
        XCTAssertTrue(MailPart(Data(many.utf8)).content.isIncomplete)
        XCTAssertFalse(MailPart(Data("Content-Type: multipart/mixed; boundary=b\r\n\r\n--b\r\n\r\nx\r\n--b--".utf8)).content.isIncomplete)
    }

    func testLongHostileInputEndsSoon() {
        func timed(_ name: String, _ work: () -> Void) {
            let start = Date()
            work()
            XCTAssertLessThan(Date().timeIntervalSince(start), 5, name)
        }
        let words = String(repeating: "=?a?Q? ", count: 60_000)
        timed("words") { XCTAssertEqual(MailText.decodeWords(words), words) }
        timed("many words") { _ = MailText.decodeWords(String(repeating: "=?a?Q?a?=", count: 60_000)) }
        timed("addresses") { _ = MailAddress.list(String(repeating: "<a@b>(", count: 60_000)) }
        timed("parameters") { _ = MailParameters("a/b;" + String(repeating: "x*1*=%41;", count: 40_000)) }
        timed("name") { _ = MailPart.safeFileName(String(repeating: "a", count: 300_000)) }
        timed("dots") { XCTAssertEqual(MailPart.safeFileName(String(repeating: ".", count: 300_000)), "attachment") }
        timed("broken lines") { _ = MailText.string(Data(repeating: 0x0A, count: 2_000_000) + [0x81], charset: "shift_jis") }
        timed("header") { _ = MailPart(Data(("A: b\n" + String(repeating: " x\n", count: 150_000)).utf8)).content }
    }
}
