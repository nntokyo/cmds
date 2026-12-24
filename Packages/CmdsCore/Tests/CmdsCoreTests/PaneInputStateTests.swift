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
        XCTAssertEqual(PaneInputState.read(agent: .codex, rows: ["Loading"]), .unknown)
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
        XCTAssertEqual(PaneSendGate.Refusal.allCases.map(\.rawValue), ["converting", "person-typing", "question", "dialog", "not-empty", "unknown"])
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
