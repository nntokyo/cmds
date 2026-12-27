import XCTest
@testable import CmdsCore

/// The login a session belongs to, and the account to resume it under (#790).
final class ClaudeSessionOwnerTests: XCTestCase {
    private var home = ""
    private let sid = "11111111-2222-3333-4444-555555555555"

    private func pick(_ owner: String, _ current: String?, _ accounts: [ClaudeAccount]) -> String? {
        ClaudeSessionOwner.accountToResume(sessionID: sid, owner: owner, current: current, accounts: accounts, home: home,
                                           login: { ClaudeSessionOwner.login(configDir: $0, home: self.home) })?.name
    }

    override func setUpWithError() throws {
        home = NSTemporaryDirectory() + "owner-\(UUID().uuidString)"
        for (dir, id) in [(".claude-a", "owner-a"), (".claude-b", "owner-b"), (".claude-c", "owner-a")] {
            try FileManager.default.createDirectory(atPath: "\(home)/\(dir)/projects/-tmp", withIntermediateDirectories: true)
            try Data(#"{"oauthAccount":{"accountUuid":"\#(id)"}}"#.utf8).write(to: URL(fileURLWithPath: "\(home)/\(dir)/.claude.json"))
        }
        try Data(#"{"oauthAccount":{"accountUuid":"owner-default"}}"#.utf8).write(to: URL(fileURLWithPath: "\(home)/.claude.json"))
        // The transcript only a and b can reach (c is signed in as a's owner too, but does not share it).
        for dir in [".claude-a", ".claude-b"] {
            try Data("{}\n".utf8).write(to: URL(fileURLWithPath: "\(home)/\(dir)/projects/-tmp/\(sid).jsonl"))
        }
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(atPath: home) }

    func testOwnerFromTheTranscript() {
        let transcript = Data(("""
            {"type":"session-owner","accountUuid":"owner-a","via":"login","sessionId":"s"}
            {"type":"user","message":"mentions \\"type\\":\\"session-owner\\" in text"}
            {"type":"assistant"}
            """).utf8)
        XCTAssertEqual(ClaudeSessionOwner.owner(transcript: transcript), "owner-a")
        XCTAssertNil(ClaudeSessionOwner.owner(transcript: Data(#"{"type":"user"}"#.utf8)))
        // A record without "via":"login": Claude Code was seen resuming those under another login (#794).
        XCTAssertNil(ClaudeSessionOwner.owner(transcript: Data(#"{"type":"session-owner","accountUuid":"owner-a","sessionId":"s"}"#.utf8)))
    }

    func testOwnerFromTheStartOfALongFile() throws {
        let path = "\(home)/t.jsonl"
        var text = #"{"type":"session-owner","accountUuid":"owner-b","via":"login"}"# + "\n"
        text += String(repeating: #"{"type":"assistant","x":"0123456789"}"# + "\n", count: 400)
        try Data(text.utf8).write(to: URL(fileURLWithPath: path))
        XCTAssertEqual(ClaudeSessionOwner.owner(transcriptAt: path, window: 1024), "owner-b")
    }

    func testAccountToResume() {
        let a = ClaudeAccount(name: "a", configDir: "\(home)/.claude-a"), b = ClaudeAccount(name: "b", configDir: "\(home)/.claude-b")
        let c = ClaudeAccount(name: "c", configDir: "\(home)/.claude-c")
        // Saved under b, owned by a: back to a.
        XCTAssertEqual(pick("owner-a", "\(home)/.claude-b", [a, b]), "a")
        // Already under the owner's login, or no account signed in as the owner: kept.
        XCTAssertNil(pick("owner-a", "\(home)/.claude-a", [a, b]))
        XCTAssertNil(pick("owner-x", "\(home)/.claude-a", [a, b]))
        // An account of the owner that cannot reach the transcript is passed over.
        XCTAssertEqual(pick("owner-a", "\(home)/.claude-b", [c, a, b]), "a")
        XCTAssertNil(pick("owner-a", "\(home)/.claude-b", [c, b]))
        // The owner's account at its limit: the session stays where it was switched to.
        var limited = a
        limited.limit = ClaudeAccountLimit(kind: .usageLimit, resetsAt: Date().addingTimeInterval(3600))
        XCTAssertNil(pick("owner-a", "\(home)/.claude-b", [limited, b]))
        // The default config directory (a plain claude) reads ~/.claude.json.
        XCTAssertNil(pick("owner-default", nil, [a, b]))
        XCTAssertEqual(pick("owner-b", nil, [a, b]), "b")
    }

    /// What a resume under each account does; nothing is read twice for all accounts and panes (#1385).
    func testReadsAskOncePerFile() {
        var read: [String] = []
        let ids = ["/a": "owner-a", "/b": "owner-b", "/a2": "owner-a"]
        let reads = ClaudeSessionOwner.Reads(
            home: "/home",
            transcript: { id, dir in read.append("list \(dir) \(id)"); return dir == "/alone" ? nil : "\(dir)/\(id)" },
            owner: { read.append("owner \($0)"); return $0 == "/a/one" ? "owner-a" : nil },
            accountID: { read.append("id \($0)"); return ids[String($0.dropLast("/.claude.json".count))] })
        let one = AgentSession(agent: .claude, sessionID: "one", configDir: "/a")
        let noOwner = AgentSession(agent: .claude, sessionID: "two", configDir: "/a")
        func account(_ name: String) -> ClaudeAccount { ClaudeAccount(name: name, configDir: "/" + name) }
        for _ in 0..<2 {
            XCTAssertFalse(reads.leavesConversation(one, configDir: "/b"))
            XCTAssertTrue(reads.leavesConversation(one, configDir: "/alone"))
            XCTAssertEqual(reads.resume(one, configDir: "/a"), .continues)
            XCTAssertEqual(reads.resume(one, configDir: "/b"), .asks)
            // Signed out, or an API key: neither "goes on" nor "asks".
            XCTAssertEqual(reads.resume(one, configDir: "/signed-out"), .unknownLogin)
            // No owner recorded: goes on under any login, but not known to without one.
            XCTAssertEqual(reads.resume(noOwner, configDir: "/b"), .continues)
            XCTAssertEqual(reads.resume(noOwner, configDir: "/signed-out"), .unknownLogin)
            XCTAssertTrue(reads.sameSignIn(account("a"), account("a2")))
            XCTAssertFalse(reads.sameSignIn(account("a"), account("b")))
            XCTAssertFalse(reads.sameSignIn(account("signed-out"), account("a")))
        }
        XCTAssertEqual(read.count, Set(read).count, "\(read)")
        XCTAssertEqual(read.filter { $0.hasPrefix("id") },
                       ["id /a/.claude.json", "id /b/.claude.json", "id /signed-out/.claude.json", "id /a2/.claude.json"])
    }

    /// A press on "Continue with …" when the account changed since it was offered (#1385).
    func testAfterPress() {
        func after(_ pressed: ClaudeSessionOwner.Pressed, _ resume: ClaudeSessionOwner.Resume, skipped: Bool = false) -> ClaudeSessionOwner.AfterPress {
            ClaudeSessionOwner.afterPress(pressed, resume: resume, skippedOthers: skipped)
        }
        for pressed in [ClaudeSessionOwner.Pressed.offer, .resumeAgain, .underWay] {
            XCTAssertEqual(after(pressed, .continues, skipped: true), .goesOn)
            // The very next account with an API key: as always.
            XCTAssertEqual(after(pressed, .unknownLogin), .goesOn)
        }
        XCTAssertEqual(after(.offer, .asks), .offersAgain)
        XCTAssertEqual(after(.offer, .unknownLogin, skipped: true), .offersAgain)
        // After Exit at the question, the bar's Continue resumes under the same account again.
        XCTAssertEqual(after(.resumeAgain, .asks), .goesOn)
        XCTAssertEqual(after(.resumeAgain, .unknownLogin, skipped: true), .goesOn)
        XCTAssertEqual(after(.underWay, .asks), .leaves)
        XCTAssertEqual(after(.underWay, .unknownLogin, skipped: true), .leaves)
    }

    /// The same with files: a session nobody prompted yet leaves nothing behind.
    func testReadsFromFiles() {
        let reads = ClaudeSessionOwner.Reads(home: home)
        let session = AgentSession(agent: .claude, sessionID: sid, configDir: "\(home)/.claude-a")
        XCTAssertFalse(reads.leavesConversation(session, configDir: "\(home)/.claude-b"))
        XCTAssertTrue(reads.leavesConversation(session, configDir: "\(home)/.claude-c"))
        let unused = AgentSession(agent: .claude, sessionID: "99999999-2222-3333-4444-555555555555", configDir: "\(home)/.claude-a")
        XCTAssertFalse(reads.leavesConversation(unused, configDir: "\(home)/.claude-c"))
        XCTAssertEqual(reads.resume(session, configDir: "\(home)/.claude-b"), .continues)
    }
}

/// An account whose sign-in failed is not picked by switches for 12 hours (#797).
final class ClaudeAccountSignInTests: XCTestCase {
    func testSignInFailureKeepsAnAccountOutOfSwitches() {
        let now = Date()
        var a = ClaudeAccount(name: "a", configDir: "/a"), b = ClaudeAccount(name: "b", configDir: "/b")
        a.signInFailedAt = now.addingTimeInterval(-60)
        XCTAssertTrue(a.signInFailed(at: now))
        // From b, the only other account failed its sign-in: no switch. From a, b.
        XCTAssertNil(ClaudeAccounts.next(after: "b", in: [a, b], now: now, usable: { _ in true }))
        XCTAssertEqual(ClaudeAccounts.next(after: "a", in: [a, b], now: now, usable: { _ in true })?.name, "b")
        XCTAssertEqual(ClaudeAccounts.firstAvailable(in: [a, b], now: now, usable: { _ in true })?.name, "b")
        // Only a failed one left: still chosen (last), not taken for every account limited.
        XCTAssertEqual(ClaudeAccounts.firstAvailable(in: [a], now: now, usable: { _ in true })?.name, "a")
        // After 12 hours it is tried again.
        let later = now.addingTimeInterval(ClaudeAccount.signInFailureKeep)
        XCTAssertFalse(a.signInFailed(at: later))
        XCTAssertEqual(ClaudeAccounts.firstAvailable(in: [a, b], now: later, usable: { _ in true })?.name, "a")
        b.signInFailedAt = nil
        XCTAssertFalse(b.signInFailed(at: now))
    }

    func testOlderFilesDecode() throws {
        let account = try JSONDecoder().decode(ClaudeAccount.self, from: Data(#"{"name":"a","configDir":"/a"}"#.utf8))
        XCTAssertNil(account.signInFailedAt)
    }
}
