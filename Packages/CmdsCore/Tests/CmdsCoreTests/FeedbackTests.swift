import XCTest
@testable import CmdsCore

/// Feedback that becomes an issue (#1352): the text, what is marked in it, and that it is sent once, with a stand-in for GitHub.
final class FeedbackTests: XCTestCase {
    private let facts = Feedback.Facts(cmdsVersion: "0.174.0 (215)", macOSVersion: "27.4.0", macModel: "Mac16,12",
                                       memoryBytes: 17_179_869_184, pressure: .warning, language: "ja")

    // MARK: The text

    func testBodyHasTheTextAndTheFactsAndNothingElse() {
        let body = Feedback.body(kind: .hardToUse, text: "  Tabs are small.\nReally. \n", facts: facts, leftOut: [], reference: "fb-12345678")
        XCTAssertEqual(body, """
            ### Hard to use

            Tabs are small.
            Really.

            ---
            - cmds: 0.174.0 (215)
            - macOS: 27.4.0
            - Mac: Mac16,12
            - Memory: 16 GB
            - Memory pressure: warning
            - Language: ja

            Sent with Help › Send Feedback (fb-12345678)

            """)
        let without = Feedback.body(kind: .wish, text: "x", facts: facts, leftOut: Set(Feedback.Fact.allCases), reference: "fb-1")
        XCTAssertEqual(without, "### I would like…\n\nx\n\n---\nSent with Help › Send Feedback (fb-1)\n")
    }

