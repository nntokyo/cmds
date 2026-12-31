#if os(macOS)
import WebKit
#endif
import XCTest
@testable import CmdsCore

/// What the mail pane shows and keeps (#1444).
final class MailPaneTests: XCTestCase {
    private func content(html: String, _ parts: String = "") -> MailPart.Content {
        MailPart(Data("""
        Content-Type: multipart/related; boundary=b\r\n\r\n--b\r\nContent-Type: text/html; charset=utf-8\r\n\r\n\(html)\r\n\(parts)--b--\r\n
        """.utf8)).content
    }

    // MARK: The page

    func testNothingActiveIsLeft() {
        let hostile = """
        <script>x</script><SCRIPT/src=//e><link rel=preconnect href=https://e><meta http-equiv=refresh content="0;url=https://e"><base href=//e>\
        <iframe src=file:///etc/passwd></iframe><form action=https://e><input name=a></form><object data=x></object><svg><script
        >1</script></svg><img src=x onerror=1><video src=https://e/v>
        """
        let page = MailPage(content(html: hostile))
        let body = page.html.components(separatedBy: "</head><body>")[1].lowercased()
        for tag in ["script", "link", "meta", "base", "iframe", "form", "input", "object", "video"] {
            XCTAssertNil(body.range(of: "<\(tag)[\\s/>]", options: .regularExpression), tag)
        }
        XCTAssertTrue(body.contains("<img src=x"), "the rest stays")
        XCTAssertTrue(page.html.contains("default-src 'none'; img-src data:; "))
        // The policy comes before the mail's first byte.
        XCTAssertLessThan(page.html.range(of: "Content-Security-Policy")!.lowerBound, page.html.range(of: "<x-script")!.lowerBound)
    }

    func testRemotePictures() {
        for html in ["<img src=\"https://e/p.gif\">", "<img src='//e/p'>", "<td background=http://e/b>", "<p style=\"background:url( 'https://e/x')\">",
                     "<img srcset='https://e/a 2x'>", "<style>@import 'https://e/s.css';</style>"] {
            XCTAssertTrue(MailPage(content(html: html)).hidesRemotePictures, html)
        }
        let picture = content(html: "<img src='https://e/p'>")
        XCTAssertFalse(MailPage(picture, remotePictures: true).hidesRemotePictures)
        XCTAssertTrue(MailPage(picture, remotePictures: true).html.contains("img-src data: https:;"))
        XCTAssertFalse(MailPage(content(html: "<a href='https://e/'>a link</a>")).hidesRemotePictures)
    }

    /// Each begins what the search for pictures looks for, again and again, without an end.
    func testAHostileMailIsQuick() {
        for piece in ["src=", " ", "src=\"", "url(", "data", "url(   ", "<a ", "cid:"] {
            let start = Date()
            _ = MailPage.asksServers(String(repeating: piece, count: 5 * 1024 * 1024 / piece.utf8.count))
            XCTAssertLessThan(Date().timeIntervalSince(start), 10, piece)
        }
        let start = Date()
        _ = MailPage.asksServers("url(" + String(repeating: " ", count: 5 * 1024 * 1024))
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
    }

