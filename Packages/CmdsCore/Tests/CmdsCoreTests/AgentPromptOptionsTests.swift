import XCTest
@testable import CmdsCore

/// Choice menus that agents draw at the bottom of the screen, as the menu bar's reply panel reads them (#213).
final class AgentPromptOptionsTests: XCTestCase {
    private func parse(_ lines: [String]) -> AgentPromptOptions? {
        AgentPromptOptions.parse(lines.joined(separator: "\n"))
    }

    private func labels(_ menu: AgentPromptOptions?) -> [String] { menu?.options.map(\.label) ?? [] }

    func testClaudeCodePermissionPromptInABox() {
        let menu = parse([
            "⏺ Bash(rm -rf build)",
            "",
            "╭──────────────────────────────────────────────────────────────╮",
            "│ Bash command                                                 │",
            "│                                                              │",
            "│   rm -rf build                                               │",
            "│   Remove the build folder                                    │",
            "│                                                              │",
            "│ Do you want to proceed?                                      │",
            "│ ❯ 1. Yes                                                     │",
            "│   2. Yes, and don't ask again for rm commands in /tmp/x     │",
            "│   3. No, and tell Claude what to do differently (esc)        │",
            "╰──────────────────────────────────────────────────────────────╯",
            "",
            "",
        ])
        XCTAssertEqual(menu?.question, "Do you want to proceed?")
        XCTAssertEqual(labels(menu), ["Yes", "Yes, and don't ask again for rm commands in /tmp/x",
                                      "No, and tell Claude what to do differently (esc)"])
        XCTAssertEqual(menu?.options.map(\.number), [1, 2, 3])
        XCTAssertEqual(menu?.options.map(\.selected), [true, false, false])
        // #1028: what is approved, as the dialog shows it above the question.
        XCTAssertEqual(menu?.details, "Bash command\n\n  rm -rf build\n  Remove the build folder")
    }

    func testDetailsOfTodaysClaudeCodeDialog() {
        // Claude Code 2.x: a rule on top, the tool and its description, the command between dashed rules.
        let dashes = String(repeating: "╌", count: 60)
        let menu = parse([
            "⏺ Bash(printf 'a\\nb\\n' > notes.txt && wc -l notes.txt)",
            String(repeating: "─", count: 60),
            " Bash command",
            " Write two lines to notes.txt and count lines",
            "",
            dashes,
            " printf 'a\\nb\\n' > notes.txt && wc -l notes.txt",
            dashes,
            "",
            " Do you want to proceed?",
            " ❯ 1. Yes",
            "   2. Yes, and always allow access to proj from this project",
            "   3. No",
            "",
            " tab to amend · esc to cancel",
        ])
        XCTAssertEqual(menu?.question, "Do you want to proceed?")
        XCTAssertEqual(menu?.details, "Bash command\nWrite two lines to notes.txt and count lines\n\n"
                       + "printf 'a\\nb\\n' > notes.txt && wc -l notes.txt")
        // A diff box indented inside the dialog is part of it, not its edge.
        let edit = parse([
            String(repeating: "─", count: 40),
            " Edit file",
            " ╭──────────────╮",
            " │ 1 -old       │",
            " │ 1 +new       │",
            " ╰──────────────╯",
            " Do you want to make this edit to notes.txt?",
            " ❯ 1. Yes",
            "   2. No",
        ])
        XCTAssertEqual(edit?.details?.components(separatedBy: "\n").first, "Edit file")
        XCTAssertEqual(edit?.details?.components(separatedBy: "\n").count, 5)
    }

