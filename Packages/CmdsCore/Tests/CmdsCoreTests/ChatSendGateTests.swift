import XCTest
@testable import CmdsCore

final class ChatSendGateTests: XCTestCase {
    private let rule = String(repeating: "─", count: 40)

    private func screen(_ box: String, above: [String] = ["⏺ Done."]) -> [String] {
        above + ["", rule, box, rule, "  ? for shortcuts"]
    }

    func testIdlePromptIsReady() {
        XCTAssertEqual(ChatSendGate.verdict(rows: screen("❯ ")), .ready)
        XCTAssertEqual(ChatSendGate.verdict(rows: screen("> ")), .ready)
    }

    func testTypedTextBlocksAndAllowsReturnAfterThePaste() {
        let rows = screen("❯ fix the tests")
        XCTAssertEqual(ChatSendGate.verdict(rows: rows), .typed)
        XCTAssertTrue(ChatSendGate.mayPressReturn(rows: rows))
        XCTAssertTrue(ChatSendGate.mayPressReturn(rows: screen("❯ [Pasted text #1 +3 lines]")))
    }

    /// Bash mode (`!`) would run the message as a shell command, memory mode (`#`) would save it.
    func testOtherModesBlock() {
        XCTAssertEqual(ChatSendGate.verdict(rows: screen("! ")), .otherMode)
        XCTAssertEqual(ChatSendGate.verdict(rows: screen("# ")), .otherMode)
        XCTAssertFalse(ChatSendGate.mayPressReturn(rows: screen("! rm -rf build")))
    }

    /// A permission dialog has no input box: neither the paste nor Return may go to it.
    func testQuestionBlocksReturn() {
        let rows = ["⏺ Bash(rm -rf build)", "", "Do you want to proceed?", "❯ 1. Yes",
                    "  2. Yes, and don't ask again", "  3. No, and tell Claude what to do differently (esc)"]
        guard case .question(let question) = ChatSendGate.verdict(rows: rows) else { return XCTFail() }
        XCTAssertEqual(question.options.map(\.number), [1, 2, 3])
        XCTAssertFalse(ChatSendGate.mayPressReturn(rows: rows))
    }

    /// A screen without Claude Code's box (a picker, a full-screen program, a shell, starting up) is not a prompt.
    func testNoBoxIsNotAtPrompt() {
        XCTAssertEqual(ChatSendGate.verdict(rows: ["Resume Session", "  Search…", "  fix login tests · 2h ago"]), .notAtPrompt)
        XCTAssertEqual(ChatSendGate.verdict(rows: ["user@mac /tmp % "]), .notAtPrompt)
        XCTAssertEqual(ChatSendGate.verdict(rows: []), .notAtPrompt)
        XCTAssertFalse(ChatSendGate.mayPressReturn(rows: ["~", "~", "\"/tmp/claude-prompt.md\" 0L"]))
    }
}
