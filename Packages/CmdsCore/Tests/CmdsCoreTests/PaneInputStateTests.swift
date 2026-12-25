import XCTest
@testable import CmdsCore

/// The state of a pane's input read off its screen, and what keeps sent text out (#1305).
final class PaneInputStateTests: XCTestCase {
    private let rule = String(repeating: "─", count: 60)
    private let faint = TerminalStyle(attributes: .faint, foreground: nil, background: nil)

    private func claude(_ input: [String]) -> [String] {
        ["⏺ Done.", "", rule] + input + [rule, "  ⏵⏵ bypass permissions on (shift+tab to cycle)"]
    }

    private func runs(_ rows: [String], faintRow: Int, from column: Int) -> [[StyleRun]] {
        rows.indices.map { $0 == faintRow ? [StyleRun(column: column, length: 60, style: faint)] : [] }
    }

    func testClaudeBox() {
        XCTAssertEqual(PaneInputState.read(agent: .claude, rows: claude(["❯ "])), .empty)
        XCTAssertEqual(PaneInputState.read(agent: .claude, rows: claude(["❯ 途中の文"])), .typed)
        XCTAssertEqual(PaneInputState.read(agent: .claude, rows: claude(["❯ x"])), .typed)
        // Another mode: text would run as a shell command.
        XCTAssertEqual(PaneInputState.read(agent: .claude, rows: claude(["! "])), .typed)
    }

    func testAPaleSuggestionIsNotAPersonsText() {
        let rows = claude(["❯ fix the failing test"])
        XCTAssertEqual(PaneInputState.read(agent: .claude, rows: rows, runs: runs(rows, faintRow: 3, from: 2)), .suggestion)
        // Without the styles nobody can tell: the safe side.
        XCTAssertEqual(PaneInputState.read(agent: .claude, rows: rows), .typed)
        let codex = ["output", "", "› Ask Codex to do anything", "", "  model · 90% left"]
        XCTAssertEqual(PaneInputState.read(agent: .codex, rows: codex, runs: runs(codex, faintRow: 2, from: 2)), .suggestion)
    }

    func testQuestionsAndDialogs() {
        let permission = ["Bash command", "", "  rm -r build", "", "Do you want to proceed?", "❯ 1. Yes", "  2. No, and tell Claude what to do differently (esc)"]
        XCTAssertEqual(PaneInputState.read(agent: .claude, rows: permission), .question)
        // Choices without numbers.
        let dialog = [rule, " This run is larger than usual.", "", " Run anyway?", "", " ❯ Yes, run it", "   No, go back", "", " Enter to confirm · Esc to cancel"]
        XCTAssertEqual(PaneInputState.read(agent: .claude, rows: dialog), .dialog)
        XCTAssertEqual(PaneInputState.read(agent: .claude, rows: [" Run anyway?", "", " ❯ Yes, run it", "   No, go back"]), .dialog)
        XCTAssertEqual(PaneInputState.read(agent: .codex, rows: ["Update available", "  Press enter to continue"]), .dialog)
    }

    /// No input box is no proof of a dialog: these took text before, and must still.
    func testAMissingBoxIsNotADialog() {
        for agent in [AgentKind.claude, .codex, .antigravity] {
            for rows in [[], ["Loading"], ["Reviewing the files", "Is it done?", "All 12 tests pass."], ["user@server:~$ "]] {
                XCTAssertEqual(PaneInputState.read(agent: agent, rows: rows), .unknown, "\(agent) \(rows)")
            }
        }
        // A status line with rules of its own hides the box from cmds.
        let status = ["Shall I go on?", "", rule, "❯ yes", rule, "  main", rule, "  ctx 40%", rule]
        XCTAssertEqual(PaneInputState.read(agent: .claude, rows: status), .unknown)
        XCTAssertEqual(PaneInputState.read(agent: .antigravity, rows: ["⢿  Generating...", "esc to cancel"]), .unknown)
    }

    /// `cmds send '1. …'` and then Return: the second one must not take the first for a question.
    func testATypedNumberIsNotAQuestion() {
        XCTAssertEqual(PaneInputState.read(agent: .claude, rows: claude(["❯ 1. テストを直す"])), .typed)
        XCTAssertEqual(PaneInputState.read(agent: .claude, rows: claude(["❯ 1.5 倍にして"])), .typed)
        let codex = ["› 1. fix the test", "", "• Done.", "", "› Ask Codex to do anything", "", "  model · 90% left"]
        XCTAssertEqual(PaneInputState.read(agent: .codex, rows: codex, runs: runs(codex, faintRow: 4, from: 2)), .suggestion)
    }