    func testDetailsNeedTheDialogsBorder() {
        // No border above within reach: output above the question is not taken as the dialog's text.
        let menu = parse(["some output", "more output", "Do you want to proceed?", "❯ 1. Yes", "  2. No"])
        XCTAssertNotNil(menu)
        XCTAssertNil(menu?.details)
        // A border right above the question: nothing between.
        XCTAssertNil(parse(["────────", "Do you want to proceed?", "❯ 1. Yes", "  2. No"])?.details)
        // A long command keeps its lines.
        let long = parse([String(repeating: "─", count: 40), " Bash command", ""] + (1...12).map { "   echo line \($0)" }
                         + ["", " Do you want to proceed?", " ❯ 1. Yes", "   2. No"])
        XCTAssertEqual(long?.details?.components(separatedBy: "\n").count, 14)
    }

    func testClaudeCodePromptWithoutABoxAndWrappedLabel() {
        let menu = parse([
            "────────────────────────────────────────",
            " Edit file",
            " Do you want to make this edit to Login.swift?",
            " ❯ 1. Yes",
            "   2. Yes, allow all edits during this session",
            "      (shift+tab)",
            "   3. No, and tell Claude what to do",
            "      differently (esc)",
            "",
        ])
        XCTAssertEqual(menu?.question, "Do you want to make this edit to Login.swift?")
        XCTAssertEqual(labels(menu), ["Yes", "Yes, allow all edits during this session (shift+tab)",
                                      "No, and tell Claude what to do differently (esc)"])
    }

    func testCursorOnAnotherOptionAndHintsBelow() {
        let menu = parse([
            "Which database should I use?",
            "",
            "  1. SQLite",
            "     Small, one file",
            "❯ 2. Postgres",
            "     Needs a server",
            "  3. Type something.",
            "",
            "Enter to select · ↑/↓ to navigate · Esc to cancel",
        ])
        XCTAssertEqual(menu?.question, "Which database should I use?")
        XCTAssertEqual(labels(menu), ["SQLite Small, one file", "Postgres Needs a server", "Type something."])
        XCTAssertEqual(menu?.options.map(\.selected), [false, true, false])
    }

    func testCodexApproval() {
        let menu = parse([
            "  Would you like to run the following command?",
            "",
            "  $ git push origin main",
            "",
            "› 1. Yes, proceed (y)",
            "  2. Yes, and don't ask again for this command (a)",
            "  3. No, and tell Codex what to do differently (esc)",
            "",
            "  Press enter to confirm or esc to cancel",
            "",
        ])
        XCTAssertEqual(menu?.question, "Would you like to run the following command?")
        XCTAssertEqual(labels(menu), ["Yes, proceed (y)", "Yes, and don't ask again for this command (a)",
                                      "No, and tell Codex what to do differently (esc)"])
        XCTAssertEqual(menu?.options.first?.selected, true)
    }

    func testAsciiCursorAndParenthesisNumbers() {
        let menu = parse(["Continue?", "> 1) Yes", "  2) No"])
        XCTAssertEqual(labels(menu), ["Yes", "No"])
    }

    func testANumberedListInTheOutputIsNotAMenu() {
        // No cursor on any item.
        XCTAssertNil(parse([
            "Here is the plan:",
            "  1. Add the model",
            "  2. Write the tests",
            "  3. Wire the UI",
            "",
            "────────────────────────",
            "> ",
            "────────────────────────",
            "  ? for shortcuts",
        ]))
    }

    func testAMenuFarFromTheBottomIsIgnored() {
        var lines = ["Do you want to proceed?", "❯ 1. Yes", "  2. No"]
        lines += (1...8).map { "output line \($0)" }
        XCTAssertNil(parse(lines))
        // A status line and a hint below it are fine.
        XCTAssertNotNil(parse(["Do you want to proceed?", "❯ 1. Yes", "  2. No", "", "Esc to cancel", "main · ctx 40%"]))
    }

    func testNumbersMustCountUpFromOne() {
        XCTAssertNil(parse(["❯ 2. Yes", "  3. No"]))
        XCTAssertNil(parse(["❯ 1. Yes", "  3. No"]))
        XCTAssertNil(parse(["❯ 1. Yes"]))
    }

    func testExactlyOneCursor() {
        XCTAssertNil(parse(["❯ 1. Yes", "❯ 2. No"]))
    }