    #if os(macOS)
    /// WebKit takes them: without the rules no mail is shown.
    @MainActor
    func testTheWebViewsRulesCompile() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mail-rules-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try XCTUnwrap(WKContentRuleListStore(url: folder))
        for pictures in [false, true] {
            let list = try await store.compileContentRuleList(forIdentifier: "t\(pictures)", encodedContentRuleList: MailPage.contentRules(remotePictures: pictures))
            XCTAssertNotNil(list)
        }
    }
    #endif

    func testPicturesOfTheMail() {
        func part(_ id: String, _ type: String) -> String { "--b\r\nContent-Type: \(type)\r\nContent-ID: <\(id)>\r\nContent-Transfer-Encoding: base64\r\n\r\nQUJD\r\n" }
        let page = MailPage(content(html: "<img src=\"cid:a@x\"><img src='cid:b%40x'><img src=cid:c><img src=cid:no>",
                                    part("a@x", "image/png") + part("b@x", "image/gif") + part("c", "image/svg+xml")))
        XCTAssertTrue(page.html.contains("<img src=\"data:image/png;base64,QUJD\"><img src='data:image/gif;base64,QUJD'><img src=cid:c><img src=cid:no>"))
        XCTAssertFalse(page.hidesRemotePictures)
    }

    func testTextIsText() {
        let mail = MailPart(Data("Content-Type: text/plain\r\n\r\n<b>&\r\nline".utf8)).content
        XCTAssertTrue(MailPage(mail).html.contains("<pre>&lt;b&gt;&amp;"))
        var both = content(html: "<b>x</b>")
        both.text = "the text"
        XCTAssertTrue(MailPage(both, showsHTML: false).html.contains("<pre>the text</pre>"))
        both.html = String(repeating: "<div>", count: 2_000_000)
        XCTAssertTrue(MailPage(both).html.contains("<pre>the text</pre>"), "too much to lay out")
        XCTAssertLessThan(MailPage(.init()).html.count, 2000)
    }

    func testAPageNamedAsAnOfficeFile() {
        let page = Data("<html><img src=https://e/x></html>".utf8)
        for ending in ["doc", "XLS", "docx", "rtf"] { XCTAssertFalse(MailPage.isOfficeFile(page, ending: ending), ending) }
        XCTAssertTrue(MailPage.isOfficeFile(Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1, 0]), ending: "doc"))
        XCTAssertTrue(MailPage.isOfficeFile(Data("PK\u{3}\u{4}x".utf8), ending: "docx"))
        XCTAssertTrue(MailPage.isOfficeFile(Data("{\\rtf1 x}".utf8), ending: "rtf"))
    }

    func testWhatALinkOpens() {
        for (link, opens) in [("https://a.example/x", true), ("http://a.example", true), ("mailto:a@b.example", true), ("file:///etc/passwd", false),
                              ("cmds://x", false), ("javascript:1", false), ("https:///x", false), ("data:text/html,x", false), ("x-apple.systempreferences:", false)] {
            XCTAssertEqual(URL(string: link).map(MailPage.opens) ?? false, opens, link)
        }
    }

    // MARK: The list

    private func entry(_ uid: UInt32, _ id: String, answers: String = "", at: TimeInterval = 0, flags: Set<String> = []) -> MailEntry {
        var fetched = MailFetched([])
        fetched.uid = uid
        fetched.flags = flags
        fetched.received = Date(timeIntervalSince1970: at == 0 ? TimeInterval(uid) : at)
        fetched.sections["HEADER"] = Data("""
        From: Taro <taro@a.example>\r\nTo: b@b.example\r\nSubject: =?utf-8?B?44GC?=\r\nMessage-ID: <\(id)>\r\n\(answers)Content-Type: multipart/mixed; boundary=x\r\n\r\n
        """.utf8)
        return MailEntry(fetched)!
    }

    func testAnEntry() {
        let entry = entry(7, "a@x", flags: ["\\Seen", "\\FLAGGED"])
        XCTAssertEqual(entry.subject, "あ")
        XCTAssertEqual(entry.from?.name, "Taro")
        XCTAssertTrue(entry.isFlagged && !entry.isUnread && !entry.isAnswered && entry.hasAttachment)
        XCTAssertNil(MailEntry(MailFetched([])))
    }

    func testConversations() {
        let list = [
            entry(1, "a"), entry(2, "b"),
            entry(3, "c", answers: "In-Reply-To: <a>\r\n"),
            // Answers a mail that is not here, as 5 does. The last names two, and joins the nearest.
            entry(4, "d", answers: "References: <gone>\r\n"), entry(5, "e", answers: "References: <gone>\r\n"),
            entry(6, "f", answers: "References: <b> <a>\r\n", flags: ["\\Seen"]),
        ]
        let groups = MailConversation.group(list)
        XCTAssertEqual(groups.map { $0.entries.map(\.uid) }, [[1, 3, 6], [4, 5], [2]])
        XCTAssertTrue(groups[0].isUnread)
        XCTAssertEqual(MailConversation.group([]), [])
    }

    /// A stranger's mail that names all of them does not make them one.
    func testAMailThatNamesManyJoinsOne() {
        let list = (1...50).map { entry(UInt32($0), "m\($0)") } + [entry(51, "x", answers: "References: " + (1...50).map { "<m\($0)>" }.joined(separator: " ") + "\r\n")]
        XCTAssertEqual(MailConversation.group(list).map(\.entries.count).max(), 2)
    }

    /// 50,000 mails, each an answer to the one before.
    func testALongConversationIsQuick() {
        let list = (1...50_000).map { UInt32($0) }.map { uid -> MailEntry in
            var entry = entry(1, "x")
            entry.uid = uid
            entry.messageID = "m\(uid)"
            entry.answers = ["m\(uid - 1)"]
            return entry
        }
        let start = Date()
        XCTAssertEqual(MailConversation.group(list.reversed()).count, 1)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    // MARK: The cache

    func testCache() throws {
        let support = FileManager.default.temporaryDirectory.appendingPathComponent("mail-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: support) }
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let cache = MailCache(support: support, account: UUID(), limit: 1000)
        let inbox = MailFolder(raw: "INBOX", delimiter: "/", flags: []), odd = MailFolder(raw: "../../x", delimiter: "/", flags: [])
        XCTAssertNil(cache.list(of: inbox))
        let list = MailCache.List(uidValidity: 1, entries: [entry(1, "a")], isComplete: true)
        try cache.keep(list, of: inbox)
        XCTAssertEqual(cache.list(of: inbox), list)
        try cache.keep(Data("odd".utf8), 1, of: odd)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: support.path), ["mail-cache"], "inside its own folder")

        for uid in 1...6 as ClosedRange<UInt32> {
            try cache.keep(Data(count: 200), uid, of: inbox)
            let file = try XCTUnwrap(FileManager.default.enumerator(at: support, includingPropertiesForKeys: nil)?.allObjects.compactMap { $0 as? URL }
                .first { $0.lastPathComponent == "\(uid).eml" && (try? Data(contentsOf: $0).count) == 200 })
            XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: Double(uid) - 1000)], ofItemAtPath: file.path)
        }
        XCTAssertNil(cache.mail(1, of: inbox), "the oldest went")
        XCTAssertNotNil(cache.mail(6, of: inbox))
        try cache.keep(Data(count: 300), 9, of: inbox)
        XCTAssertNil(cache.mail(9, of: inbox), "too large to keep")

        try cache.keep(.init(uidValidity: 2, entries: [], isComplete: true), of: inbox)
        XCTAssertNil(cache.mail(6, of: inbox), "another mail has this number now")
        try cache.removeAll()
        XCTAssertNil(cache.list(of: inbox))
        try cache.removeAll()
    }
}
