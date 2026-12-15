import XCTest
@testable import CmdsCore

/// The login a session belongs to, and the account to resume it under (#790).
final class ClaudeSessionOwnerTests: XCTestCase {
    private var home = ""

    override func setUpWithError() throws {
        home = NSTemporaryDirectory() + "owner-\(UUID().uuidString)"
        for (dir, id) in [(".claude-a", "owner-a"), (".claude-b", "owner-b")] {
            try FileManager.default.createDirectory(atPath: "\(home)/\(dir)", withIntermediateDirectories: true)
            try Data(#"{"oauthAccount":{"accountUuid":"\#(id)"}}"#.utf8).write(to: URL(fileURLWithPath: "\(home)/\(dir)/.claude.json"))
        }
        try Data(#"{"oauthAccount":{"accountUuid":"owner-default"}}"#.utf8).write(to: URL(fileURLWithPath: "\(home)/.claude.json"))
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(atPath: home) }

    func testOwnerFromTheTranscript() {
        let transcript = Data(("""
            {"type":"session-owner","accountUuid":"owner-a","sessionId":"s"}
            {"type":"user","message":"mentions \\"type\\":\\"session-owner\\" in text"}
            {"type":"assistant"}
            """).utf8)
        XCTAssertEqual(ClaudeSessionOwner.owner(transcript: transcript), "owner-a")
        XCTAssertNil(ClaudeSessionOwner.owner(transcript: Data(#"{"type":"user"}"#.utf8)))
    }

    func testOwnerFromTheStartOfALongFile() throws {
        let path = "\(home)/t.jsonl"
        var text = #"{"type":"session-owner","accountUuid":"owner-b"}"# + "\n"
        text += String(repeating: #"{"type":"assistant","x":"0123456789"}"# + "\n", count: 400)
        try Data(text.utf8).write(to: URL(fileURLWithPath: path))
        XCTAssertEqual(ClaudeSessionOwner.owner(transcriptAt: path, window: 1024), "owner-b")
    }

    func testAccountToResume() {
        let accounts = [ClaudeAccount(name: "a", configDir: "\(home)/.claude-a"), ClaudeAccount(name: "b", configDir: "\(home)/.claude-b")]
        // Saved under b, owned by a: back to a.
        XCTAssertEqual(ClaudeSessionOwner.accountToResume(owner: "owner-a", current: "\(home)/.claude-b", accounts: accounts, home: home)?.name, "a")
        // Already under the owner's login: kept.
        XCTAssertNil(ClaudeSessionOwner.accountToResume(owner: "owner-a", current: "\(home)/.claude-a", accounts: accounts, home: home))
        // No account signed in as the owner: kept.
        XCTAssertNil(ClaudeSessionOwner.accountToResume(owner: "owner-x", current: "\(home)/.claude-a", accounts: accounts, home: home))
        // The default config directory (a plain claude) reads ~/.claude.json.
        XCTAssertNil(ClaudeSessionOwner.accountToResume(owner: "owner-default", current: nil, accounts: accounts, home: home))
        XCTAssertEqual(ClaudeSessionOwner.accountToResume(owner: "owner-b", current: nil, accounts: accounts, home: home)?.name, "b")
    }
}