    func testTheInputLineIsNotAnOption() {
        // The user typed "1. fix it" into Claude Code's input under an ordinary list.
        XCTAssertNil(parse(["  1. one", "  2. two", "", "❯ 1. fix it"]))
    }

    func testUnrelatedTextBetweenOptionsBreaksTheMenu() {
        XCTAssertNil(parse(["❯ 1. Yes", "something else", "  2. No"]))
        XCTAssertNil(parse(["❯ 1. Yes", "", "", "  2. No"]))
        XCTAssertNil(parse(["❯ 1. Yes", "──────", "  2. No"]))
    }

    func testNumbersInOneColumn() {
        XCTAssertNil(parse(["❯ 1. Yes", "          2. No"]))
    }

    func testNoQuestionAboveABorder() {
        let menu = parse(["╭────╮", "│ ❯ 1. Yes │", "│   2. No  │", "╰────╯"])
        XCTAssertNil(menu?.question)
        XCTAssertEqual(labels(menu), ["Yes", "No"])
    }

    func testWideCharactersInTheLabel() {
        let menu = parse(["続けますか？", "❯ 1. はい", "  2. いいえ、別の方法で"])
        XCTAssertEqual(menu?.question, "続けますか？")
        XCTAssertEqual(labels(menu), ["はい", "いいえ、別の方法で"])
    }

    /// agy (Antigravity CLI 1.5.30) asking before a command in its Accept-edits mode: answered with the number.
    func testAntigravityCommandApproval() throws {
        let rows = ["● Ran (rm old2.txt) (ctrl+o to expand)", "Command", String(repeating: "─", count: 60),
                    "Requesting permission for:", "   rm old2.txt", "Run this command?", "> 1. Yes, run command",
                    "  2. Yes, and always allow in this conversation for commands that start with 'rm old2.txt'",
                    "  3. Yes, and always allow for commands that start with 'rm old2.txt' (Persist to settings.json)",
                    "  4. No, cancel", "  ↑/↓ Navigate · tab Amend · ctrl+g edit/expand command",
                    "esc to cancel                                    accept-edits · Gemini 4 Neon"]
        let question = try XCTUnwrap(AgentPromptOptions.parse(lines: rows))
        XCTAssertEqual(question.options.map(\.number), [1, 2, 3, 4])
        XCTAssertEqual(question.options.first?.label, "Yes, run command")
        XCTAssertEqual(question.options.last?.label, "No, cancel")
        XCTAssertEqual(ChatSendGate.verdict(rows: rows, agent: .antigravity), .question(question))
    }

    /// Raw sends from other agents stop at what only the person answers (#858).
    func testAsksThePerson() {
        let permission = ["⏺ Bash(rm -rf build)", "", " Do you want to proceed?", " ❯ 1. Yes",
                          "   2. Yes, and don't ask again for rm commands", "   3. No, and tell Claude what to do differently (esc)"]
        XCTAssertTrue(AgentPromptOptions.asksThePerson(screen: permission.joined(separator: "\n")))
        let account = ["This session belongs to another account", "", "❯ Exit Claude Code", "  Change login", "  Copy to spare"]
        XCTAssertTrue(AgentPromptOptions.asksThePerson(screen: account.joined(separator: "\n")))
        let prompt = ["⏺ Done.", "1. first", "2. second", "", String(repeating: "─", count: 40), "❯ ", String(repeating: "─", count: 40)]
        XCTAssertFalse(AgentPromptOptions.asksThePerson(screen: prompt.joined(separator: "\n")), "a list in output, the prompt below")
        XCTAssertFalse(AgentPromptOptions.asksThePerson(screen: "~/src $ "))
        let quoted = ["⏺ The dialog says:", "This session belongs to another account", "❯ Exit Claude Code",
                      String(repeating: "─", count: 40), "❯ ", String(repeating: "─", count: 40)]
        XCTAssertFalse(AgentPromptOptions.asksThePerson(screen: quoted.joined(separator: "\n")), "its words above an input box are output")
    }

