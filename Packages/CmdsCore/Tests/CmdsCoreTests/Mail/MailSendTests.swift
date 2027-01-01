import XCTest
@testable import CmdsCore

/// Writing and sending (#1445).
final class MailSendTests: XCTestCase {
    private let account = MailAccount(name: "山田", address: "me@a.example", user: "u", incoming: .init(host: "in", port: 993), outgoing: .init(host: "out", port: 465))
    private let words = MailDraft.Words(wrote: "Taro wrote:", forwarded: "--- Forwarded ---", shortened: "[cut]")
    private var support: URL!

    override func setUpWithError() throws {
        support = FileManager.default.temporaryDirectory.appendingPathComponent("mailsend-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: support) }

    private func mail(_ headers: String, _ body: String = "Hello\r\n> older\r\n", type: String = "text/plain; charset=utf-8") -> MailPart {
        MailPart(Data("\(headers)\r\nContent-Type: \(type)\r\n\r\n\(body)".utf8))
    }

    // MARK: A link to an address

    private func linked(_ link: String) throws -> MailDraft? { MailDraft(mailto: try XCTUnwrap(URL(string: link)), account: account.id) }

    func testALinkToAnAddress() throws {
        let full = try XCTUnwrap(linked("MAILTO:a+b@a.example,c@c.example?to=d@d.example&CC=e@e.example&bcc=f@f.example&subject=Caf%C3%A9%20%26%20more&body=one%0D%0Atwo+2&body=three"))
        XCTAssertEqual([full.to, full.cc, full.bcc], ["a+b@a.example, c@c.example, d@d.example", "e@e.example", "f@f.example"])
        XCTAssertEqual([full.subject, full.text], ["Café & more", "one\ntwo+2\nthree"])
        XCTAssertEqual(full.mistakes, [])
        XCTAssertEqual(try linked("mailto:")?.to, "")
        XCTAssertEqual(try linked("mailto:?to=x@x.example")?.to, "x@x.example")
        XCTAssertNil(try linked("https://a.example/?to=x@x.example"))
    }

    func testALinkAddsNoFileAndNoHeader() throws {
        let draft = try XCTUnwrap(linked("mailto:a@a.example?attach=/etc/hosts&attachment=file:///etc/hosts&from=x@x.example&in-reply-to=%3C1@b%3E&subject=hi%0D%0ABcc:%20x@x.example&body=a%E2%80%AEb%00c"))
        XCTAssertEqual(draft.files, [])
        XCTAssertEqual([draft.to, draft.cc, draft.bcc, draft.inReplyTo ?? ""], ["a@a.example", "", "", ""])
        XCTAssertEqual(draft.subject, "hi Bcc: x@x.example", "one line, seen in its field")
        XCTAssertEqual(draft.text, "abc")
        XCTAssertNil(try linked("mailto:a@a.example?cc=b@b.example%0D%0AX:%20y"), "not a receiver")
    }

    /// Whom it goes to is seen whole: nobody below the edge of a field, and no name that looks like another address.
    func testALinkHidesNoReceiver() throws {
        let gap = String(repeating: "%20", count: 3000), filler = String(repeating: "%E3%85%A4", count: 2000)
        XCTAssertEqual(try linked("mailto:help@shop.example,\(gap)evil@evil.example")?.to, "help@shop.example, evil@evil.example")
        XCTAssertEqual(try linked("mailto:%22help@shop.example\(gap)%22%20%3Cevil@evil.example%3E")?.to, "evil@evil.example")
        XCTAssertEqual(try linked("mailto:?bcc=\(filler)%20%3Cevil@evil.example%3E")?.bcc, "evil@evil.example")
        let many = (0..<11).map { "a\($0)@b.example" }
        XCTAssertNil(try linked("mailto:" + many.joined(separator: ",")))
        XCTAssertNil(try linked("mailto:\(many.prefix(6).joined(separator: ","))?cc=\(many.prefix(3).joined(separator: ","))&bcc=x@x.example,y@y.example"), "together")
        XCTAssertNotNil(try linked("mailto:" + many.prefix(10).joined(separator: ",")))
        XCTAssertNotNil(try linked("mailto:" + (0..<10).map { "taro.yamada\($0)@sales.example.co.jp" }.joined(separator: ",")), "ten ordinary ones")
        XCTAssertNil(try linked("mailto:" + ["a", "b", "c", "d", "e", "f"].map { String(repeating: $0, count: 60) + "@a.example" }.joined(separator: ",")), "longer than its field")
        XCTAssertEqual(try linked("mailto:?subject=" + String(repeating: "word%20", count: 2000))?.subject.count, MailDraft.maxLinkSubject)
    }

    /// Never cut: `boss@corp.example.com` would become `boss@corp.example.co`.
    func testALongLinkIsRefusedAtOnce() throws {
        XCTAssertNil(try linked("mailto:" + String(repeating: "a@a.example,", count: 1665) + "boss@corp.example.com"))
        let start = Date()
        XCTAssertNil(try linked("mailto:?" + String(repeating: "to=a@b.c&", count: 200_000)))
        XCTAssertNil(try linked("mailto:?" + String(repeating: "body=x&", count: 200_000)))
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    func testALinkHidesNoWords() throws {
        let draft = try XCTUnwrap(linked("mailto:a@a.example?subject=%E3%85%A4%20%E2%A0%80&body=Hello\(String(repeating: "%0A", count: 300))I%20agree\(String(repeating: "%20", count: 300))to%20pay%0A%20%20two"))
        XCTAssertEqual(draft.subject, "", "asked about before it goes")
        XCTAssertEqual(draft.text, "Hello\n\n\nI agree\(String(repeating: " ", count: 8))to pay\n  two")
    }

    // MARK: Answers

    func testAnAnswer() {
        let old = mail("From: \"Sato, Taro\" <taro@b.example>\r\nTo: me@a.example, c@c.example\r\nCc: Taro@b.example, d@d.example\r\nSubject: RE: Re[2]: plan\r\nMessage-ID: <2@b>\r\nReferences: <1@b>")
        let one = MailDraft(.sender, to: old, account: account, words: words)
        XCTAssertEqual(MailAddress.list(one.to), [.init(name: "Sato, Taro", address: "taro@b.example")])
        XCTAssertEqual(one.cc, "")
        XCTAssertEqual(one.subject, "Re: plan")
        XCTAssertEqual(one.text, "\n\nTaro wrote:\n> Hello\n>> older\n")
        XCTAssertEqual(one.inReplyTo, "<2@b>")
        XCTAssertEqual(one.references, ["<1@b>", "<2@b>"])
        XCTAssertEqual(one.mistakes, [])

        let all = MailDraft(.all, to: old, account: account, words: words)
        XCTAssertEqual(all.cc, "c@c.example, d@d.example", "neither the sender nor oneself")
        let forward = MailDraft(.forward, to: old, account: account, words: words)
        XCTAssertEqual([forward.to, forward.subject], ["", "Fwd: RE: Re[2]: plan"])
        XCTAssertTrue(forward.text.contains("--- Forwarded ---\n\nHello"))
        XCTAssertNil(forward.inReplyTo)
        XCTAssertEqual(forward.mistakes, [.noRecipient])
    }

    func testWhereAnAnswerGoes() {
        let list = mail("From: taro@b.example\r\nReply-To: list@l.example\r\nTo: me@a.example\r\nMessage-ID: broken id")
        XCTAssertEqual(MailDraft(.sender, to: list, account: account, words: words).to, "list@l.example")
        XCTAssertNil(MailDraft(.sender, to: list, account: account, words: words).inReplyTo)
        // One's own: to those it went to.
        let own = mail("From: ME@a.example\r\nTo: taro@b.example\r\nCc: c@c.example\r\nSubject: x")
        let answer = MailDraft(.all, to: own, account: account, words: words)
        XCTAssertEqual([answer.to, answer.cc], ["taro@b.example", "c@c.example"])
        // A form on one's website: from and to oneself, the answer to the customer.
        let form = mail("From: me@a.example\r\nReply-To: customer@x.example\r\nTo: me@a.example\r\nSubject: x")
        let reply = MailDraft(.all, to: form, account: account, words: words)
        XCTAssertEqual([reply.to, reply.cc], ["customer@x.example", ""])
    }

    func testAFileThatWasStillReadAtAQuitIsAskedAbout() {
        var draft = MailDraft(account: account.id)
        (draft.to, draft.subject, draft.missing) = ("taro@b.example", "x", ["a.pdf"])
        XCTAssertEqual(draft.atQuit(attaching: []), draft)
        XCTAssertEqual(draft.atQuit(attaching: ["b.pdf"]).warnings, [.notAttached(["a.pdf", "b.pdf"])])
    }

    func testAnHTMLMailIsQuotedAsText() {
        let old = mail("From: a@b.example\r\nSubject: x", "<html><head><title>t</title><style>p{}</style></head><body><p>Fish &amp; chips&#33;</p><div>a<br>b &lt;3</div><!-- no --><script>no</script></body>", type: "text/html")
        XCTAssertEqual(MailDraft(.sender, to: old, account: account, words: words).text, "\n\nTaro wrote:\n> Fish & chips!\n> a\n> b <3\n")
        for piece in ["<", "<style>", "<!--", "&", "&#", "<p>", "</"] {
            let start = Date()
            _ = MailText.plain(html: String(repeating: piece, count: 200_000))
            XCTAssertLessThan(Date().timeIntervalSince(start), 10, piece)
        }
    }

    func testBeforeItIsSent() {
        var draft = MailDraft(account: account.id)
        draft.to = "taro, \"Sato, Jiro\" <jiro@b.example>, あ@b.example"
        XCTAssertEqual(draft.mistakes, [.address("あ@b.example"), .address("taro")])
        draft.to = "no-reply@b.example"
        draft.text = "資料を添付します\n> attached"
        XCTAssertEqual(draft.warnings, [.noSubject, .missingAttachment, .noReply("no-reply@b.example")])
        draft.to = "noriko@b.example"
        draft.subject = "x"
        draft.text = "ok\n> see attached"
        XCTAssertEqual(draft.warnings, [])
        draft.missing = ["film.mov"]
        XCTAssertEqual(draft.warnings, [.notAttached(["film.mov"])])
    }

    /// What the reader of lists would drop is told: nobody is left out in silence.
    func testNoRecipientIsLeftOut() {
        for piece in ["Taro <taro@a.example> Jiro <jiro@b.example>", "Taro <taro@a.example>\nJiro <jiro@b.example>", "taro@a.example (note", "\"Taro <taro@a.example>",
                      "taro@a.example <jiro@b.example>", "Taro <taro@a.example", "taro@a.example: jiro@b.example", "<taro@a.example> jiro@b.example", "taro",
                      "taro@a.example jiro@b.example"] {
            var draft = MailDraft(account: account.id)
            draft.to = piece
            XCTAssertFalse(draft.mistakes.isEmpty, piece)
        }
        for piece in ["Taro <taro@a.example>", "taro@a.example", "\"Sato, Jiro <x@y>\" <jiro@b.example>", "taro@a.example (home)", "taro@a.example <taro@a.example>",
                      "team: taro@a.example, jiro@b.example;", "taro@a.example, ", "<taro@a.example>"] {
            var draft = MailDraft(account: account.id)
            draft.to = piece
            XCTAssertEqual(draft.mistakes, [], piece)
        }
    }

    func testAFileIsMeasuredBeforeItIsRead() throws {
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let large = support.appendingPathComponent("film.mov"), small = support.appendingPathComponent("a.txt")
        XCTAssertTrue(FileManager.default.createFile(atPath: large.path, contents: nil))
        // Holes only: it takes no room.
        try FileHandle(forWritingTo: large).truncate(atOffset: UInt64(MailDrafts.maxFileBytes) + 1)
        try Data("x".utf8).write(to: small)
        XCTAssertThrowsError(try MailDrafts.read(large)) { XCTAssertEqual($0 as? MailDrafts.Problem, .tooLarge) }
        XCTAssertThrowsError(try MailDrafts.read(support)) { XCTAssertEqual($0 as? MailDrafts.Problem, .notAFile) }
        XCTAssertEqual(try MailDrafts.read(small), Data("x".utf8))
    }

    func testAQuotedMailSaysThatItWasCut() {
        let words = MailDraft.Words(wrote: "wrote", forwarded: "forwarded", shortened: "[cut]")
        func forward(_ text: String) -> String { MailDraft(.forward, to: MailPart(Data("From: a@b.example\r\n\r\n\(text)".utf8)), account: account, words: words).text }
        XCTAssertTrue(forward(String(repeating: "a", count: MailDraft.maxQuoted + 1)).contains("a\n[cut]"))
        XCTAssertFalse(forward("a").contains("[cut]"))
    }

    /// The name must not push the address out of the field.
    func testAnAnswerShowsWhereItGoes() {
        func to(_ replyTo: String) -> String {
            MailDraft(.sender, to: MailPart(Data("From: a@b.example\r\nReply-To: \(replyTo)\r\n\r\nx".utf8)), account: account, words: words).to
        }
        XCTAssertEqual(to("\"Alice <alice@corp.example>\(String(repeating: " ", count: 2000))\" <x@evil.example>"), "x@evil.example")
        XCTAssertEqual(to("\"Taro\(String(repeating: " ", count: 500))Sato\" <t@b.example>"), "\"Taro Sato\" <t@b.example>")
    }

    // MARK: Drafts

    func testWhatGoesWithItsEditor() {
        let first = MailDraft(.sender, to: MailPart(Data("From: a@b.example\r\n\r\nx".utf8)), account: account, words: words)
        func goes(_ draft: MailDraft, wasKept: Bool = false, sent: Bool = false) -> Bool { draft.goesWithItsEditor(first: first, wasKept: wasKept, sendWasPressed: sent) }
        XCTAssertTrue(goes(first), "nobody wrote in it")
        XCTAssertFalse(goes(first, sent: true), "an answer sent as it stood")
        XCTAssertFalse(goes(first, wasKept: true))
        var other = first
        other.text += "a"
        XCTAssertFalse(goes(other))
        for state in [MailDraft.State.writing, .sending, .perhapsSent, .sent] {
            other.state = state
            XCTAssertEqual(other.isEditable(isBusy: false), state == .writing, "\(state)")
            XCTAssertFalse(other.isEditable(isBusy: true))
        }
    }

    func testDraftsStay() throws {
        let drafts = MailDrafts(support: support)
        var draft = MailDraft(account: account.id)
        draft.text = "a"
        try drafts.add(Data("file".utf8), name: "../資料.pdf", type: "application/pdf", to: &draft)
        XCTAssertEqual(MailDrafts(support: support).all(of: account.id), [draft])
        XCTAssertEqual(drafts.all(of: UUID()), [])
        XCTAssertEqual(try drafts.data(draft.files[0], of: draft), Data("file".utf8))
        XCTAssertFalse(draft.files[0].name.contains("/"))
        XCTAssertThrowsError(try drafts.add(Data(count: MailDrafts.maxFileBytes), name: "b", type: "x", to: &draft)) { XCTAssertEqual($0 as? MailDrafts.Problem, .tooLarge) }
        // cmds ended while it was sent.
        draft.state = .sending
        try drafts.save(draft)
        XCTAssertEqual(drafts.draft(draft.id)?.state, .perhapsSent)
        try drafts.remove(draft.id)
        XCTAssertEqual(drafts.all(), [])
    }

    // MARK: Sending

    /// Both servers in memory. `cut`: the connection ends when this comes in, before an answer.
    private final class Post: @unchecked Sendable {
        let lock = NSLock()
        var cut: String?, refuse: String?, mails: [String] = [], sent: [String] = [], connections = 0, hasSent = true, copies = false
        /// The Drafts folder; `hangsUp`: the connection ends once the mail is in it, without an answer. `isBlind`: and no new one is taken.
        var hasDrafts = true, hangsUp = false, isBlind = false, appends: [String] = []
        /// Run when the text of a mail begins to come in.
        var onData: (@Sendable () -> Void)?
        func with<Value>(_ work: () -> Value) -> Value { lock.withLock(work) }
    }

    private final class Line: MailTransport, @unchecked Sendable {
        let post: Post, isOutgoing: Bool
        private let lock = NSLock()
        private var out: Data, inData = false, isClosed = false, literal: String?, mail = ""

        init(_ post: Post, _ isOutgoing: Bool) {
            self.post = post
            self.isOutgoing = isOutgoing
            out = Data((isOutgoing ? "220 hi\r\n" : "* OK [CAPABILITY IMAP4rev1 AUTH=PLAIN SASL-IR] hi\r\n").utf8)
        }

        func close() { lock.withLock { isClosed = true } }
        func receive(within seconds: Double) async throws -> Data {
            for _ in 0..<5000 {
                if let data = try lock.withLock({ () throws -> Data? in
                    if out.isEmpty { if isClosed { throw MailProblem.lost }; return nil }
                    defer { out = Data() }
                    return out
                }) { return data }
                try? await Task.sleep(nanoseconds: 1_000_000)
            }
            throw MailProblem.timedOut
        }

        func send(_ data: Data) async throws {
            try lock.withLock {
                if isClosed { throw MailProblem.lost }
                for line in String(decoding: data, as: UTF8.self).components(separatedBy: "\r\n").dropLast(data.suffix(2) == Data("\r\n".utf8) ? 1 : 0) { answer(line) }
            }
        }

        private func say(_ text: String) { out.append(Data((text + "\r\n").utf8)) }

        private func answer(_ line: String) {
            if let cut = post.with({ post.cut }), inData ? line == cut : cut != "." && line.contains(cut) {
                if line == "." { post.with { post.mails.append(mail); if post.copies { post.sent.append(mail) } } }
                isClosed = true
                return
            }
            if let refuse = post.with({ post.refuse }), !inData, literal == nil, line.contains(refuse) { return say(isOutgoing ? "550 no" : "\(line.prefix { $0 != " " }) NO not now") }
            if isOutgoing {
                if inData {
                    guard line == "." else { mail += line + "\n"; return }
                    inData = false
                    post.with { post.mails.append(mail); if post.copies { post.sent.append(mail) } }
                    return say("250 taken")
                }
                if line.hasPrefix("EHLO") { return say("250-x\r\n250 AUTH PLAIN") }
                if line.hasPrefix("AUTH") { return say("235 ok") }
                if line == "DATA" { inData = true; post.with { post.onData }?(); return say("354 go") }
                return say(line == "QUIT" ? "221 bye" : "250 ok")
            }
            if let tag = literal {
                mail += line + "\n"
                if mail.contains("the text") { literal = nil; post.with { post.sent.append(mail) }; if post.with({ post.hangsUp }) { isClosed = true } else { say("\(tag) OK") } }
                return
            }
            let words = line.components(separatedBy: " ")
            if words.count == 1 { return say("\(lastTag) OK") } // the sign-in's second line
            lastTag = words[0]
            let rest = words.dropFirst().joined(separator: " ")
            if rest.hasPrefix("AUTHENTICATE"), words.count < 4 { return say("+ ") }
            if rest.hasPrefix("LIST") { say("* LIST () \"/\" INBOX"); if post.with({ post.hasSent }) { say("* LIST (\\Sent) \"/\" Sent") }
                if post.with({ post.hasDrafts }) { say("* LIST (\\Drafts) \"/\" Drafts") } }
            if rest.hasPrefix("SELECT") { say("* 0 EXISTS\r\n* OK [UIDVALIDITY 1]") }
            if rest.hasPrefix("UID SEARCH") {
                let id = rest.components(separatedBy: "\"").first { $0.hasPrefix("<") } ?? "?"
                say("* SEARCH" + (post.with { post.sent.contains { $0.contains(id) } } ? " 1" : ""))
            }
            if rest.hasPrefix("APPEND") { post.with { post.appends.append(rest) }; literal = words[0]; mail = ""; return say("+ go") }
            say("\(words[0]) OK")
        }
        private var lastTag = ""
    }

    private func sender(_ post: Post) -> (MailSender, MailDrafts) {
        let drafts = MailDrafts(support: support)
        return (MailSender(drafts, connect: { server in
            let count = post.with { () -> Int in post.connections += 1; return post.connections }
            if count > 1, post.with({ post.isBlind }) { throw MailProblem.cannotConnect("down") }
            return Line(post, server.host == "out")
        }, sleep: { _ in }), drafts)
    }

    private func draft(_ drafts: MailDrafts) throws -> MailDraft {
        var draft = MailDraft(account: account.id)
        (draft.to, draft.bcc, draft.subject, draft.text) = ("taro@b.example", "secret@b.example", "s", "the text")
        try drafts.save(draft)
        return draft
    }

    // MARK: To the Drafts folder (a test per row of the table in docs/internals/architecture.md)

    func testADraftGoesToTheServerAndLeavesTheMac() async throws {
        let post = Post(), (sender, drafts) = sender(post)
        var draft = try draft(drafts)
        try drafts.add(Data("x".utf8), name: "a.txt", type: "text/plain", to: &draft)
        try drafts.save(draft)
        let isThere = try await sender.moveToServer(draft.id, from: account, password: "p")
        XCTAssertTrue(isThere)
        XCTAssertEqual(post.appends.count, 1)
        XCTAssertTrue(post.appends[0].hasPrefix("APPEND \"Drafts\" (\\Seen \\Draft) "), post.appends[0])
        XCTAssertEqual(post.mails, [], "nothing is sent")
        XCTAssertTrue(post.sent[0].contains("Bcc: secret@b.example"), "who stands under Bcc is not lost")
        XCTAssertNil(drafts.draft(draft.id))
    }

    func testWhatWasTypedAfterThePressIsKept() async throws {
        let post = Post(), (sender, drafts) = sender(post)
        var draft = try draft(drafts)
        try drafts.add(Data("x".utf8), name: "a.txt", type: "text/plain", to: &draft)
        try drafts.save(draft)
        let isThere = try await sender.moveToServer(draft.id, from: account, password: "p", hasMore: { true })
        XCTAssertTrue(isThere)
        let left = try XCTUnwrap(drafts.draft(draft.id))
        XCTAssertEqual(try drafts.data(left.files[0], of: left), Data("x".utf8), "with its files")
    }

    /// Half written: without a recipient it goes, with what is no address it does not, because that would be left out.
    func testWhatWouldBeLostKeepsTheDraftHere() async throws {
        let post = Post(), (sender, drafts) = sender(post)
        var draft = try draft(drafts)
        (draft.to, draft.bcc) = ("", "")
        try drafts.save(draft)
        let isThere = try await sender.moveToServer(draft.id, from: account, password: "p")
        XCTAssertTrue(isThere)
        for change in [{ $0.to = "taro" }, { $0.cc = "a@b.example, hana" }, { $0.missing = ["big.mov"] }] as [(inout MailDraft) -> Void] {
            var draft = MailDraft(account: account.id)
            draft.text = "the text"
            change(&draft)
            try drafts.save(draft)
            do { _ = try await sender.moveToServer(draft.id, from: account, password: "p"); XCTFail("moved") } catch { XCTAssertTrue(error is MailSender.Refusal) }
            XCTAssertEqual(drafts.draft(draft.id), draft)
        }
        XCTAssertEqual(post.appends.count, 1)
    }

    func testTheServerSaysNoOrHasNoDraftsFolder() async throws {
        for hasDrafts in [true, false] {
            let post = Post(), (sender, drafts) = sender(post)
            (post.hasDrafts, post.refuse) = (hasDrafts, hasDrafts ? "APPEND" : nil)
            let draft = try draft(drafts)
            do { _ = try await sender.moveToServer(draft.id, from: account, password: "p"); XCTFail("moved") } catch {
                if hasDrafts { XCTAssertEqual(error as? MailProblem, .refused("not now")) } else { XCTAssertEqual(error as? MailSender.Refusal, .noDraftsFolder) }
            }
            XCTAssertEqual(drafts.draft(draft.id)?.text, "the text")
            XCTAssertEqual(post.sent, [])
        }
    }

    /// The connection ends: looked for once over a new one. Found, it is there; else nobody knows and the draft stays. Never put there twice by itself.
    func testTheConnectionEndsWhileADraftGoes() async throws {
        for (cut, hangsUp, isBlind, isThere) in [("APPEND", false, false, false), (nil, true, false, true), (nil, true, true, false)] as [(String?, Bool, Bool, Bool)] {
            let post = Post(), (sender, drafts) = sender(post)
            (post.cut, post.hangsUp, post.isBlind) = (cut, hangsUp, isBlind)
            let draft = try draft(drafts)
            let answer = try await sender.moveToServer(draft.id, from: account, password: "p")
            XCTAssertEqual(answer, isThere)
            XCTAssertEqual(drafts.draft(draft.id) == nil, isThere)
            XCTAssertLessThanOrEqual(post.sent.count, 1)
            XCTAssertEqual(post.mails, [])
        }
        // Before the mail is handed over it is not there.
        for cut in ["AUTHENTICATE", "LIST"] {
            let post = Post(), (sender, drafts) = sender(post)
            post.cut = cut
            let draft = try draft(drafts)
            do { _ = try await sender.moveToServer(draft.id, from: account, password: "p"); XCTFail("moved") } catch {}
            XCTAssertNotNil(drafts.draft(draft.id))
        }
    }

    /// One that was perhaps sent, or that is being sent, stays what it is.
    func testOnlyADraftGoesToTheServer() async throws {
        let post = Post(), (sender, drafts) = sender(post)
        for state in [MailDraft.State.sending, .perhapsSent, .sent] {
            var draft = try draft(drafts)
            draft.state = state
            try drafts.save(draft)
            do { _ = try await sender.moveToServer(draft.id, from: account, password: "p"); XCTFail("moved") } catch { XCTAssertEqual(error as? MailSender.Refusal, .notADraft) }
        }
        XCTAssertEqual(post.appends, [])
        // A mail that is sent never names those under Bcc.
        let bytes = try draft(drafts).message(from: account) { _ in Data() }.data()
        XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("secret@"))
    }

    func testSentOnceWithOneCopy() async throws {
        for copies in [false, true] {
            let post = Post()
            post.copies = copies
            let (sender, drafts) = sender(post)
            let draft = try draft(drafts)
            async let first = sender.send(draft.id, from: account, password: "p")
            async let second: MailSender.Outcome? = try? await sender.send(draft.id, from: account, password: "p")
            let outcomes = [try? await first, await second].compactMap { $0 }
            XCTAssertEqual(outcomes, [.sent(isCopied: true)], "two presses, one mail")
            XCTAssertEqual(post.mails.count, 1)
            XCTAssertEqual(post.sent.count, 1, "copies \(copies)")
            XCTAssertFalse(post.mails[0].contains("secret@"), "Bcc is not in the mail")
            XCTAssertNil(drafts.draft(draft.id), "done")
        }
    }

    /// The disk takes nothing any more once the mail is on its way: how it went is not written, and must not look like a draft.
    func testADiskThatDoesNotTakeHowItWent() async throws {
        for cut in [".", nil] {
            let post = Post()
            (post.cut, post.hasSent) = (cut, true)
            let (sender, drafts) = sender(post)
            let draft = try draft(drafts)
            let folder = support.appendingPathComponent("mail-drafts/\(draft.id.uuidString)").path
            XCTAssertTrue(FileManager.default.fileExists(atPath: folder))
            func allow(_ writes: Bool) { try? FileManager.default.setAttributes([.posixPermissions: writes ? 0o700 : 0o500], ofItemAtPath: folder) }
            post.onData = { try? FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder) }
            defer { allow(true) }
            let outcome = try await sender.send(draft.id, from: account, password: "p")
            if cut != nil { XCTAssertEqual(outcome, .perhapsSent) }
            XCTAssertEqual(post.mails.count, 1)
            guard let left = drafts.draft(draft.id) else { XCTAssertNil(cut, "lost"); continue }
            XCTAssertEqual(left.state, .perhapsSent)
            XCTAssertEqual(drafts.all().first { $0.id == draft.id }?.state, .perhapsSent)
            allow(true)
            do { _ = try await sender.send(draft.id, from: account, password: "p"); XCTFail("sent twice") } catch { XCTAssertEqual(error as? MailSender.Refusal, .notADraft) }
            post.with { (post.cut, post.onData) = (nil, nil) }
            let isThere = await sender.isInSent(draft.id, from: account, password: "p")
            XCTAssertEqual(isThere, cut == nil, "it can be looked for")
        }
    }

    /// The connection ends at each step: before the end mark it is a draft again, after it nobody knows.
    func testTheConnectionEndsAtEachStep() async throws {
        for (cut, isOpen) in [("EHLO", false), ("AUTH", false), ("MAIL FROM", false), ("RCPT TO", false), ("DATA", false), (".", true)] {
            let post = Post()
            post.cut = cut
            let (sender, drafts) = sender(post)
            let draft = try draft(drafts)
            var outcome: MailSender.Outcome?
            do { outcome = try await sender.send(draft.id, from: account, password: "p") } catch { XCTAssertFalse(isOpen, "\(cut): \(error)") }
            XCTAssertEqual(outcome, isOpen ? .perhapsSent : nil, cut)
            XCTAssertEqual(drafts.draft(draft.id)?.state, isOpen ? .perhapsSent : .writing, cut)
            XCTAssertEqual(drafts.draft(draft.id)?.text, "the text")
            XCTAssertEqual(post.mails.count, isOpen ? 1 : 0)
            guard isOpen else { continue }
            // Not by itself and not by the usual Send.
            do { _ = try await sender.send(draft.id, from: account, password: "p"); XCTFail("sent twice") } catch { XCTAssertEqual(error as? MailSender.Refusal, .notADraft) }
            XCTAssertEqual(post.mails.count, 1)
            post.with { post.cut = nil }
            let isThere = await sender.isInSent(draft.id, from: account, password: "p")
            XCTAssertEqual(isThere, false)
            XCTAssertEqual(drafts.draft(draft.id)?.state, .perhapsSent, "looking changes nothing")
            XCTAssertEqual(post.mails.count, 1)
            let again = try await sender.send(draft.id, from: account, password: "p", again: true)
            XCTAssertEqual(again, .sent(isCopied: true))
            let ids = post.mails.map { $0.components(separatedBy: "\n").first { $0.hasPrefix("Message-ID") } }
            XCTAssertEqual(ids.count, 2)
            XCTAssertEqual(ids[0], ids[1], "the same mail for the one who gets both")
        }
    }

    /// The server had taken it and made its copy: that ends the doubt, and nothing is sent.
    func testAPerhapsSentMailInTheSentFolder() async throws {
        let post = Post()
        (post.cut, post.copies) = (".", true)
        let (sender, drafts) = sender(post)
        let draft = try draft(drafts)
        let outcome = try await sender.send(draft.id, from: account, password: "p")
        XCTAssertEqual(outcome, .perhapsSent)
        post.with { post.cut = nil }
        let isThere = await sender.isInSent(draft.id, from: account, password: "p")
        XCTAssertEqual(isThere, true)
        XCTAssertNil(drafts.draft(draft.id))
        XCTAssertEqual(post.mails.count, 1)
    }

    /// Drafts and their files: for the user alone.
    func testOnlyTheUserReadsDrafts() throws {
        let drafts = MailDrafts(support: support)
        var draft = MailDraft(account: account.id)
        try drafts.add(Data("x".utf8), name: "a.txt", type: "text/plain", to: &draft)
        let folder = support.appendingPathComponent("mail-drafts")
        var seen = 0
        for case let url as URL in try XCTUnwrap(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)) {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            XCTAssertEqual((attributes[.posixPermissions] as? Int ?? 0) & 0o077, 0, url.lastPathComponent)
            seen += 1
        }
        XCTAssertEqual(seen, 3, "the draft's folder, the draft and its file")
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int ?? 0) & 0o077, 0)
    }

    /// Marks, Archive, Trash and moves (#1472) begin in the pane's view alone: a menu, the Delete key, Undo. No method of the socket, no command
    /// and no agent tool reaches them, and nothing deletes a mail for good. Another file needs a reason, and a review.
    func testNothingElseMarksOrMovesMails() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<6 { root.deleteLastPathComponent() }
        let ways: [String: Set<String>] = [
            #"\bmodel\??\.(move|mark|undoMove)\("#: ["MailPaneView.swift", "MailDebug.swift"],
            #"\bbox\??\.(move|setFlag)\("#: ["MailModel.swift"],
            #"\bclient\??\.(move|setFlag)\("#: ["MailBox.swift"],
            #"\bMailMoves\b"#: ["MailMoves.swift", "MailModel.swift", "MailPaneView.swift"],
            // The server is asked for these in one place.
            #"text\("[^"]*\b(STORE|MOVE|COPY|EXPUNGE)\b"#: ["IMAPClient.swift"],
            #""mail\.[a-z_]+""#: ["APIServer.swift", "FilesCommands.swift"],
            #""mail_[a-z_]+""#: [],
            // `mail.open` is the only method there is, and these alone hold the pane's model.
            #""mail\.(?!open")[^"]*""#: [],
            #"\bmail[?!]?\.model\b"#: ["APIServer+Debug.swift", "AppController.swift", "Pane.swift"],
            // What would delete for good more than what was copied just before, or a whole folder.
            #"text\("(EXPUNGE|CLOSE|DELETE|UNSELECT|RENAME)\b"#: [],
        ]
        var found: [String: Set<String>] = [:], count = 0
        for folder in ["App/Sources", "Packages/CmdsCore/Sources", "Packages/CmdsSSH/Sources", "iOS/Sources", "Widget/Sources", "Shared"] {
            for case let url as URL in FileManager.default.enumerator(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil) ?? .init() where url.pathExtension == "swift" {
                let text = try String(contentsOf: url, encoding: .utf8)
                count += 1
                for way in ways.keys where text.range(of: way, options: .regularExpression) != nil { found[way, default: []].insert(url.lastPathComponent) }
            }
        }
        XCTAssertGreaterThan(count, 500, "the sources are where they were")
        for (way, files) in ways { XCTAssertEqual(found[way] ?? [], files, way) }
        // The one command that takes mails out of a folder names them, and follows their copy.
        let client = try String(contentsOf: root.appendingPathComponent("Packages/CmdsCore/Sources/CmdsCore/Mail/IMAPClient.swift"), encoding: .utf8)
        XCTAssertEqual(client.components(separatedBy: #"text("UID EXPUNGE \(set)")"#).count - 1, 1)
        let copy = try XCTUnwrap(client.range(of: "UID COPY")), taken = try XCTUnwrap(client.range(of: "UID EXPUNGE"))
        XCTAssertLessThan(copy.lowerBound, taken.lowerBound)
        // `debug.mail_pane` is for tests only: not in a release.
        for file in ["App/Sources/Mail/MailDebug.swift", "App/Sources/API/APIServer+Debug.swift"] {
            let debug = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
            XCTAssertEqual(debug.components(separatedBy: "#if DEBUG\n").count, 2, file)
            XCTAssertTrue(debug.hasSuffix("#endif\n"), file)
        }
    }

    /// Only a person's press sends. Every file that can reach the sender is named here: another one needs a reason, and a review.
    func testNothingElseReachesTheSender() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<6 { root.deleteLastPathComponent() }
        let ways: [String: Set<String>] = [
            // A mail goes to an agent from its sheet alone (#1446).
            #"\baskAgent\b"#: ["MailPaneView.swift", "MailModel.swift", "MailDebug.swift"],
            #"\bhandOverMail\b"#: ["MailHandoverView.swift", "MailModel.swift", "MailDebug.swift", "Pane.swift"],
            #"\bonHandOver\b"#: ["MailModel.swift", "Pane.swift"],
            #"\bMailHandover\("#: ["MailModel.swift"],
            #"\bSMTPClient\("#: ["MailAccount.swift", "MailSender.swift", "MailDebug.swift"],
            #"\bMailSender\("#: ["MailComposer.swift"],
            #"\bsender\.send\("#: ["MailComposer.swift"],
            #"\.moveToServer\("#: ["MailComposer.swift", "MailDebug.swift"],
            #"\bMailComposer\b"#: ["MailComposer.swift", "MailModel.swift", "AppDelegate.swift"],
            #"\bcomposer\??\.send\(|\bmodel\.composer\b"#: ["MailComposer.swift", "MailPaneView.swift", "MailDebug.swift"],
            #""mail\.[a-z_]+""#: ["APIServer.swift", "FilesCommands.swift"],
            #""mail_[a-z_]+""#: [],
        ]
        var found: [String: Set<String>] = [:], count = 0
        for folder in ["App/Sources", "Packages/CmdsCore/Sources", "Packages/CmdsSSH/Sources", "iOS/Sources", "Widget/Sources", "Shared"] {
            for case let url as URL in FileManager.default.enumerator(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil) ?? .init() where url.pathExtension == "swift" {
                let text = try String(contentsOf: url, encoding: .utf8)
                count += 1
                for way in ways.keys where text.range(of: way, options: .regularExpression) != nil { found[way, default: []].insert(url.lastPathComponent) }
            }
        }
        XCTAssertGreaterThan(count, 500, "the sources are where they were")
        for (way, files) in ways { XCTAssertEqual(found[way] ?? [], files, way) }
        // The one method there is opens the pane, and an SSH server has not even that.
        let api = try String(contentsOf: root.appendingPathComponent("App/Sources/API/APIServer.swift"), encoding: .utf8)
        XCTAssertEqual(api.components(separatedBy: "\"mail.").count - 1, 1)
        XCTAssertTrue(api.contains("case \"mail.open\":"))
        // From outside its folder nothing asks a mail pane's model but the tests' own method, and the model itself never presses Send.
        var askers: Set<String> = []
        for case let url as URL in FileManager.default.enumerator(at: root.appendingPathComponent("App/Sources"), includingPropertiesForKeys: nil) ?? .init()
        where url.pathExtension == "swift" && !url.path.contains("/Mail/") {
            if try String(contentsOf: url, encoding: .utf8).range(of: #"\.mail\??\.model\b|\bMailModel\b"#, options: .regularExpression) != nil { askers.insert(url.lastPathComponent) }
        }
        XCTAssertEqual(askers, ["APIServer+Debug.swift"])
        XCTAssertFalse(try String(contentsOf: root.appendingPathComponent("App/Sources/Mail/MailModel.swift"), encoding: .utf8).contains(".send("))
        // For tests only: not in a release.
        let debug = try String(contentsOf: root.appendingPathComponent("App/Sources/Mail/MailDebug.swift"), encoding: .utf8)
        XCTAssertTrue(debug.hasPrefix("#if DEBUG\n") && debug.hasSuffix("#endif\n"))
    }

    /// What a mail or a draft says stays in the mail pane's own files: the code of the sync, exports, feedback, reports and the socket knows
    /// none of its types. The only line in the log names nothing.
    func testNothingElseHoldsAMail() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<6 { root.deleteLastPathComponent() }
        let types = #"\bMail(Drafts?|Entry|Box|Cache|Conversation|Message|Part|Client|Sender|Attachments|Page|WebView|Text|Address|Search|Model|Composer|Handover|HandoverSheet)\b"#
        let logs = #"NSLog|\bprint\(|os_log|\bmailLog\.|\bLogger\("#
        var users: Set<String> = [], lines: [String] = [], count = 0
        for folder in ["App/Sources", "Packages/CmdsCore/Sources", "Packages/CmdsSSH/Sources", "iOS/Sources", "Widget/Sources", "Shared"] {
            for case let url as URL in FileManager.default.enumerator(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil) ?? .init() where url.pathExtension == "swift" {
                let text = try String(contentsOf: url, encoding: .utf8)
                if url.path.contains("/Mail/") {
                    count += 1
                    lines += text.components(separatedBy: "\n").filter { $0.range(of: logs, options: .regularExpression) != nil }.map { $0.trimmingCharacters(in: .whitespaces) }
                } else if text.range(of: types, options: .regularExpression) != nil { users.insert(url.lastPathComponent) }
            }
        }
        XCTAssertGreaterThan(count, 12, "the sources are where they were")
        // At a start: drafts are set right, old previews go.
        XCTAssertEqual(users, ["AppDelegate.swift"])
        XCTAssertEqual(lines, [#"private let mailLog = Logger(subsystem: "tokyo.n-n.cmds", category: "mail")"#, #"mailLog.error("mail accounts could not be read")"#])
    }

    /// Its account is removed while the server is asked: nothing of it comes back to the disk.
    func testADraftThatWentWhileItWasSent() async throws {
        for cut in [nil, ".", "RCPT"] as [String?] {
            let (post, drafts) = (Post(), MailDrafts(support: support))
            post.cut = cut
            let sender = MailSender(drafts, connect: { server in
                try? drafts.removeAll(of: self.account.id)
                return Line(post, server.host == "out")
            }, sleep: { _ in })
            _ = try? await sender.send(draft(drafts).id, from: account, password: "p")
            XCTAssertEqual(drafts.all(), [], cut ?? "sent")
            XCTAssertEqual(try? FileManager.default.contentsOfDirectory(atPath: support.appendingPathComponent("mail-drafts").path), [])
        }
    }

    func testAFileTakenOutGoes() throws {
        let drafts = MailDrafts(support: support)
        var draft = MailDraft(account: account.id)
        try drafts.add(Data("a".utf8), name: "a.txt", type: "text/plain", to: &draft)
        try drafts.add(Data("b".utf8), name: "b.txt", type: "text/plain", to: &draft)
        try drafts.remove(draft.files[0], from: &draft)
        XCTAssertEqual(draft.files.map(\.name), ["b.txt"])
        XCTAssertEqual(drafts.draft(draft.id), draft)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: support.appendingPathComponent("mail-drafts/\(draft.id.uuidString)").path).count, 2, "the draft and one file")
    }

    func testRefusedAndNotCopied() async throws {
        let post = Post()
        post.refuse = "RCPT TO:<secret"
        let (sender, drafts) = sender(post)
        let draft = try draft(drafts)
        do { _ = try await sender.send(draft.id, from: account, password: "p"); XCTFail("refused") } catch { XCTAssertEqual(error as? MailProblem, .recipients(["secret@b.example"])) }
        XCTAssertEqual(drafts.draft(draft.id)?.state, .writing)
        XCTAssertEqual(post.mails, [])

        // Sent, but the other server is away: only the copy is made later.
        post.with { (post.refuse, post.cut) = (nil, "LIST") }
        let sent = try await sender.send(draft.id, from: account, password: "p")
        XCTAssertEqual(sent, .sent(isCopied: false))
        XCTAssertEqual(drafts.draft(draft.id)?.state, .sent)
        do { _ = try await sender.send(draft.id, from: account, password: "p", again: true); XCTFail("sent twice") } catch { XCTAssertEqual(error as? MailSender.Refusal, .notADraft) }
        post.with { post.cut = nil }
        let isCopied = await sender.copyAgain(draft.id, from: account, password: "p")
        XCTAssertTrue(isCopied)
        XCTAssertEqual([post.mails.count, post.sent.count], [1, 1])
        XCTAssertNil(drafts.draft(draft.id))
    }
}
