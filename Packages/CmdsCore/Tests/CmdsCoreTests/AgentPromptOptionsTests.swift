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

    func testDetailsDifferingOnlyInLineBreaksAreTheSameQuestion() {
        let options = [AgentPromptOptions.Option(number: 1, label: "Yes", selected: true),
                       AgentPromptOptions.Option(number: 2, label: "No", selected: false)]
        let wide = AgentPromptOptions(question: "Do you want to proceed?", options: options, details: "Bash command\nrm -rf build && ls")
        let narrow = AgentPromptOptions(question: "Do you want to proceed?", options: options, details: "Bash command\nrm -rf build &&\n ls")
        XCTAssertEqual(wide, narrow)
        XCTAssertNotEqual(wide, AgentPromptOptions(question: "Do you want to proceed?", options: options, details: "Bash command\nrm -rf src"))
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
        let at80 = AgentPromptOptions(question: "Do you want to proceed?", options: options, details: "rm build/cmds-abcdefghijklmnopqrst\nuvwxyz")
        let at60 = AgentPromptOptions(question: "Do you want to proceed?", options: options, details: "rm build/cmds-\nabcdefghijklmnopqrstuvwxyz")
        XCTAssertEqual(at80, at60)
    }
}