    func testCodexShowsItsCommandBetweenTheQuestionAndTheOptions() {
        // Codex draws no dialog: its command stands between the question and option 1. Output above never counts,
        // nor a card's closing border.
        let menu = parse([
            "╭──────────────────────────────╮",
            "│ >_ Codex                     │",
            "╰──────────────────────────────╯",
            "› tidy up the build folder",
            "• I'll list the build folder first.",
            "Would you like to run the following command?",
            "  $ rm -rf ~/Source/x",
            "› 1. Yes, proceed (y)",
            "  2. No, and tell Codex what to do differently (esc)",
        ])
        XCTAssertEqual(menu?.question, "Would you like to run the following command?")
        XCTAssertEqual(menu?.details, "$ rm -rf ~/Source/x")
    }

    func testNoDetailsForAQuestionThatIsNotAPermission() {
        // Claude Code's AskUserQuestion and pickers: a dialog, but nothing to approve.
        let rule = String(repeating: "─", count: 50)
        XCTAssertNil(parse([rule, " ☐ Color", "", " Which color do you want?", "", " ❯ 1. Red", "   2. Blue"])?.details)
        XCTAssertNil(parse([rule, " Select model", " Switch between Claude models.", "", " ❯ 1. Default", "   2. Opus"])?.details)
    }

    func testAWrappedQuestionStaysOutOfTheDetails() {
        let rule = String(repeating: "─", count: 40)
        let dashes = String(repeating: "╌", count: 40)
        let menu = parse([
            rule, " Edit file", " AgentPromptOptionsTests.swift", dashes, "  1 -old", "  1 +new", dashes,
            " Do you want to make this edit to",
            " AgentPromptOptionsTests.swift?",
            " ❯ 1. Yes",
            "   2. No",
        ])
        XCTAssertEqual(menu?.question, "Do you want to make this edit to AgentPromptOptionsTests.swift?")
        XCTAssertEqual(menu?.details, "Edit file\nAgentPromptOptionsTests.swift\n\n 1 -old\n 1 +new")
    }

    func testADialogTallerThanTheScreenStartsWithAnEllipsis() {
        let dashes = String(repeating: "╌", count: 40)
        let menu = parse(["   echo 1", "   echo 2", dashes, "", " Do you want to proceed?", " ❯ 1. Yes", "   2. No"])
        XCTAssertEqual(menu?.details, "…\necho 1\necho 2")
    }

    func testDetailsWrappedAgainAtAnotherWidthAreTheSameQuestion() {
        let options = [AgentPromptOptions.Option(number: 1, label: "Yes", selected: true),
                       AgentPromptOptions.Option(number: 2, label: "No", selected: false)]
        let wide = AgentPromptOptions(question: "Do you want to proceed?", options: options,
                                      details: "Bash command\nrm -rf build && ls", columns: 120)
        let narrow = AgentPromptOptions(question: "Do you want to proceed?", options: options,
                                        details: "Bash command\nrm -rf build &&\n ls", columns: 60)
        XCTAssertEqual(wide, narrow)
        XCTAssertNotEqual(wide, AgentPromptOptions(question: "Do you want to proceed?", options: options,
                                                   details: "Bash command\nrm -rf src", columns: 60))
    }

    func testCommandsDifferingInASpaceAreTwoQuestionsAtOneWidth() {
        // The next permission came before the chat read the screen again: it must not keep showing the first command.
        let options = [AgentPromptOptions.Option(number: 1, label: "Yes", selected: true),
                       AgentPromptOptions.Option(number: 2, label: "No", selected: false)]
        let first = AgentPromptOptions(question: "Do you want to proceed?", options: options, details: "rm -rf foo bar", columns: 80)
        let second = AgentPromptOptions(question: "Do you want to proceed?", options: options, details: "rm -rf foobar", columns: 80)
        XCTAssertNotEqual(first, second)
    }

