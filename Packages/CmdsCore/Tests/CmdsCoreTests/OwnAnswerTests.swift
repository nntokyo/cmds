import XCTest
@testable import CmdsCore

/// An answer in one's own words to an agent's question (#838, #1282).
final class OwnAnswerTests: XCTestCase {
    func testWhatCanBeTyped() {
        XCTAssertNil(OwnAnswer.problem("teal, or 青緑"))
        XCTAssertNil(OwnAnswer.problem(String(repeating: "x", count: OwnAnswer.limit)))
        XCTAssertEqual(OwnAnswer.problem("  "), .empty)
        XCTAssertEqual(OwnAnswer.problem(String(repeating: "x", count: OwnAnswer.limit + 1)), .tooLong)
        XCTAssertEqual(OwnAnswer.problem("a\nb"), .control)
        XCTAssertEqual(OwnAnswer.problem("a\u{1B}[B"), .control)
        XCTAssertEqual(OwnAnswer.problem("a\\ "), .backslash)
        // Echoed on screen these would read as a permission prompt or a multiple choice.
        XCTAssertEqual(OwnAnswer.problem("Yes, and don't ask  again"), .misread)
        XCTAssertEqual(OwnAnswer.problem("[ ] blue"), .misread)
        XCTAssertNil(OwnAnswer.problem("yes, and add tests"))
    }

    /// The longest answer, in Japanese in a narrow pane, is read back whole; without typing the rows stay limited.
    func testALongAnswerIsReadBack() throws {
        let columns = 60, text = String(repeating: "長い回答", count: OwnAnswer.limit / 4)
        var rows: [String] = [], rest = Substring(text)
        while !rest.isEmpty { rows.append(String(rest.prefix(25))); rest = rest.dropFirst(25) }
        XCTAssertGreaterThan(rows.count, 15)
        func screen(_ hint: String) -> String {
            ([String(repeating: "─", count: columns), "  Ask · Color", "", "  Which color?", "", "    1. Red", "  ❯ 2. " + rows[0]]
                + rows.dropFirst().map { "       " + $0 } + ["", "  ↑/↓ to navigate · \(hint) · esc to cancel"]).joined(separator: "\n")
        }
        let typed = try XCTUnwrap(ClaudeQuestionScreen.parse(screen("enter to submit"), columns: columns))
        XCTAssertEqual(typed.options.last?.label.filter { !$0.isWhitespace }, text)
        XCTAssertTrue(typed.editingOwnAnswer)
        XCTAssertEqual(typed.question, "Which color?")
        XCTAssertNil(ClaudeQuestionScreen.parse(screen("enter to select"), columns: columns))
    }

    func testOnlyASimpleQuestionTakesOne() throws {
        let single = try XCTUnwrap(OwnAnswer.question(onScreen: ClaudeQuestionScreenTests.single, columns: 100))
        XCTAssertEqual(single.number, 4)
        XCTAssertEqual(single.question, AgentPromptOptions.parse(ClaudeQuestionScreenTests.single, columns: 100)?.question,
                       "named as the chat names it")
        // The cursor already on it, nothing typed.
        let on = ClaudeQuestionScreenTests.single.replacingOccurrences(of: "  ❯ 1. Red", with: "    1. Red")
            .replacingOccurrences(of: "    4. Type", with: "  ❯ 4. Type").replacingOccurrences(of: "enter to select", with: "enter to submit")
        XCTAssertEqual(OwnAnswer.question(onScreen: on, columns: 100)?.number, 4)
        // Text typed there by somebody: not to be added to.
        XCTAssertNil(OwnAnswer.question(onScreen: on.replacingOccurrences(of: "Type something else", with: "blue"), columns: 100))
        XCTAssertNil(OwnAnswer.question(onScreen: ClaudeQuestionScreenTests.several, columns: 100), "several questions")
        XCTAssertNil(OwnAnswer.question(onScreen: "Do you want to proceed?\n❯ 1. Yes\n  2. No\n\nEsc to cancel · Tab to amend", columns: 100))
        XCTAssertNil(OwnAnswer.question(onScreen: "", columns: 100))
    }
}
