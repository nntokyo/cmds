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