    func testAWrappedJapaneseQuestionReadsTheSameForTheSelector() {
        // Wrapped at 100 columns: the chat (whole screen) and the selector (rows below the rule) read one question,
        // so a pick from the chat names the question the selector shows.
        let screen = [
            "❯ ask me",
            "",
            String(repeating: "─", count: 100),
            "  Ask · 確認",
            "",
            "  このプルリクエストをマージする前に、追加の単体テストと統合テストを書いてから、もう一度レビューに",
            "  出しますか？",
            "",
            "  ❯ 1. Yes",
            "    2. No",
            "",
            "  ↑/↓ to navigate · enter to select · esc to cancel",
        ].joined(separator: "\n")
        let chat = AgentPromptOptions.parse(screen)
        XCTAssertEqual(chat?.question, "このプルリクエストをマージする前に、追加の単体テストと統合テストを書いてから、もう一度レビューに出しますか？")
        XCTAssertEqual(ClaudeQuestionScreen.parse(screen)?.question, chat?.question)
        XCTAssertNil(chat?.details)
    }

    func testAQuestionWrappedAtSixtyColumnsIsJoined() {
        // " Do you want to make this edit to" is short, but the next word did not fit after it.
        let rule = String(repeating: "─", count: 60)
        let dashes = String(repeating: "╌", count: 60)
        let menu = parse([
            rule, " Edit file", " AgentPromptOptionsTests.swift", dashes, "  1 -old", "  1 +new", dashes,
            " Do you want to make this edit to",
            " AgentPromptOptionsTests.swift?",
            " ❯ 1. Yes",
            "   2. No",
        ])
        XCTAssertEqual(menu?.question, "Do you want to make this edit to AgentPromptOptionsTests.swift?")
    }

    func testACommandOrOutputAboveTheQuestionIsNotItsStart() {
        // agy's approval: the command, indented, above its question.
        let agy = parse([
            "   rm -rf ~/Source/tools/cmds/build/DerivedData/cmds-abcdefghijklmnop",
            "Run this command?",
            "> 1. Yes",
            "  2. No",
        ])
        XCTAssertEqual(agy?.question, "Run this command?")
        // Codex: a long output row above its question.
        let codex = parse([
            "  └ total 48 drwxr-xr-x  12 user  staff  384 Dec 19 10:00 . and more columns here",
            "Would you like to run the following command?",
            "  $ ls -la",
            "› 1. Yes, proceed (y)",
            "  2. No, and tell Codex what to do differently (esc)",
        ])
        XCTAssertEqual(codex?.question, "Would you like to run the following command?")
        XCTAssertEqual(codex?.details, "$ ls -la")
    }

    func testTheSelectorHasNoDetailsWhateverItsQuestionSays() {
        let rule = String(repeating: "─", count: 60)
        let menu = parse([rule, "  Ask · Tests", "", "  Do you want to add tests for the parser as well?", "",
                          "  ❯ 1. Yes", "    2. No", "", "  ↑/↓ to navigate · enter to select · esc to cancel"])
        XCTAssertEqual(menu?.question, "Do you want to add tests for the parser as well?")
        XCTAssertNil(menu?.details)
        // Text between a question and its options is a permission's only for Codex ("Would you like to …").
        let other = parse(["Should I also update the README?", "It still documents the old --legacy flag.",
                           "❯ 1. Yes", "  2. No"])
        XCTAssertNil(other?.details)
    }

    func testADoubleBoxInsideTheDialogIsPartOfIt() {
        let rule = String(repeating: "─", count: 60)
        let dashes = String(repeating: "╌", count: 60)
        let menu = parse([
            rule, " Bash command", dashes, "   cat banner.txt", "   ╔════════════╗", "   ║ Show it    ║",
            "   ╚════════════╝", dashes, "", " Do you want to proceed?", " ❯ 1. Yes", "   2. No",
        ])
        XCTAssertEqual(menu?.details?.components(separatedBy: "\n").first, "Bash command")
    }