    /// A numbered list that was sent, or is being written, above or in the input.
    func testANumberedListIsNotAMenuWhileTheInputShows() {
        let sent = ["❯ 1. ログを直す", "  2. テストを流す", "", "✻ Thinking… (esc to interrupt)", rule, "❯ ", rule, "  ⏵⏵ bypass permissions on"]
        XCTAssertEqual(PaneInputState.read(agent: .claude, rows: sent), .empty)
        XCTAssertEqual(PaneInputState.read(agent: .claude, rows: claude(["❯ 1. ログを直す", "  2. テストを流す"])), .typed)
        let codex = ["› 1. a", "  2. b", "", "• Done.", "", "› Ask Codex to do anything", "", "  model · 90% left"]
        XCTAssertEqual(PaneInputState.read(agent: .codex, rows: codex, runs: runs(codex, faintRow: 5, from: 2)), .suggestion)
        // The same between rules, with a menu's keys below: a choice.
        let menu = [rule, "❯ 1. Red", "  2. Blue", rule, "  Enter to select · ↑/↓ to navigate · Esc to cancel"]
        XCTAssertEqual(PaneInputState.read(agent: .claude, rows: menu), .question)
        let approval = ["Allow command?", "", "› 1. Yes, proceed", "  2. No", "", "  Press enter to confirm or esc to cancel"]
        XCTAssertEqual(PaneInputState.read(agent: .codex, rows: approval), .question)
        XCTAssertEqual(PaneInputState.read(agent: .codex, rows: ["Pick skills", "› [x] one", "  [ ] two", "  enter to select"]), .dialog)
    }

    /// Rules in a command's output above a real question look like an input box.
    func testABoxInOutputHidesNoQuestion() {
        let short = "     " + String(repeating: "─", count: 16)
        let ask = [" Bash command", "", "   rm -r build", "", " Do you want to proceed?", " ❯ 1. Yes", "   2. No"]
        let run = [" This run is larger than usual.", "", " Run anyway?", "", " ❯ Yes, run it", "   No, go back"]
        for row in ["     > app@1.0 check", "     > 1. Install", "     # Title", "     ❯ claude", "❯ "] {
            let output = ["  ⎿  Summary", short, row, rule]
            XCTAssertEqual(PaneInputState.read(agent: .claude, rows: output + ask), .question, row)
            XCTAssertEqual(PaneInputState.read(agent: .claude, rows: output + run + ["", " Enter to confirm · Esc to cancel"]), .dialog, row)
        }
        // A status line of the person's own below the real box.
        XCTAssertEqual(PaneInputState.read(agent: .claude, rows: ["⏺ Done.", rule, "❯ ", rule, "  › 1.2M tokens · Opus"]), .empty)
    }

    func testAntigravityAsksAboutTheFolder() {
        let trust = ["Do you trust the contents of this project?", "", "> Yes, I trust this folder", "  No, exit", "", "  ↑/↓ Navigate · enter Confirm"]
        XCTAssertEqual(PaneInputState.read(agent: .antigravity, rows: trust), .dialog)
        XCTAssertEqual(PaneInputState.read(agent: .antigravity, rows: trust.dropLast(2)), .dialog)
    }

    /// Codex's own output that names a key is no menu; a note typed below a question's options does not hide it.
    func testCodexKeysAreReadBelowItsInputOnly() {
        let output = ["• Run it and press Enter to continue.", "", "› Ask Codex to do anything", "", "  model · 90% left"]
        XCTAssertEqual(PaneInputState.read(agent: .codex, rows: output, runs: runs(output, faintRow: 2, from: 2)), .suggestion)
        let note = ["Which one?", "  1. Red", "  2. Blue", "", "› Add notes", "", "  enter to submit answer"]
        XCTAssertEqual(PaneInputState.read(agent: .codex, rows: note), .dialog)
    }

    func testKeysNamedOverTwoRows() {
        XCTAssertEqual(PaneInputState.read(agent: .claude, rows: ["Trust it", "  No", "  Yes", "Enter to con", "firm"]), .dialog)
    }

    /// The agent on the server was killed: its box is still drawn above the server's prompt.
    func testAnOldBoxOnAServerIsNoInput() {
        let box = claude(["❯ "])
        XCTAssertEqual(PaneInputState.readRemote(rows: box + ["user@server:~$ rm -rf ./old"]), .unknown)
        XCTAssertTrue(PaneInputState.boxIsStale(box + ["user@server:~$ "]))
        XCTAssertTrue(PaneInputState.boxIsStale(box + [" user@server  ~ \u{E0B0} "]))
        XCTAssertFalse(PaneInputState.boxIsStale(box + ["", "  ctx 40%"]))
        XCTAssertFalse(PaneInputState.boxIsStale(box + ["  Opus  main \u{E0B0}"]))
    }

