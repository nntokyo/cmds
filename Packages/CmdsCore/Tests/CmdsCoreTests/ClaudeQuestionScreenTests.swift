import XCTest
@testable import CmdsCore

/// Claude Code's AskUserQuestion selector (#838), from screens captured in Claude Code v2.1.351.
final class ClaudeQuestionScreenTests: XCTestCase {
    /// As wide as the terminal: no row is longer.
    static let rule = String(repeating: "─", count: 100)

    static let single = [
        "❯ Use the AskUserQuestion tool once to ask me which color I prefer.",
        "",
        rule,
        "  Ask · 好きな色",
        "",
        "  どの色が好みですか？",
        "",
        "  ❯ 1. Red",
        "       赤",
        "    2. Green",
        "       緑",
        "    3. Blue",
        "       青",
        "    4. Type something else",
        "",
        "  ↑/↓ to navigate · enter to select · esc to cancel",
        "",
    ].joined(separator: "\n")

    static let several = [
        rule,
        "  Ask  Fruits   Size   Submit",
        "",
        "  Which fruits? (どの果物ですか？)",
        "",
        "  ❯ 1. [ ] Apple",
        "           りんご",
        "    2. [ ] Pear",
        "           洋梨",
        "    3. [ ] Plum",
        "    4. [ ] Type something else",
        "",
        "       Next",
        "",
        "  ↑/↓ to navigate · ←/→ to switch · space to toggle · esc to cancel",
    ].joined(separator: "\n")

    func testAHintWrappedInANarrowPaneIsStillTheSelectors() throws {
        let rule = String(repeating: "─", count: 40)
        let screen = [rule, "  Ask · 好きな色", "", "  Which colour would you like for your", "  website?", "", "  ❯ 1. Red", "    2. Green",
                      "    3. Type something else", "", "  ↑/↓ to navigate · enter to select ·", "  esc to cancel"].joined(separator: "\n")
        XCTAssertTrue(ClaudeQuestionScreen.hasSelectorHint(screen))
        let parsed = try XCTUnwrap(ClaudeQuestionScreen.parse(screen, columns: 40))
        XCTAssertEqual(parsed.options.map(\.number), [1, 2, 3])
        // The question as the chat reads it at the terminal's width (a pick compares the two).
        XCTAssertEqual(parsed.question, "Which colour would you like for your website?")
        XCTAssertEqual(parsed.question, AgentPromptOptions.parse(screen, columns: 40)?.question)
        // Wrapped over four rows in a very narrow pane: still the selector's (a digit would be typed into it as text).
        XCTAssertTrue(ClaudeQuestionScreen.hasSelectorHint(["  ❯ 1. Red", "    2. Type something else", "", "  ↑/↓ to navigate",
                                                            "  · enter to", "  select · esc to", "  cancel"].joined(separator: "\n")))
        // A permission prompt's hint is not the selector's.
        XCTAssertFalse(ClaudeQuestionScreen.hasSelectorHint("Do you want to proceed?\n❯ 1. Yes\n  2. No\n\nEsc to cancel · Tab to amend"))
    }

    func testOneQuestion() throws {
        let screen = try XCTUnwrap(ClaudeQuestionScreen.parse(Self.single))
        XCTAssertEqual(screen.heading, "好きな色")
        XCTAssertEqual(screen.options.map(\.number), [1, 2, 3, 4])
        XCTAssertEqual(screen.ownAnswerNumber, 4)
        XCTAssertTrue(screen.isSimpleChoice)
        XCTAssertEqual(screen.cursorKeys(to: 3), "\u{1B}[B\u{1B}[B")
        XCTAssertEqual(screen.cursorKeys(to: 1), "")
        XCTAssertNil(screen.cursorKeys(to: 7))
        XCTAssertEqual(AskDetector.kind(.claude, screen: Self.single), .question)
        // Only Claude Code's selector: another kind's screen stays unknown.
        XCTAssertEqual(AskDetector.kind(.codex, screen: Self.single), .unknown)
    }

    func testSeveralQuestionsAndCheckBoxes() throws {
        let screen = try XCTUnwrap(ClaudeQuestionScreen.parse(Self.several))
        XCTAssertTrue(screen.severalQuestions)
        XCTAssertTrue(screen.multipleChoice)
        XCTAssertFalse(screen.isSimpleChoice)
        XCTAssertEqual(screen.ownAnswerNumber, 4)
    }

    func testOwnAnswerBeingTyped() throws {
        let typing = Self.single
            .replacingOccurrences(of: "  ❯ 1. Red", with: "    1. Red")
            .replacingOccurrences(of: "    4. Type something else", with: "  ❯ 4. 2")
            .replacingOccurrences(of: "enter to select", with: "enter to submit · ctrl+g to edit in VS Code")
        let screen = try XCTUnwrap(ClaudeQuestionScreen.parse(typing))
        XCTAssertTrue(screen.editingOwnAnswer)
        XCTAssertFalse(screen.isSimpleChoice)
    }