    func testAWordWrappedInsideIsTheSameQuestion() {
        let options = [AgentPromptOptions.Option(number: 1, label: "Yes", selected: true),
                       AgentPromptOptions.Option(number: 2, label: "No", selected: false)]
        let at80 = AgentPromptOptions(question: "Do you want to proceed?", options: options,
                                      details: "rm build/cmds-abcdefghijklmnopqrst\nuvwxyz", columns: 80)
        let at60 = AgentPromptOptions(question: "Do you want to proceed?", options: options,
                                      details: "rm build/cmds-\nabcdefghijklmnopqrstuvwxyz", columns: 60)
        XCTAssertEqual(at80, at60)
    }

    func testNothingIsJoinedWithoutTheTerminalsWidth() {
        // No rule on screen and no width given: a command row above the question is never taken for its start.
        let menu = parse(["Run git commit -m \"update parser\"", "Do you want to proceed?", "❯ 1. Yes", "  2. No"])
        XCTAssertEqual(menu?.question, "Do you want to proceed?")
        // With the width: the row is far from the right edge, so not wrapped there either.
        let given = AgentPromptOptions.parse(lines: ["Run git commit -m \"update parser\"", "Do you want to proceed?",
                                                     "❯ 1. Yes", "  2. No"], columns: 80)
        XCTAssertEqual(given?.question, "Do you want to proceed?")
        XCTAssertEqual(given?.columns, 80)
    }

    func testAJapaneseQuestionStartingWithAFileNameKeepsItsHeadingApart() {
        // Its first word ends at the first wide character, not at the end of the row.
        let rule = String(repeating: "─", count: 60)
        let menu = parse([rule, " 変更の確認", " ChatComposerView.swiftを変更してもよろしいですか？", " ❯ 1. はい", "   2. いいえ"])
        XCTAssertEqual(menu?.question, "ChatComposerView.swiftを変更してもよろしいですか？")
    }

    func testARowCutAtTheDialogsPaddingIsJoined() {
        // Claude Code pads its dialog: a row wrapped there ends a cell or two before the terminal's edge. Here 42 cells
        // + a space + "it?" would just fit 46 columns, but not the dialog's 44.
        let rule = String(repeating: "─", count: 46)
        let row = " Do you want to let the tool change all of"
        XCTAssertEqual(row.count, 42)
        let menu = parse([rule, " Bash command", "", row, " it?", " ❯ 1. Yes", "   2. No"])
        XCTAssertEqual(menu?.question, "Do you want to let the tool change all of it?")
    }

    func testTheSelectorsHintWrappedInANarrowPaneStillMeansNoDetails() {
        let rule = String(repeating: "─", count: 40)
        let menu = parse([rule, "  Ask · Tests", "", "  Do you want to add tests as well?", "", "  ❯ 1. Yes", "    2. No",
                          "", "  ↑/↓ to navigate · enter to select ·", "  esc to cancel"])
        XCTAssertEqual(menu?.question, "Do you want to add tests as well?")
        XCTAssertNil(menu?.details)
    }

    func testTheSelectorsHintCutInsideAWordStillMeansNoDetails() {
        // Right after a resize, before Claude Code draws it again: the terminal cut the hint where the edge was.
        let rule = String(repeating: "─", count: 40)
        let menu = parse([rule, "  Ask · Tests", "", "  Do you want to add tests as well?", "", "  ❯ 1. Yes", "    2. No",
                          "", "  ↑/↓ to nav", "igate · enter to select · esc to can", "cel"])
        XCTAssertNil(menu?.details)
    }

    func testABulletedQuestionWrappedUnderItsTextIsJoined() {
        // Codex hangs a bulleted row's later rows under its text, past the bullet.
        let menu = AgentPromptOptions.parse(lines: ["• Allow Codex to run the following", "  command?", "", "  rm -rf build", "",
                                                    "› 1. Yes", "  2. No"], columns: 40)
        XCTAssertEqual(menu?.question, "• Allow Codex to run the following command?")
        XCTAssertEqual(menu?.details, "rm -rf build")
    }

