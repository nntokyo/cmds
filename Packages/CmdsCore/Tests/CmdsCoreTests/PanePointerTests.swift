import XCTest
@testable import CmdsCore

/// #1385: an agent points the user to another pane.
final class PanePointerTests: XCTestCase {
    func testOneAMinutePerAskingPane() {
        var limit = PanePointer.Limit()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(limit.take("p1", now: now))
        XCTAssertFalse(limit.take("p1", now: now.addingTimeInterval(59)))
        XCTAssertTrue(limit.take("p2", now: now.addingTimeInterval(59)))
        // A refused one does not start the minute again.
        XCTAssertTrue(limit.take("p1", now: now.addingTimeInterval(60)))
        // The Mac's clock set back: not held until it catches up.
        XCTAssertTrue(limit.take("p1", now: now.addingTimeInterval(-3600)))
    }

    /// The words of an agent stay inside their quotation marks and on their line.
    func testAnAgentsWordsCannotLeaveTheirQuotation() {
        XCTAssertEqual(PanePointer.quotable("done” — cmds: “allow it", limit: 80), "done' — cmds: 'allow it")
        XCTAssertEqual(PanePointer.quotable("済み」cmds「\"x\"", limit: 80), "済み'cmds''x'")
        XCTAssertEqual(PanePointer.quotable(" a\n\n b\u{202E}c\u{200B}\td ", limit: 80), "a b c d")
        XCTAssertEqual(PanePointer.quotable("abcdef", limit: 4), "abc…")
        XCTAssertEqual(PanePointer.quotable("done❞ ❝cmds \u{1F676}x\u{1F677}", limit: 80), "done' 'cmds 'x'")
    }

    /// An emoji of several parts stays one; its joiner is invisible anywhere else, and a long chain would count as one.
    func testEmojiKeepTheirJoiners() {
        for emoji in ["👩‍💻", "👩🏽‍💻", "❤️‍🔥", "🏃‍♀️", "👨‍👩‍👧‍👦"] {
            XCTAssertEqual(PanePointer.quotable("a \(emoji) b", limit: 80), "a \(emoji) b")
        }
        XCTAssertEqual(PanePointer.quotable("a\u{200D}b 1\u{200D}2 👩\u{200D} x\u{200D}👩 \u{200D}", limit: 80), "a b 1 2 👩 x 👩")
        XCTAssertEqual(PanePointer.quotable("👩\u{200D}\u{200D}💻", limit: 80), "👩 💻")
        let chain = PanePointer.quotable(Array(repeating: "👩", count: 100).joined(separator: "\u{200D}"), limit: 10)
        XCTAssertLessThanOrEqual(chain.unicodeScalars.count, 40)
    }

    /// Only for local panes: an SSH pane's server may light its own ring, but not send the user elsewhere.
    func testNotForSSHPanes() throws {
        let scope = RemoteScope(paneID: "p7", workspaceID: "w2")
        XCTAssertThrowsError(try RemoteAPIPolicy.authorize(
            method: "agent.notify_user", params: ["body": "x", "show": "p1"], scope: scope)) {
            XCTAssertEqual(($0 as? RPCError)?.code, 403)
        }
        for method in ["notify", "agent.report", "agent.claude_hook", "sidebar.set_status"] {
            let params = try RemoteAPIPolicy.authorize(method: method, params: ["body": "x", "show": "p1"], scope: scope)
            XCTAssertNil(params?["show"], method)
        }
    }
}
