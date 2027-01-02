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

    // MARK: Codex (no rules: its input is the `›` row near the bottom)

    private func codex(_ input: String, below: [String] = ["", "  ⏎ send   ⌃J newline   ⌃T transcript"]) -> [String] {
        ["• Done.", "", "› earlier message", "", "• Fixed the tests.", ""] + [input] + below
    }

    func testCodexPromptAndTypedText() {
        XCTAssertEqual(ChatSendGate.verdict(rows: codex("› "), agent: .codex), .ready)
        XCTAssertEqual(ChatSendGate.verdict(rows: codex("› run it"), agent: .codex), .typed)
        // Claude Code's rules on screen are not Codex's prompt; Codex's screen is not Claude Code's.
        XCTAssertEqual(ChatSendGate.verdict(rows: screen("❯ "), agent: .codex), .notAtPrompt)
        XCTAssertEqual(ChatSendGate.verdict(rows: codex("› "), agent: .claude), .notAtPrompt)
        // A shell, or Codex with something else at the bottom.
        XCTAssertEqual(ChatSendGate.verdict(rows: ["% ls", "a b", "% "], agent: .codex), .notAtPrompt)
    }

    func testCodexApprovalIsAQuestion() {
        let rows = ["Would you like to run the following command?", "", "  $ git push origin main", "",
                    "› 1. Yes, proceed (y)", "  2. Yes, and don't ask again for this command (a)",
                    "  3. No, and tell Codex what to do differently (esc)", "", "  Press enter to confirm or esc to cancel"]
        guard case .question(let question) = ChatSendGate.verdict(rows: rows, agent: .codex) else { return XCTFail() }
        XCTAssertEqual(question.options.map(\.number), [1, 2, 3])
        XCTAssertFalse(ChatSendGate.mayPressReturn(rows: rows, agent: .codex, message: "1. Yes, proceed"))
    }

    /// Return only when Codex's input row starts with the message: its history's `›` rows look the same.
    func testCodexReturnNeedsTheMessageInItsInput() {
        XCTAssertTrue(ChatSendGate.mayPressReturn(rows: codex("› fix the failing tests please"), agent: .codex,
                                                  message: "fix the failing tests please"))
        XCTAssertFalse(ChatSendGate.mayPressReturn(rows: codex("› something else"), agent: .codex, message: "fix it"))
        XCTAssertFalse(ChatSendGate.mayPressReturn(rows: codex("› "), agent: .codex, message: "fix it"))
        XCTAssertTrue(ChatSendGate.mayPressReturn(rows: codex("› [Pasted Content 1520 chars]"), agent: .codex,
                                                  message: String(repeating: "x", count: 1520)))
        // A message of many lines: the input row is further up than the usual window.
        let lines = (1...12).map { "line \($0)" }
        let rows = ["• Done.", "", "› line 1"] + lines.dropFirst().map { "  " + $0 } + ["", "  ⏎ send"]
        XCTAssertEqual(ChatSendGate.verdict(rows: rows, agent: .codex), .notAtPrompt)
        XCTAssertTrue(ChatSendGate.mayPressReturn(rows: rows, agent: .codex, message: lines.joined(separator: "\n")))
    }

    /// One long line wraps onto many rows of a narrow pane: the input row is looked for that far up.
    func testCodexLongLineWrapsOntoMoreRows() {
        let message = String(repeating: "word ", count: 120).trimmingCharacters(in: .whitespaces)
        let wrapped = stride(from: 0, to: message.count, by: 78).map { start -> String in
            let from = message.index(message.startIndex, offsetBy: start)
            return String(message[from..<(message.index(from, offsetBy: 78, limitedBy: message.endIndex) ?? message.endIndex)])
        }
        let rows = ["• Done.", "", "› " + wrapped[0]] + wrapped.dropFirst().map { "  " + $0 } + ["", "  ⏎ send"]
        XCTAssertFalse(ChatSendGate.mayPressReturn(rows: rows, agent: .codex, message: message))
        XCTAssertTrue(ChatSendGate.mayPressReturn(rows: rows, agent: .codex, message: message, columns: 80))
        XCTAssertEqual(ChatSendGate.screenRows(of: "ab\n" + String(repeating: "x", count: 100), columns: 40), 4)
    }

    /// A longer message in a narrow pane: Claude Code scrolls its input and notes it in the rule above.
    func testScrolledInputBoxIsStillTheBox() {
        let rows = ["⏺ Done.", "", "─── ↑ 1 more ──────────────────────────────", "  というファイルを作り、中身を ok",
                    "  の1行だけにしてください。", rule, "  ⏸ manual mode on"]
        XCTAssertEqual(ChatSendGate.verdict(rows: rows), .typed)
        XCTAssertTrue(ChatSendGate.mayPressReturn(rows: rows, message: "このフォルダに hello2.txt…"))
        // The mark is not on screen: a message that could have switched the mode is not sent.
        XCTAssertFalse(ChatSendGate.mayPressReturn(rows: rows, message: "! rm -rf build"))
        // Without the note, a box whose first row has no mark is not Claude Code's input.
        XCTAssertEqual(ChatSendGate.verdict(rows: rows.enumerated().map { $0.offset == 2 ? rule : $0.element }), .notAtPrompt)
        // Hidden text above blank rows: still typed for anything that types into the agent (schedules, idle delivery).
        XCTAssertEqual(AgentInputBox.state(rows: ["─── ↑ 2 more ────────────────", "  ", rule]), .typed)
        // A row of other text with arrows is not a rule.
        XCTAssertFalse(AgentInputBox.isRule("── ↑ 1 more ── and some words ──────────"))
    }

    /// agy (Antigravity CLI 1.5): a `>` row between two rules, its hints below; "esc to cancel" while it works.
    func testAntigravityScreens() {
        let agyRule = String(repeating: "─", count: 60)
        let idle = ["> 1+1は？", "  2", agyRule, "> ", agyRule, "? for shortcuts                     auto · Gemini 4 Neon · high"]
        XCTAssertEqual(ChatSendGate.verdict(rows: idle, agent: .antigravity), .ready)
        XCTAssertFalse(ChatSendGate.antigravityWorking(rows: idle))
        let typed = ["  2", agyRule, "> hello", agyRule, "? for shortcuts"]
        XCTAssertEqual(ChatSendGate.verdict(rows: typed, agent: .antigravity), .typed)
        XCTAssertTrue(ChatSendGate.mayPressReturn(rows: typed, agent: .antigravity, message: "hello"))
        let working = ["> 1+1は？", "⢿  Generating...", agyRule, ">", agyRule, "esc to cancel                 auto", "", ""]
        XCTAssertTrue(ChatSendGate.antigravityWorking(rows: working))
        XCTAssertEqual(ChatSendGate.verdict(rows: working, agent: .antigravity), .ready)
        // Return only for its own input holding the message: not while it works, not for a dialog's `>` row.
        let typedWorking = ["⢿  Generating...", agyRule, "> hello", agyRule, "esc to cancel"]
        XCTAssertFalse(ChatSendGate.mayPressReturn(rows: typedWorking, agent: .antigravity, message: "hello"))
        let dialog = ["Allow command `rm x`?", agyRule, "> Allow once", agyRule, "? for shortcuts"]
        XCTAssertFalse(ChatSendGate.mayPressReturn(rows: dialog, agent: .antigravity, message: "hello"))
        // Its folder-trust question (no numbers, no rules) is not its prompt.
        let trust = ["Do you trust the contents of this project?", "", "> Yes, I trust this folder", "  No, exit", "",
                     "  ↑/↓ Navigate · enter Confirm"]
        XCTAssertEqual(ChatSendGate.verdict(rows: trust, agent: .antigravity), .notAtPrompt)
    }

    /// agy 1.6's question tool (captured in a real agy pane): numbered options under "Question 1/1", its last line
    /// still "esc to cancel" (it works until answered). The chat reads the question and its options (#593).
    func testAntigravityQuestion() {
        let agyRule = String(repeating: "─", count: 60)
        let rows = ["? Which color do you choose?", "Question", agyRule, "Question 1/1: Which color do you choose?",
                    "> 1. Red", "  2. Blue", "  3. Write-in...", "  ↑/↓ Navigate · enter Select · esc Skip",
                    "esc to cancel                                  auto · Gemini 4 Neon · high · ⚑ 1 needs you · alt+[ agents"]
        guard case .question(let question) = ChatSendGate.verdict(rows: rows, agent: .antigravity) else {
            return XCTFail("agy's question is not read as one: \(ChatSendGate.verdict(rows: rows, agent: .antigravity))")
        }
        XCTAssertEqual(question.options.map(\.label), ["Red", "Blue", "Write-in..."])
        XCTAssertTrue(ChatSendGate.antigravityWorking(rows: rows))
        XCTAssertFalse(ChatSendGate.mayPressReturn(rows: rows, agent: .antigravity, message: "Red"))
    }

    /// agy 1.6 shows a long message's last rows under "↑ 4 more lines" (#841): Return when they end the message.
    func testAntigravityLongMessage() {
        let agyRule = String(repeating: "─", count: 60)
        let message = "Read the notes and reply.\n" + (0..<6).map { "Note \($0): filler text long enough to wrap." }.joined(separator: "\n")
        let long = [agyRule, "> ↑ 3 more lines", "  Note 3: filler text long enough to", "  wrap.",
                    "  Note 4: filler text long enough to wrap.", "  Note 5: filler text long enough to", "  wrap.",
                    agyRule, "                         auto · Gemini 4 Neon · high"]
        XCTAssertEqual(ChatSendGate.verdict(rows: long, agent: .antigravity), .typed)
        XCTAssertTrue(ChatSendGate.mayPressReturn(rows: long, agent: .antigravity, message: message))
        // Other text in the box (a person's, or another message): not sent.
        XCTAssertFalse(ChatSendGate.mayPressReturn(rows: long, agent: .antigravity, message: "Another message\nNote 5: other"))
        var edited = long
        edited[6] = "  wrap. and more"
        XCTAssertFalse(ChatSendGate.mayPressReturn(rows: edited, agent: .antigravity, message: message))
    }

    /// A numbered list is a message, not a question (#593): Codex's questions name their keys below.
    func testCodexNumberedMessageIsSentAndIsNoQuestion() {
        let typed = ["• Done.", "", "› 1. fix the first", "  2. fix the second", "", "  gpt-5 default · ~/project"]
        XCTAssertEqual(ChatSendGate.verdict(rows: typed, agent: .codex), .typed)
        XCTAssertTrue(ChatSendGate.mayPressReturn(rows: typed, agent: .codex, message: "1. fix the first\n2. fix the second"))
        let sent = ["› 1. fix the first", "  2. fix the second", "", "• Working (3s • esc to interrupt)", "", "› ", "", "  gpt-5 default · ~/project"]
        XCTAssertEqual(ChatSendGate.verdict(rows: sent, agent: .codex), .ready)
    }

    /// A question without options: its field looks like the input, its keys stand below it (#593).
    func testCodexFieldForAnAnswerIsNotItsInput() {
        let rows = ["  Question 1/2 (2 unanswered)", "  What is the name?", "", "› Type your answer (optional)", "",
                    "  enter to submit answer | esc to interrupt"]
        XCTAssertEqual(ChatSendGate.verdict(rows: rows, agent: .codex), .notAtPrompt)
        XCTAssertFalse(ChatSendGate.mayPressReturn(rows: rows, agent: .codex, message: "Type your answer"))
    }

    func testCodexShellCommandIsNotSent() {
        XCTAssertFalse(ChatSendGate.mayPressReturn(rows: codex("› !ls"), agent: .codex, message: "!ls"))
        XCTAssertFalse(ChatSendGate.mayPressReturn(rows: codex("›  !ls"), agent: .codex, message: " !ls"))
        // In shell mode already (`!` typed in the CLI), with the same words sent before: they would run as a command.
        let shell = ["› make", "", "• Done.", "", "! make", "", "  gpt-5 default · ~/project      Shell mode"]
        XCTAssertEqual(ChatSendGate.verdict(rows: shell, agent: .codex), .typed)
        let empty = ["› make", "", "• Done.", "", "!", "", "  gpt-5 default · ~/project      Shell mode"]
        XCTAssertEqual(ChatSendGate.verdict(rows: empty, agent: .codex), .typed)
        XCTAssertFalse(ChatSendGate.mayPressReturn(rows: shell, agent: .codex, message: "make"))
    }
}