    func testTheChatAndAPickReadAWrappedCodexQuestionAlike() {
        // Codex draws no rule: only the terminal's width joins the question, so both readers need it (#1122).
        let rows = ["  Would you like to run the following", "  command?", "", "  $ rm -rf build", "",
                    "› 1. Yes, proceed (y)", "  2. No, and tell Codex what to do differently (esc)"]
        guard case .question(let chat) = ChatSendGate.verdict(rows: rows, agent: .codex, columns: 40) else {
            return XCTFail("no question")
        }
        XCTAssertEqual(chat.question, "Would you like to run the following command?")
        XCTAssertEqual(AgentPromptOptions.parse(rows.joined(separator: "\n"), columns: 40)?.question, chat.question)
    }

    func testARowInABoxIsMeasuredInsideTheBox() {
        // In a box 32 cells wide on an 80-column terminal, a row wraps before the box's right side.
        let top = "╭" + String(repeating: "─", count: 30) + "╮", bottom = "╰" + String(repeating: "─", count: 30) + "╯"
        func boxed(_ text: String) -> String { "│ " + text + String(repeating: " ", count: 29 - text.count) + "│" }
        let rows = [top, boxed("Do you want to change all of"), boxed("it?"), boxed("❯ 1. Yes"), boxed("  2. No"), bottom]
        XCTAssertEqual(rows[1].count, 32)
        XCTAssertEqual(AgentPromptOptions.parse(lines: rows, columns: 80)?.question, "Do you want to change all of it?")
        // A short row in the same box is not cut there.
        let short = [top, boxed("Edit file"), boxed("Do you want to proceed?"), boxed("❯ 1. Yes"), boxed("  2. No"), bottom]
        XCTAssertEqual(AgentPromptOptions.parse(lines: short, columns: 80)?.question, "Do you want to proceed?")
    }

    func testAPaneNotLaidOutYetJoinsNothing() {
        // No width yet (0 columns): nothing above the question is taken for its start.
        let menu = AgentPromptOptions.parse(lines: [" npm test", " Do you want to", " proceed?", " ❯ 1. Yes", "   2. No"], columns: 0)
        XCTAssertEqual(menu?.question, "proceed?")
    }

    func testAnAllowQuestionHasItsDetailsBelowIt() {
        let menu = parse(["Allow the files MCP server to run read_file?", "  path: notes/todo.md", "› 1. Allow",
                          "  2. Deny"])
        XCTAssertEqual(menu?.question, "Allow the files MCP server to run read_file?")
        XCTAssertEqual(menu?.details, "path: notes/todo.md")
    }

    func testAHeavyDividerInsideTheDialogIsNotItsTop() {
        let rule = String(repeating: "─", count: 50)
        let dashes = String(repeating: "╌", count: 50)
        // A divider wider than the rows below it, with no box's bottom between them: only its junctions say it is
        // not a top edge.
        let divider = parse([rule, " Write file", dashes, "   ┣━━━━━━━━━━━━━━━━━━━━┫", "   short", dashes, "",
                             " Do you want to proceed?", " ❯ 1. Yes", "   2. No"])
        XCTAssertEqual(divider?.details?.components(separatedBy: "\n").first, "Write file")
        // A whole box inside the dialog, with its own divider.
        let menu = parse([rule, " Bash command", dashes, "   ┏━━━━━━━━┓", "   ┃ title  ┃", "   ┣━━━━━━━━┫", "   ┃ body   ┃",
                          "   ┗━━━━━━━━┛", dashes, "", " Do you want to proceed?", " ❯ 1. Yes", "   2. No"])
        XCTAssertEqual(menu?.details?.components(separatedBy: "\n").first, "Bash command")
    }
}