    func testAnAgentNeverAnswersForThePerson() {
        let may = { PaneSendGate.mayAnswer(asked: $0, byAgent: $1, opener: $2, text: $3) }
        XCTAssertTrue(may(true, false, false, "1"))
        XCTAssertFalse(may(true, true, true, "1"))
        XCTAssertFalse(may(false, false, false, "\u{3}"))
        XCTAssertTrue(may(false, true, true, "\u{3}"))
        XCTAssertFalse(may(false, true, true, "y"))
    }

    /// The person went to another app in the middle of a conversion.
    func testAConversionLeftForAWhile() {
        let converting = { PaneSendGate.isConverting(holdsText: $0, hasKeyboard: $1, keyAge: $2) }
        XCTAssertTrue(converting(true, true, nil))
        XCTAssertTrue(converting(true, false, 60))
        XCTAssertFalse(converting(true, false, 601))
        XCTAssertFalse(converting(true, false, nil))
        XCTAssertFalse(converting(false, true, 1))
    }

    func testOnlyCtrlCOrEscAloneStops() {
        XCTAssertTrue(PaneSendGate.onlyStops("\u{3}") && PaneSendGate.onlyStops("\u{1b}"))
        for text in ["", "\n", "\u{3}\n", "\u{1b}[B", "y"] { XCTAssertFalse(PaneSendGate.onlyStops(text), text.debugDescription) }
    }

    func testShells() {
        XCTAssertEqual(PaneInputState.read(agent: nil, rows: ["~ %"], atEmptyPrompt: true), .empty)
        XCTAssertEqual(PaneInputState.read(agent: nil, rows: ["~ % git sta"], atEmptyPrompt: false), .typed)
        XCTAssertEqual(PaneInputState.read(agent: nil, rows: ["1. one", "2. two"]), .unknown)
    }

    /// Claude Code behind a plain `ssh`: its box is read; whatever else is on screen is not guessed at.
    func testAnAgentOnAServer() {
        XCTAssertEqual(PaneInputState.readRemote(rows: claude(["❯ "])), .empty)
        XCTAssertEqual(PaneInputState.readRemote(rows: claude(["❯ 途中"])), .typed)
        XCTAssertEqual(PaneInputState.readRemote(rows: ["user@server:~$ "]), .unknown)
        XCTAssertEqual(PaneInputState.readRemote(rows: ["Pick one:", "> 1. Red", "  2. Blue"]), .unknown)
        XCTAssertEqual(PaneInputState.readRemote(rows: []), .unknown)
    }

    /// Scripts read the word in brackets, and `cmds send` its exit code from the start of the message.
    func testRefusalsNameTheirReason() {
        XCTAssertEqual(PaneSendGate.Refusal.allCases.map(\.rawValue), ["converting", "person-typing", "question", "dialog", "not-empty", "unknown", "late"])
        for refusal in PaneSendGate.Refusal.allCases {
            XCTAssertTrue(refusal.message.hasPrefix("not typed (\(refusal.rawValue)): "), refusal.message)
        }
    }

    private func refusal(_ state: PaneInputState, composing: Bool = false, typing: Bool = false, ifEmpty: Bool = false,
                         answer: Bool = false) -> PaneSendGate.Refusal? {
        PaneSendGate.refusal(state: state, composing: composing, personTyping: typing, ifEmpty: ifEmpty, answer: answer)
    }

    /// `cmds send` keeps working as before where it does no harm: into an empty box, a shell, a running program, and in parts.
    func testPlainSendIsRefusedOnlyWhereItDoesHarm() {
        for state in [PaneInputState.empty, .suggestion, .typed, .unknown] {
            XCTAssertNil(refusal(state), state.rawValue)
            XCTAssertNil(refusal(state, typing: true), state.rawValue)
        }
        XCTAssertEqual(refusal(.question), .question)
        XCTAssertEqual(refusal(.dialog), .dialog)
        for state in PaneInputState.allCases { XCTAssertEqual(refusal(state, composing: true, answer: true), .composing, state.rawValue) }
    }

    func testAnswer() {
        XCTAssertNil(refusal(.question, answer: true))
        XCTAssertNil(refusal(.dialog, answer: true))
    }

    func testIfEmptyTakesOnlyAnEmptyBoxNobodyTypesIn() {
        XCTAssertNil(refusal(.empty, ifEmpty: true))
        XCTAssertNil(refusal(.suggestion, ifEmpty: true))
        XCTAssertEqual(refusal(.typed, ifEmpty: true), .notEmpty)
        XCTAssertEqual(refusal(.unknown, ifEmpty: true), .unreadable)
        XCTAssertEqual(refusal(.question, ifEmpty: true), .question)
        XCTAssertEqual(refusal(.question, ifEmpty: true, answer: true), .notEmpty)
        XCTAssertEqual(refusal(.empty, typing: true, ifEmpty: true), .personTyping)
    }
}