    /// No path, address, account or variable gets in with a fact, whatever the value handed over.
    func testFactsTakeNothingPrivate() {
        for value in ["/Users/me/project", "~/x", "me@site.test", "https://site.test", "A=b", "one\ntwo", String(repeating: "a", count: 41), ""] {
            let facts = Feedback.Facts(cmdsVersion: value, macOSVersion: value, macModel: value, memoryBytes: 1 << 34, pressure: .normal, language: value)
            XCTAssertEqual(Set(facts.values.keys), [.memory, .memoryPressure], value)
        }
        let body = Feedback.body(kind: .broken, text: "x", facts: facts, leftOut: [], reference: "fb-1")
        for value in ProcessInfo.processInfo.environment.values where value.count > 5 { XCTAssertFalse(body.contains(value), "a variable") }
        // As a word: a short user name is in many words.
        XCTAssertNil(body.range(of: #"(?<![A-Za-z0-9])\#(NSRegularExpression.escapedPattern(for: NSUserName()))(?![A-Za-z0-9])"#, options: .regularExpression))
        XCTAssertFalse(body.contains(NSHomeDirectory()))
    }

    func testTitleIsTheFirstLine() {
        XCTAssertEqual(Feedback.title(from: "\n  The   sidebar\tjumps \nmore"), "The sidebar jumps")
        XCTAssertEqual(Feedback.title(from: String(repeating: "あ", count: 200)).count, Feedback.maxTitleLength)
        XCTAssertEqual(FeedbackItem(text: "first", title: "  ").shownTitle, "first")
        XCTAssertEqual(FeedbackItem(text: "first", title: "mine").shownTitle, "mine")
    }

    func testSuspiciousPartsAreFound() {
        func kinds(_ text: String) -> [Feedback.Suspicion] { Feedback.findings(in: text).map(\.kind) }
        XCTAssertEqual(kinds("write to me@site.test please"), [.email])
        XCTAssertEqual(kinds("it is in /Users/me/work and ~/x"), [.homeFolder, .homeFolder])
        XCTAssertEqual(kinds("ok\nexport API_KEY=abc123\nok"), [.secret])
        XCTAssertEqual(kinds("key " + "ghp" + "_0123456789abcdefghijABCDEFGHIJ012345"), [.secret])
        XCTAssertEqual(kinds("パスワードは himitsu です"), [.secret])
        XCTAssertEqual(kinds("The password field is too small. 設定のパスワードの欄が小さい。"), [])
        XCTAssertEqual(kinds("ask @octocat about @types/node, not `@objc` or a@b"), [.mention, .mention])
        XCTAssertEqual(kinds("-@octocat /@octocat .@octocat (@octocat"), [.mention, .mention, .mention, .mention])
        // What cmds adds itself is nothing to ask about.
        let item = FeedbackItem(text: "The sidebar jumps")
        XCTAssertEqual(kinds(item.content(facts: facts)), [])
        let text = "a me@site.test b"
        XCTAssertEqual(Feedback.findings(in: text).map { String(text[$0.range]) }, ["me@site.test"])
    }

    /// A log pasted into the text: a long run of letters took 6 s for 20,000 characters.
    func testALongRunOfLettersIsLookedAtQuickly() {
        let start = ContinuousClock.now
        XCTAssertEqual(Feedback.findings(in: String(repeating: "a1", count: Feedback.maxTextLength / 2)).map(\.kind), [])
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(2))
        // Pieces joined by "-", as in a list of identifiers: the rule for NAME=value took 23 s for half of it.
        let pieces = ContinuousClock.now
        _ = Feedback.findings(in: String(repeating: "a1b2-c3d4-", count: Feedback.maxTextLength / 10))
        XCTAssertLessThan(ContinuousClock.now - pieces, .seconds(3))
        XCTAssertEqual(Feedback.findings(in: String(repeating: "a-", count: 100) + "API_KEY=x1").map(\.kind), [.secret])
        XCTAssertEqual(Feedback.findings(in: String(repeating: "a", count: 100) + "@site.test").map(\.kind), [.email])
    }

    func testWhatMayHaveArrivedStaysAsItWas() {
        XCTAssertFalse(FeedbackItem(text: "x").isLocked)
        XCTAssertTrue(FeedbackItem(text: "x", state: .unsure).isLocked)
        let draft = FeedbackItem(text: "x", commentOn: 3)
        XCTAssertEqual(draft.toEdit(), draft)
        // Opened in the browser: a new one, so neither the record nor the reference of what may be there is used again.
        let opened = FeedbackItem(kind: .wish, text: "x", title: "t", state: .inBrowser), again = opened.toEdit()
        XCTAssertNotEqual(again.id, opened.id)
        XCTAssertEqual([again.text, again.shownTitle, again.kind.rawValue], ["x", "t", "wish"])
        XCTAssertEqual(again.state, .draft)
    }

    /// GitHub refuses the text every time, or the issue it was for is gone: there is a way on, and nothing is taken for unsent.
    func testATextGitHubRefusesCanBeWrittenAsNew() {
        let item = FeedbackItem(text: "x")
        func failure(_ stderr: String, _ item: FeedbackItem) -> FeedbackSender.Failure? {
            FeedbackSender(run: { arguments in
                if arguments == FeedbackSender.accountArguments, !stderr.contains("auth login") { return .finished(status: 0, stdout: Data("me\n".utf8), stderr: "") }
                return .finished(status: 1, stdout: Data(), stderr: stderr)
            }, withFile: { _, body in body("/x") }).send(item, facts: facts, shown: "me") { _ in true }.failure
        }
        let refused = failure("GraphQL: Unable to create comment because issue is locked (addComment)", item)
        XCTAssertEqual(refused?.offersAgain, true)
        if case .unsure = refused {} else { XCTFail("\(String(describing: refused))") }
        var gone = FeedbackItem(text: "x", state: .unsure)
        gone.commentOn = 7
        XCTAssertEqual(failure("GraphQL: Could not resolve to an issue or pull request with the number of 7. (repository.issue)", gone)?.offersAgain, true)
        XCTAssertEqual(failure("error connecting to api.github.com", item)?.offersAgain, false)
        XCTAssertEqual(failure("To get started with GitHub CLI, please run:  gh auth login", item)?.offersAgain, false)
    }

    /// #1375: a token that may not create issues is refused every time; the browser has a sign-in of its own.
    func testARefusedTokenCanGoOnInTheBrowser() {
        func failure(_ stderr: String, at refused: String, _ item: FeedbackItem = FeedbackItem(text: "x")) -> FeedbackSender.Failure? {
            FeedbackSender(run: { arguments in
                if arguments.joined(separator: " ").hasPrefix(refused) { return .finished(status: 1, stdout: Data(), stderr: stderr) }
                return .finished(status: 0, stdout: Data((arguments == FeedbackSender.accountArguments ? "me\n" : "[]").utf8), stderr: "")
            }, withFile: { _, body in body("/x") }).send(item, facts: facts, shown: "me") { _ in true }.failure
        }
        let token = "GraphQL: Resource not accessible by personal access token (createIssue)"
        let refused = failure(token, at: "issue create")
        XCTAssertEqual(refused, .unsure(.other(token)), "looked for before it goes on in the browser")
        XCTAssertEqual(refused?.offersBrowser, true)
        XCTAssertEqual(failure(token, at: "api user")?.offersBrowser, true)
        XCTAssertEqual(failure("HTTP 404: Not Found", at: "issue create")?.offersBrowser, true)
        XCTAssertEqual(failure(token, at: "issue list", FeedbackItem(text: "x", state: .unsure))?.offersBrowser, true)
        // The browser would not get further.
        XCTAssertEqual(failure("error connecting to api.github.com", at: "issue create")?.offersBrowser, false)
        XCTAssertEqual(failure("the 'nntokyo/cmds' repository has disabled issues", at: "issue create")?.offersBrowser, false)
        XCTAssertEqual(FeedbackSender.Failure.otherAccount("you").offersBrowser, false)
        XCTAssertEqual(FeedbackSender.Failure.tooOld.offersBrowser, false)
        XCTAssertEqual(FeedbackSender.Failure.notKept.offersBrowser, false)
        for reason in [GitHubIssues.Failure.timedOut, .issueNotFound, .notSignedIn] {
            XCTAssertFalse(FeedbackSender.Failure.unsure(reason).offersBrowser, "\(reason)")
        }
        XCTAssertEqual(failure("GraphQL: Unable to create comment because issue is locked (addComment)", at: "issue create")?.offersBrowser, false)
    }

    func testOnlyTheRefusedTextGoesOnInTheBrowser() {
        let refused = FeedbackItem(text: "x", state: .unsure), other = FeedbackItem(text: "x")
        var choice = FeedbackBrowserChoice()
        XCTAssertFalse(choice.holds(refused))
        choice.choose(refused)
        XCTAssertTrue(choice.holds(refused))
        XCTAssertFalse(choice.holds(other))
        // Write as New is refused by the same token.
        let again = refused.again()
        choice.carry(from: refused, to: again)
        XCTAssertTrue(choice.holds(again))
        choice.carry(from: other, to: other.again())
        XCTAssertFalse(choice.holds(other))
    }

    /// A list full of newer issues says nothing about an older one.
    func testAListThatDoesNotGoBackIsNoAnswer() throws {
        let sent = Date(timeIntervalSince1970: 1_000_000)
        var item = FeedbackItem(text: "x", state: .unsure)
        item.sentAt = sent
        func list(_ count: Int, key: String, after seconds: Double) throws -> Data {
            let date = ISO8601DateFormatter().string(from: sent.addingTimeInterval(seconds))
            return try JSONSerialization.data(withJSONObject: (0..<count).map { ["number": $0, "body": "", key: date] as [String: Any] })
        }
        XCTAssertEqual(FeedbackSender.found(item, inPublic: try list(100, key: "created_at", after: 60)).failure, .tooOld)
        XCTAssertEqual(FeedbackSender.found(item, inPublic: try list(100, key: "created_at", after: -3600)), .success(nil))
        XCTAssertEqual(FeedbackSender.found(item, inPublic: try list(99, key: "created_at", after: 60)), .success(nil))
        let full = try list(FeedbackSender.listLimit, key: "createdAt", after: 60)
        let sender = FeedbackSender(run: { XCTAssertEqual($0[1], "list"); return .finished(status: 0, stdout: full, stderr: "") }, withFile: { _, _ in XCTFail("sent"); return nil })
        XCTAssertEqual(sender.send(item, facts: facts, shown: "me") { _ in true }.failure, .tooOld)
    }

    // MARK: The browser

    func testBrowserAddress() throws {
        let short = Feedback.newIssueURL(title: "A & B + C", body: "1 + 1 = 2\n#x")
        XCTAssertTrue(short.complete)
        XCTAssertEqual(short.url.absoluteString,
                       "https://github.com/nntokyo/cmds/issues/new?title=A%20%26%20B%20%2B%20C&body=1%20%2B%201%20%3D%202%0A%23x")
        let long = Feedback.newIssueURL(title: "t", body: String(repeating: "あ", count: 2_000))
        XCTAssertFalse(long.complete, "to be pasted")
        XCTAssertEqual(long.url.absoluteString, "https://github.com/nntokyo/cmds/issues/new?title=t")
    }

    // MARK: Similar issues

    func testSimilarIssues() {
        func issue(_ number: Int, _ title: String) -> GitHubIssue {
            GitHubIssue(number: number, title: title, state: .open, labels: [], assignees: [])
        }
        let issues = [issue(1, "Sidebar jumps while an agent runs"), issue(2, "Browser pane: dark mode"), issue(3, "サイドバーの表示が分かりにくい"),
                      issue(4, "Browser pane: upload fails")]
        XCTAssertEqual(Feedback.similar(to: "the sidebar jumps around", in: issues).map(\.number), [1])
        XCTAssertEqual(Feedback.similar(to: "サイドバーが見づらい", in: issues).map(\.number), [3])
        XCTAssertEqual(Feedback.similar(to: "browser pane upload", in: issues).first?.number, 4)
        XCTAssertEqual(Feedback.similar(to: "hello", in: issues), [])
        XCTAssertEqual(Feedback.similar(to: "", in: issues), [])
    }

    // MARK: Sending

    /// A stand-in for GitHub: what it was asked, what it keeps, and how it answers next.
    private final class GitHub: @unchecked Sendable {
        enum Answer { case works, offline, slowButArrives, slowAndLost, signedOut, signedOutAtCreate, lostAfterwards }
        var answer = Answer.works
        var asked: [[String]] = []
        var issues: [(number: Int, body: String)] = []
        var comments: [String] = []
        var file = ""
        var takesFile = true
        /// The account `gh` uses now.
        var account = "me"

        func run(_ arguments: [String]) -> FeedbackSender.RunResult {
            if arguments == FeedbackSender.accountArguments, answer != .offline, answer != .signedOut {
                return .finished(status: 0, stdout: Data((account + "\n").utf8), stderr: "")
            }
            asked.append(arguments)
            func fail(_ text: String) -> FeedbackSender.RunResult { .finished(status: 1, stdout: Data(), stderr: text) }
            let offline = "error connecting to api.github.com\ncheck your internet connection or https://githubstatus.com"
            switch answer {
            case .offline: return fail(offline)
            case .signedOut, .signedOutAtCreate: return fail("To get started with GitHub CLI, please run:  gh auth login")
            case .slowAndLost: return .timedOut
            case .works, .slowButArrives, .lostAfterwards: break
            }
            switch arguments[1] {
            case "create": issues.append((issues.count + 1, file))
            case "comment": comments.append(file)
            case "list":
                let list = issues.map { ["number": $0.number, "url": "u", "body": $0.body] as [String: Any] }
                return .finished(status: 0, stdout: try! JSONSerialization.data(withJSONObject: list), stderr: "")
            default:
                return .finished(status: 0, stdout: try! JSONSerialization.data(withJSONObject: ["comments": comments.map { ["body": $0] }]), stderr: "")
            }
            if answer == .slowButArrives { return .timedOut }
            if answer == .lostAfterwards { return fail(offline) }
            let url = "https://github.com/nntokyo/cmds/issues/" + (arguments[1] == "create" ? "\(issues.count)" : "\(arguments[2])#issuecomment-9")
            return .finished(status: 0, stdout: Data("\nCreating issue in nntokyo/cmds\n\n\(url)\n".utf8), stderr: "")
        }

        func sender() -> FeedbackSender {
            FeedbackSender(run: { self.run($0) }, withFile: { text, body in
                guard self.takesFile else { return nil }
                self.file = text
                return body("/private/file")
            })
        }
    }

    private func send(_ item: inout FeedbackItem, _ github: GitHub, shown: String = "me") -> Result<FeedbackItem, FeedbackSender.Failure> {
        var kept = item
        let result = github.sender().send(item, facts: facts, shown: shown) { kept = $0; return true }
        item = kept
        return result
    }

    func testSentWithTheGitHubCLI() throws {
        let github = GitHub()
        var item = FeedbackItem(id: "fb-aaaa1111", text: "It broke; `rm -rf` $(x)")
        _ = try send(&item, github).get()
        XCTAssertEqual(item.state, .sent(number: 1, url: "https://github.com/nntokyo/cmds/issues/1"))
        XCTAssertEqual(github.asked, [["issue", "create", "--repo", "nntokyo/cmds", "--title", "It broke; `rm -rf` $(x)", "--body-file", "/private/file"]])
        XCTAssertEqual(github.issues.first?.body, item.content(facts: facts), "what was shown is what is sent")
        // Pressed again.
        _ = try send(&item, github).get()
        XCTAssertEqual(github.issues.count, 1)
    }

    /// `gh auth switch` while the window is open, or no name in it yet: nothing goes out under a name the person has not seen.
    func testNothingIsSentAsAnotherAccountThanTheOneShown() throws {
        let github = GitHub()
        var item = FeedbackItem(text: "x")
        github.account = "other"
        XCTAssertEqual(send(&item, github, shown: "me").failure, .otherAccount("other"))
        XCTAssertEqual(send(&item, github, shown: "").failure, .otherAccount("other"), "none was shown")
        github.account = ""
        XCTAssertEqual(send(&item, github, shown: "").failure, .notSent(.other("")), "no name to be had")
        github.answer = .offline
        XCTAssertEqual(send(&item, github, shown: "").failure, .notSent(.offline))
        XCTAssertEqual(item.state, .draft)
        XCTAssertNil(item.sentAt)
        XCTAssertTrue(github.issues.isEmpty)
        // One that may have arrived stays that way, and does not go out again as somebody else.
        github.answer = .slowAndLost
        github.account = "me"
        XCTAssertEqual(send(&item, github).failure, .unsure(.timedOut))
        (github.answer, github.account) = (.works, "other")
        XCTAssertEqual(send(&item, github).failure, .otherAccount("other"))
        XCTAssertEqual(item.state, .unsure)
        XCTAssertTrue(github.issues.isEmpty)
        // Seen by now, and pressed again.
        _ = try send(&item, github, shown: "other").get()
        XCTAssertEqual(github.issues.count, 1)
    }

    /// Refused before anything went out, while the log still holds the text of a moment ago: what was written since stays.
    func testATryThatDoesNotGetThroughKeepsWhatWasJustWritten() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("feedback-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = FeedbackLog(url: FeedbackStore.url(supportDirectory: folder))
        for (account, answer) in [("other", GitHub.Answer.works), ("me", .offline), ("me", .slowAndLost)] {
            var item = log.keepDraft(FeedbackItem(text: "first"))
            item.text = "first and more"
            item.leftOut = [.macModel]
            let github = GitHub()
            (github.account, github.answer) = (account, answer)
            XCTAssertNotNil(github.sender().send(item, facts: facts, shown: "me") { log.put($0) }.failure)
            let after = item.standing(as: log.item(id: item.id))
            XCTAssertEqual(after.text, "first and more")
            XCTAssertEqual(after.leftOut, [.macModel])
            XCTAssertEqual(after.state, answer == .slowAndLost ? .unsure : .draft)
            XCTAssertEqual(after.sentAt != nil, answer == .slowAndLost)
        }
        XCTAssertEqual(FeedbackItem(text: "x").standing(as: nil).text, "x")
    }

    func testAnUnknownEndNeverMakesASecondIssue() throws {
        for answer in [GitHub.Answer.slowButArrives, .lostAfterwards] {
            let github = GitHub()
            github.answer = answer
            var item = FeedbackItem(text: "x")
            guard case .failure(.unsure) = send(&item, github) else { return XCTFail("known") }
            XCTAssertEqual(item.state, .unsure)
            // Still no network: not sent again.
            github.answer = .offline
            XCTAssertEqual(send(&item, github).failure, .unsure(.offline))
            XCTAssertEqual(item.state, .unsure)
            github.answer = .works
            _ = try send(&item, github).get()
            XCTAssertEqual(item.state, .sent(number: 1, url: "https://github.com/nntokyo/cmds/issues/1"))
            XCTAssertEqual(github.issues.count, 1)
        }
        // It did not arrive: sent then.
        let github = GitHub()
        github.answer = .slowAndLost
        var item = FeedbackItem(text: "x")
        XCTAssertEqual(send(&item, github).failure, .unsure(.timedOut))
        github.answer = .works
        _ = try send(&item, github).get()
        XCTAssertEqual(github.issues.count, 1)
    }

    func testAFailureKeepsTheDraft() {
        let github = GitHub()
        github.answer = .signedOut
        var item = FeedbackItem(text: "x")
        XCTAssertEqual(send(&item, github).failure, .notSent(.notSignedIn))
        XCTAssertEqual(item.state, .draft)
        XCTAssertEqual(item.text, "x")
        XCTAssertNil(item.sentAt, "nothing went out")
        // The name is still read, then the sign-in is gone.
        github.answer = .signedOutAtCreate
        XCTAssertEqual(send(&item, github).failure, .notSent(.notSignedIn))
        XCTAssertEqual(item.state, .draft)
        XCTAssertNil(item.sentAt)
        github.answer = .works
        github.takesFile = false
        XCTAssertEqual(send(&item, github).failure, .notKept)
        XCTAssertEqual(item.state, .draft)
        // What cannot be kept is not sent: after a crash nobody would know.
        github.takesFile = true
        let count = github.asked.count
        XCTAssertEqual(github.sender().send(item, facts: facts, shown: "me") { _ in false }.failure, .notKept)
        var last: FeedbackItem?
        _ = github.sender().send(item, facts: facts, shown: "me") { last = $0; return false }
        XCTAssertEqual(last, item, "nothing went out: it can still be changed")
        XCTAssertEqual(github.asked.count, count)
    }

    func testACommentOnAnIssue() throws {
        let github = GitHub()
        github.answer = .slowButArrives
        var item = FeedbackItem(text: "Me too", commentOn: 7)
        XCTAssertEqual(send(&item, github).failure, .unsure(.timedOut))
        github.answer = .works
        _ = try send(&item, github).get()
        XCTAssertEqual(github.comments.count, 1)
        XCTAssertEqual(item.state, .sent(number: 7, url: "https://github.com/nntokyo/cmds/issues/7"))
        XCTAssertTrue(github.issues.isEmpty)
    }

    func testStore() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("feedback-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = FeedbackStore.url(supportDirectory: folder)
        XCTAssertEqual(FeedbackStore.load(from: url), [])
        let draft = FeedbackItem(text: "draft", changedAt: Date(timeIntervalSince1970: 1))
        let sent = (0..<(FeedbackStore.maxSent + 5)).map {
            FeedbackItem(text: "\($0)", state: .sent(number: $0, url: "u"), changedAt: Date(timeIntervalSince1970: 100 + Double($0)))
        }
        try FeedbackStore.save(sent + [draft], to: url)
        let loaded = try XCTUnwrap(FeedbackStore.load(from: url))
        XCTAssertEqual(loaded.count, FeedbackStore.maxSent + 1)
        XCTAssertEqual(loaded.last, draft, "a draft is never dropped")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int, 0o600)
        try Data("{".utf8).write(to: url)
        XCTAssertEqual(FeedbackStore.load(from: url), [])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.contains("corrupt") }.count, 1)
    }

    /// A file that cannot be read is not written over, and nothing is sent without a record.
    func testLog() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("feedback-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = FeedbackStore.url(supportDirectory: folder)
        let log = FeedbackLog(url: url)
        var item = FeedbackItem(text: "a")
        XCTAssertTrue(log.put(item))
        item.text = "b"
        XCTAssertTrue(log.put(item))
        XCTAssertEqual(FeedbackLog(url: url).items.map(\.text), ["b"])
        XCTAssertTrue(log.remove(id: item.id))
        XCTAssertEqual(FeedbackLog(url: url).items, [])
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false) // reading it fails, and it stays
        XCTAssertFalse(FeedbackLog(url: url).put(item))
    }

    /// The draft that is written, against the list, which may be older.
    func testDraftsInTheLog() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("feedback-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = FeedbackLog(url: FeedbackStore.url(supportDirectory: folder))
        let old = log.keepDraft(FeedbackItem(text: "old"))
        var now = old
        now.text = "old and new"
        XCTAssertEqual(log.edit(old, leaving: now).item.text, "old and new", "Edit on the one that is open")
        XCTAssertEqual(log.items.count, 1)
        let kept = try XCTUnwrap(log.item(id: old.id))
        XCTAssertEqual(log.keepDraft(kept, now: .distantFuture), kept, "nothing changed: not written again")
        // What may have arrived is not written over, also by an older draft of it.
        let unsure = FeedbackItem(text: "out", state: .unsure)
        log.put(unsure)
        var changed = unsure
        changed.text = "changed"
        _ = log.keepDraft(changed)
        XCTAssertEqual(log.item(id: unsure.id)?.text, "out")
        XCTAssertNotEqual(unsure.again().id, unsure.id)
        XCTAssertEqual(unsure.again().state, .draft)
        // Emptied: gone.
        now.text = " \n"
        _ = log.keepDraft(now)
        XCTAssertNil(log.item(id: old.id))
        XCTAssertFalse(FeedbackItem(text: " \n\t").hasText)
        XCTAssertFalse(FeedbackItem(text: String(repeating: "x", count: Feedback.maxTextLength)).isCut)
        XCTAssertTrue(FeedbackItem(text: String(repeating: "x", count: Feedback.maxTextLength + 1)).isCut)
    }

    /// Without the GitHub CLI an attempt whose end is unknown is looked for in the public lists before the browser opens.
    func testAnEarlierAttemptIsFoundWithoutTheCLI() throws {
        var item = FeedbackItem()
        let issues = Data(#"[{"number":3,"body":null},{"number":4,"body":"x (\#(item.id))","html_url":"https://github.com/\#(Feedback.repository)/issues/4"}]"#.utf8)
        XCTAssertEqual(FeedbackSender.found(item, inPublic: issues), .success(.sent(number: 4, url: FeedbackSender.url(4))))
        XCTAssertEqual(FeedbackSender.found(FeedbackItem(), inPublic: issues), .success(nil), "not there")
        XCTAssertEqual(FeedbackSender.found(item, inPublic: Data(#"{"message":"rate limit"}"#.utf8)).failure, .unsure(.other("")), "no answer is not the same as not there")
        XCTAssertEqual(FeedbackSender.publicLookURL(for: item)?.path(), "/repos/\(Feedback.repository)/issues")
        item.commentOn = 7
        let comments = Data(#"[{"body":"(\#(item.id))","html_url":"https://evil.test/"}]"#.utf8)
        XCTAssertEqual(FeedbackSender.found(item, inPublic: comments), .success(.sent(number: 7, url: FeedbackSender.url(7))))
        XCTAssertEqual(FeedbackSender.publicLookURL(for: item)?.path(), "/repos/\(Feedback.repository)/issues/comments")
    }

    func testPublicListLeavesPullRequestsOut() throws {
        let data = Data(#"[{"number":1,"title":"A","state":"open"},{"number":2,"title":"B","state":"open","pull_request":{}}]"#.utf8)
        XCTAssertEqual(try GitHubIssues.parsePublicList(data).map(\.number), [1])
        XCTAssertNotNil(GitHubIssues.publicListURL(repository: Feedback.repository))
        XCTAssertNil(GitHubIssues.publicListURL(repository: "a/b?x"))
    }
}

private extension Result {
    var failure: Failure? { if case .failure(let failure) = self { failure } else { nil } }
}