    func testNotAQuestion() {
        // A permission prompt below the rule.
        let permission = [Self.rule, " Bash command", "   rm -rf build", " Do you want to proceed?", " ❯ 1. Yes",
                          "   2. Yes, and don't ask again for rm commands", "   3. No", "",
                          " Esc to cancel · Tab to amend"].joined(separator: "\n")
        XCTAssertNil(ClaudeQuestionScreen.parse(permission))
        XCTAssertEqual(AskDetector.kind(.claude, screen: permission), .permission)
        // Permission words inside the selector keep it a permission.
        let disguised = Self.single.replacingOccurrences(of: "    2. Green", with: "    2. Yes, and don't ask again")
        XCTAssertNil(ClaudeQuestionScreen.parse(disguised))
        XCTAssertNotEqual(AskDetector.kind(.claude, screen: disguised), .question)
        // The same rows in a reply above the input box: the last rule is the box's, below them.
        let quoted = Self.single + "\n" + Self.rule + "\n❯ \n" + Self.rule + "\n  ⏵⏵ auto mode on"
        XCTAssertNil(ClaudeQuestionScreen.parse(quoted))
        XCTAssertFalse(ClaudeQuestionScreen.hasSelectorHint(permission))
        XCTAssertTrue(ClaudeQuestionScreen.hasSelectorHint(disguised))
        // No key hint, or no heading.
        XCTAssertNil(ClaudeQuestionScreen.parse(Self.single.replacingOccurrences(of: "esc to cancel", with: "")))
        XCTAssertNil(ClaudeQuestionScreen.parse(Self.single.replacingOccurrences(of: "  Ask · 好きな色", with: "  好きな色")))
        // A short rule (a table in a reply) is not the selector's.
        XCTAssertNil(ClaudeQuestionScreen.parse(Self.single.replacingOccurrences(of: Self.rule, with: "────")
            + "\n" + String(repeating: "x", count: 100)))
    }

    func testBoardQuestionIsPaneText() throws {
        let question = TeamQuestion(try XCTUnwrap(ClaudeQuestionScreen.parse(Self.single)))
        XCTAssertEqual(question.options.count, 4)
        XCTAssertEqual(question.ownAnswer, 4)
        XCTAssertTrue(question.answerable)
        XCTAssertFalse(TeamQuestion(try XCTUnwrap(ClaudeQuestionScreen.parse(Self.several))).answerable)
        var member = TeamMember(pane: "p1", workspace: "w1", workspaceTitle: "w", kind: .claude, state: .asks,
                                since: Date(), ask: .question)
        member.question = question
        XCTAssertNil(member.withoutPaneText.question)
    }

    /// agy 1.6's question selector, as a real pane showed it (#1018): picked with ↑/↓ and Return, the cursor on 1.
    func testAntigravityQuestion() throws {
        let rule = String(repeating: "─", count: 120)
        let screen = ["> Ask me a question with two options.", "? Which color do you choose?", "Question", rule,
                      "Question 1/1: Which color do you choose?", "> 1. Red", "  2. Blue", "  3. Write-in...",
                      "  ↑/↓ Navigate · enter Select · esc Skip",
                      "esc to cancel                                  auto · Gemini 4 Neon · high · ⚑ 1 needs you"]
            .joined(separator: "\n")
        let question = try XCTUnwrap(ClaudeQuestionScreen.parseAntigravity(screen))
        XCTAssertEqual(question.heading, "Question 1/1")
        // The question as the chat (and a phone's pick) names it.
        XCTAssertEqual(question.question, "Question 1/1: Which color do you choose?")
        XCTAssertEqual(question.question, AgentPromptOptions.parse(screen)?.question)
        XCTAssertEqual(question.options.map(\.label), ["Red", "Blue", "Write-in..."])
        XCTAssertEqual(question.ownAnswerNumber, 3)
        XCTAssertTrue(question.isSimpleChoice)
        XCTAssertEqual(question.cursorKeys(to: 2), "\u{1B}[B")
        XCTAssertEqual(question.cursorKeys(to: 1), "")
        // Not Claude Code's selector, and Claude Code's is not agy's.
        XCTAssertNil(ClaudeQuestionScreen.parse(screen))
        XCTAssertNil(ClaudeQuestionScreen.parseAntigravity(screen.replacingOccurrences(of: "enter Select", with: "enter")))
        XCTAssertNil(ClaudeQuestionScreen.parseAntigravity(screen.replacingOccurrences(of: "Question 1/1:", with: "Pick one:")))
        // Several questions.
        XCTAssertEqual(ClaudeQuestionScreen.parseAntigravity(screen.replacingOccurrences(of: "1/1", with: "1/2"))?
            .severalQuestions, true)
    }
}
