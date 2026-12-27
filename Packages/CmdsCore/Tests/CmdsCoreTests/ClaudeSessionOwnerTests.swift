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

    /// Whether a resume would stop at the account question; files are read once for all accounts and panes (#1385).
    func testReadsAskOncePerFile() {
        var read: [String] = []
        let logins = ["/a": "owner-a", "/b": "owner-b"]
        let reads = ClaudeSessionOwner.Reads(owner: { read.append($0); return $0 == "/t1" ? "owner-a" : nil },
                                             login: { read.append($0); return logins[$0] })
        for _ in 0..<2 {
            XCTAssertFalse(reads.asks(transcript: "/t1", configDir: "/a"))
            XCTAssertTrue(reads.asks(transcript: "/t1", configDir: "/b"))
            XCTAssertFalse(reads.asks(transcript: "/t1", configDir: "/signed-out"))
            XCTAssertFalse(reads.asks(transcript: "/no-owner", configDir: "/b"))
        }
        XCTAssertEqual(read, ["/t1", "/a", "/b", "/signed-out", "/no-owner"])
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
