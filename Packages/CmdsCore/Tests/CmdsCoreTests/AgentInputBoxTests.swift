import XCTest
@testable import CmdsCore

/// Text a person typed into an agent's input box keeps cmds from typing into the pane (`AgentInputBox`).
final class AgentInputBoxTests: XCTestCase {
    private let rule = String(repeating: "─", count: 60)
    private let faint = TerminalStyle(attributes: .faint, foreground: nil, background: nil)
    private let inverse = TerminalStyle(attributes: .inverse, foreground: nil, background: nil)

    /// Claude Code's screen: output, the input box between two rules, the status line.
    private func claude(_ input: [String]) -> [String] {
        ["⏺ Done.", "", rule] + input + [rule, "  ⏵⏵ bypass permissions on (shift+tab to cycle)"]
    }

    private func runs(_ rows: [String], _ styled: [Int: [StyleRun]]) -> [[StyleRun]] {
        rows.indices.map { styled[$0] ?? [] }
    }

    func testEmptyClaudeBox() {
        XCTAssertFalse(AgentInputBox.hasTypedText(rows: claude(["❯ "])))
        XCTAssertFalse(AgentInputBox.hasTypedText(rows: claude(["❯"]), runs: runs(claude(["❯"]), [:])))
    }

    /// `isRule` leaves most rows before its regular expression (#1267): the answers are those of the whole check.
    func testRowsThatAreRules() {
        let whole = { (row: String) -> Bool in
            var trimmed = row.trimmingCharacters(in: .whitespaces)
            if let note = trimmed.range(of: #" [↑↓] \d+ more "#, options: .regularExpression) { trimmed.removeSubrange(note) }
            return trimmed.count >= AgentInputBox.minRuleLength && trimmed.allSatisfy { AgentInputBox.ruleCharacters.contains($0) }
        }
        let rules = [rule, "  " + rule + "  ", "\t" + rule, "\u{00A0}" + rule, "\u{3000}" + rule, String(repeating: "━", count: 60),
                     String(repeating: "─", count: 10),
                     "──── ↑ 9 more " + rule, "  ──── ↓ 1 more " + rule]
        let others = ["", "   ", "\t", "text", "  text " + rule, "- " + rule, "│ " + rule, "⏺ 完了", "日本語 " + rule, String(repeating: "─", count: 9),
                      " ↑ 2 more " + rule, "↑ 2 more " + rule, "─── my session " + rule, rule + " text", "\n" + rule,
                      "a\u{301}" + rule, "─\u{301}" + rule]
        for row in rules { XCTAssertTrue(AgentInputBox.isRule(row), row) }
        for row in others { XCTAssertFalse(AgentInputBox.isRule(row), row) }
        for row in rules + others { XCTAssertEqual(AgentInputBox.isRule(row), whole(row), row) }
    }

    /// Claude Code shows a named session's name in the rule above the box, cut to one rule character per side when
    /// long (#659): still the box. The bottom rule stays plain.
    func testSessionNameInTheTopRule() {
        let bottom = String(repeating: "─", count: 82)
        for top in ["─ 秘書より（オーナーの指示 2026-12-13「codexがレビューできないときはagyかclaude… ─",
                    "──── fix login " + String(repeating: "─", count: 67)] {
            let rows = ["⏺ Done.", "", top, "❯\u{a0}", bottom, "", "  ⏵⏵ auto mode on (shift+tab to cycle)"]
            XCTAssertEqual(AgentInputBox.state(rows: rows), .empty, top)
            var typed = rows
            typed[3] = "❯ hello"
            XCTAssertEqual(AgentInputBox.state(rows: typed), .typed, top)
            XCTAssertEqual(ChatSendGate.verdict(rows: rows, agent: .claude), .ready, top)
        }
        // A name filling the width: no leading rule character, one space at the first column (#719).
        let wide = String(repeating: "─", count: 66)
        let rows719 = ["⏺ 02:00 に確認しました。", "✻ Worked for 14s · done 2:00",
                       " 審査状況を確認して、Android が承認されていたら公開して (Branch) ─", "❯\u{a0}", wide, "",
                       "  ⏵⏵ auto mode on (shift+tab to cycle)"]
        XCTAssertEqual(AgentInputBox.state(rows: rows719), .empty)
        XCTAssertEqual(ChatSendGate.verdict(rows: rows719, agent: .claude), .ready)
        // Output lines like it are not the box: indented further, or not above a prompt mark.
        XCTAssertEqual(AgentInputBox.state(rows: ["  some output line ─", "❯\u{a0}", wide]), .missing)
        XCTAssertEqual(AgentInputBox.state(rows: [" short ─", "❯\u{a0}", wide]), .missing)
        XCTAssertEqual(AgentInputBox.state(rows: [" ──── Summary " + String(repeating: "─", count: 51), "❯\u{a0}", wide]), .missing)
        // 75 terminal columns (each emoji takes 2; the width table counts 1): still within the tolerance.
        let emoji = " 🚀🚀 deploy the app to production and check the logs afterwards (Branch) ─"
        XCTAssertEqual(AgentInputBox.state(rows: [emoji, "❯\u{a0}", String(repeating: "─", count: 75)]), .empty)
        XCTAssertEqual(AgentInputBox.state(rows: [" 審査状況を確認して、Android が承認されていたら公開して (Branch) ─",
                                                  " Do you trust this folder?", wide]), .missing)
        // Not rules: output that merely starts and ends with a line character, or a plain rule's scroll note.
        XCTAssertFalse(AgentInputBox.isTitledRule("─x─"))
        XCTAssertFalse(AgentInputBox.isTitledRule("──────────────"))
        XCTAssertFalse(AgentInputBox.isTitledRule("─────────────abc"))
        // A named top rule over something that is not the box (a dialog) is still no box.
        XCTAssertEqual(AgentInputBox.state(rows: ["─── my session ───────", " Do you trust this folder?", rule]), .missing)
        // Output that looks like a named rule (narrower or indented), above a dialog without numbers: no box.
        let trust = ["     ──── Summary ────", "     >", "", rule, " Do you trust the files in this folder?",
                     " > Yes, proceed", "   No, exit", rule]
        XCTAssertEqual(AgentInputBox.state(rows: trust), .missing)
        XCTAssertEqual(ChatSendGate.verdict(rows: trust, agent: .claude), .notAtPrompt)
        XCTAssertEqual(AgentInputBox.state(rows: ["─ Worked for 1m 02s ───", ">", rule]), .missing)
        // A typed draft with a line like a named rule, then a row that is only a mark: still typed text.
        XCTAssertEqual(AgentInputBox.state(rows: [rule, "❯ notes", "  ─── section two ───", "  #", rule]), .typed)
    }

    func testTypedTextInClaudeBox() {
        let rows = claude(["❯ fix the login page"])
        XCTAssertTrue(AgentInputBox.hasTypedText(rows: rows))
        XCTAssertTrue(AgentInputBox.hasTypedText(rows: rows, runs: runs(rows, [:])))
    }

    func testLaterRowsOfALongTextCount() {
        let rows = claude(["❯ ", "  second line"])
        XCTAssertTrue(AgentInputBox.hasTypedText(rows: rows, runs: runs(rows, [:])))
    }

    func testOtherModesOfTheBox() {
        for mark in ["!", "#", ">"] {
            XCTAssertTrue(AgentInputBox.hasTypedText(rows: claude(["\(mark) ls -la"])), mark)
            XCTAssertFalse(AgentInputBox.hasTypedText(rows: claude(["\(mark) "])), mark)
        }
    }

    /// A placeholder: the cursor block over its first character (inverse), the rest faint.
    func testPlaceholderIsNotTypedText() {
        let rows = claude(["❯ Try \"fix lint errors\""])
        let styled = runs(rows, [3: [StyleRun(column: 2, length: 1, style: inverse), StyleRun(column: 3, length: 20, style: faint)]])
        XCTAssertFalse(AgentInputBox.hasTypedText(rows: rows, runs: styled))
        // Without styles the text cannot be told from typed text: the safe side.
        XCTAssertTrue(AgentInputBox.hasTypedText(rows: rows))
    }

    func testGreyPlaceholderColours() {
        let rows = claude(["❯ run the tests"])
        for colour in [TerminalColor.palette(8), .palette(244), .rgb(128, 128, 128)] {
            let grey = TerminalStyle(attributes: [], foreground: colour, background: nil)
            XCTAssertFalse(AgentInputBox.hasTypedText(rows: rows, runs: runs(rows, [3: [StyleRun(column: 2, length: 13, style: grey)]])))
        }
        // Coloured typed text (a slash command, a file mention) is typed text; so is white.
        for colour in [TerminalColor.palette(4), .rgb(177, 185, 249), .rgb(255, 255, 255)] {
            let style = TerminalStyle(attributes: [], foreground: colour, background: nil)
            XCTAssertTrue(AgentInputBox.hasTypedText(rows: rows, runs: runs(rows, [3: [StyleRun(column: 2, length: 13, style: style)]])))
        }
    }

    /// Typed text after a faint part (a suggestion completing what was typed) still counts.
    func testTypedTextBesideAFaintPart() {
        let rows = claude(["❯ run the tests"])
        XCTAssertTrue(AgentInputBox.hasTypedText(rows: rows, runs: runs(rows, [3: [StyleRun(column: 6, length: 9, style: faint)]])))
    }

    /// Columns count cells: a wide character takes two.
    func testWideCharactersKeepColumns() {
        let rows = claude(["❯ 日本語のテキスト"])
        XCTAssertFalse(AgentInputBox.hasTypedText(rows: rows, runs: runs(rows, [3: [StyleRun(column: 2, length: 16, style: faint)]])))
        XCTAssertTrue(AgentInputBox.hasTypedText(rows: rows, runs: runs(rows, [3: [StyleRun(column: 2, length: 8, style: faint)]])))
    }

    func testRulesInOutputAreNotABox() {
        // Two rules around output, no prompt mark: not an input box.
        let rows = ["⏺ Report", rule, "  Summary of the work", rule, ""]
        XCTAssertFalse(AgentInputBox.hasTypedText(rows: rows))
        // The box is between the last two rules, whatever is above.
        let below = ["⏺ Report", rule, "  Summary of the work", rule, "❯ ", rule]
        XCTAssertFalse(AgentInputBox.hasTypedText(rows: below))
        XCTAssertTrue(AgentInputBox.hasTypedText(rows: ["  text", rule, "❯ typed", rule]))
    }

    /// Claude Code's folder trust question: choices without numbers, "No, exit" selected. Return would answer it.
    func testTrustQuestionHasNoBox() {
        let rows = [rule, " Accessing workspace:", " /tmp/project", " Quick safety check: Is this a project you created or one you trust?",
                    " ❯ No, exit", "   Yes, I trust this folder", " Enter to confirm · Esc to cancel"]
        XCTAssertEqual(AgentInputBox.state(rows: rows), .missing)
        XCTAssertFalse(ScheduleRunTiming.showsChoice(screen: rows.joined(separator: "\n")), "the numbered-choice check does not see it")
        XCTAssertEqual(AgentInputBox.state(rows: claude(["❯ "])), .empty)
        XCTAssertEqual(AgentInputBox.state(rows: claude(["❯ text"])), .typed)
    }

    func testNoBoxOnScreen() {
        XCTAssertFalse(AgentInputBox.hasTypedText(rows: []))
        XCTAssertFalse(AgentInputBox.hasTypedText(rows: ["user@mac ~ % ls", "file.txt"]))
    }

    func testCodexPromptRow() {
        let empty = ["• Done.", "", "› ", "", "  gpt-5 · 12% context left"]
        XCTAssertFalse(AgentInputBox.hasTypedText(rows: empty))
        let typed = ["• Done.", "", "› add a test for it", "", "  gpt-5 · 12% context left"]
        XCTAssertTrue(AgentInputBox.hasTypedText(rows: typed, runs: runs(typed, [:])))
        let placeholder = ["• Done.", "", "› Ask Codex to do anything", "", "  gpt-5 · 12% context left"]
        XCTAssertFalse(AgentInputBox.hasTypedText(rows: placeholder, runs: runs(placeholder, [2: [StyleRun(column: 2, length: 25, style: faint)]])))
    }

    // MARK: Read again before Return (#858)

    func testPasteCheckMatchesOnlyCmdsOwnText() {
        let note = "cmds moved this session to the Claude account “spare”. Continue where you left off."
        XCTAssertEqual(AgentInputBox.check(pasted: note, rows: claude(["❯ " + note])), .matches)
        // Wrapped across rows, later rows indented.
        let wrapped = claude(["❯ cmds moved this session to the Claude account “spare”.", "  Continue where you left off."])
        XCTAssertEqual(AgentInputBox.check(pasted: note, rows: wrapped), .matches)
        // Text put back before or after the paste, or a part of it.
        XCTAssertEqual(AgentInputBox.check(pasted: note, rows: claude(["❯ old instruction from 15:05 " + note])), .differs)
        XCTAssertEqual(AgentInputBox.check(pasted: note, rows: claude(["❯ " + note + " yes"])), .differs)
        XCTAssertEqual(AgentInputBox.check(pasted: "rm -rf build", rows: claude(["❯ rm -rf"])), .differs, "a prefix is not the paste")
        XCTAssertEqual(AgentInputBox.check(pasted: "continue", rows: claude(["❯ "])), .empty, "not drawn yet: wait longer")
        // No box: a dialog (the account question) took its place.
        XCTAssertEqual(AgentInputBox.check(pasted: note, rows: ["This session belongs to another account", "❯ Exit Claude Code"]), .unknown)
    }

    func testPasteCheckWithPlaceholderAndCursor() {
        let rows = claude(["❯ continue Try \"fix lint\""])
        let placeholderStart = 11
        let styled = runs(rows, [3: [StyleRun(column: placeholderStart, length: 29, style: faint)]])
        XCTAssertEqual(AgentInputBox.check(pasted: "continue", rows: rows, runs: styled), .matches, "grey suggestion text is not in the box")
        XCTAssertEqual(AgentInputBox.check(pasted: "continue", rows: rows), .differs, "without styles, all text counts")
        let cursorRows = claude(["❯ continue "])
        let cursor = runs(cursorRows, [3: [StyleRun(column: 2, length: 1, style: inverse)]])
        XCTAssertEqual(AgentInputBox.check(pasted: "continue", rows: cursorRows, runs: cursor), .matches, "the cursor over a typed letter is text")
    }

    func testPasteCheckCollapsedAndScrolled() {
        let long = (1...12).map { "line \($0) of a long note" }.joined(separator: "\n")
        XCTAssertEqual(AgentInputBox.check(pasted: long, rows: claude(["❯ [Pasted text #1 +12 lines]"])), .matches)
        XCTAssertEqual(AgentInputBox.check(pasted: long, rows: claude(["❯ hi [Pasted text #1 +12 lines]"])), .differs)
        // One line break in it: "line", not "lines" (#1395).
        let oneBreak = String(repeating: "a", count: 600) + "\n" + String(repeating: "b", count: 416)
        XCTAssertEqual(AgentInputBox.check(pasted: oneBreak, rows: claude(["❯ [Pasted text #2 +1 line]"])), .matches)
        XCTAssertEqual(AgentInputBox.check(pasted: oneBreak + "\n", rows: claude(["❯ [Pasted text #2 +1 line]"])), .matches, "a line break at the end is not counted")
        for box in ["[Pasted text #1 +1 line] hi", "hi [Pasted text #1 +1 line]", "[Pasted text #1 +1 line][Pasted text #2 +1 line]"] {
            XCTAssertEqual(AgentInputBox.check(pasted: oneBreak, rows: claude(["❯ " + box])), .differs, box)
        }
        XCTAssertEqual(AgentInputBox.check(pasted: long, rows: claude(["❯ [Pasted text #1 +1 line]"])), .differs, "not cmds' twelve lines")
        XCTAssertEqual(AgentInputBox.check(pasted: long, rows: claude(["❯ [Pasted text #1 +11 lines][Pasted text #2 +1 line]"])), .differs)
        XCTAssertEqual(AgentInputBox.check(pasted: "short", rows: claude(["❯ [Pasted text #1]"])), .differs, "a short paste is never collapsed")
        let scrolledRows = ["⏺ Done.", "", "──── ↑ 9 more " + String(repeating: "─", count: 40), "  line 11 of a long note",
                            "  line 12 of a long note", rule, "  ⏵⏵ auto"]
        XCTAssertEqual(AgentInputBox.check(pasted: long, rows: scrolledRows), .matches, "the paste's last lines")
        var other = scrolledRows
        other[4] = "  line 12 of a long note and more"
        XCTAssertEqual(AgentInputBox.check(pasted: long, rows: other), .differs)
    }

    func testPasteCheckCodex() {
        let rows = ["• Ran tests", "", "› continue", "", "  ⏎ send   ⌃J newline"]
        XCTAssertEqual(AgentInputBox.check(pasted: "continue", rows: rows), .matches)
        var typed = rows
        typed[2] = "› old text continue"
        XCTAssertEqual(AgentInputBox.check(pasted: "continue", rows: typed), .differs)
    }

    /// Review of #858: real screens that must not fail.
    func testPasteCheckReviewCases() {
        // Codex: a blank line inside the prompt, hint rows below.
        let codex = ["• Ran tests", "", "› Do the first thing.", "", "  Then the second.", "", "  ⏎ send   ⌃J newline"]
        XCTAssertEqual(AgentInputBox.check(pasted: "Do the first thing.\n\nThen the second.", rows: codex), .matches)
        // Codex's label for a long paste.
        let long = String(repeating: "x", count: 1500)
        XCTAssertEqual(AgentInputBox.check(pasted: long, rows: ["› [Pasted Content 1500 chars]", "", "  ⏎ send"]), .matches)
        XCTAssertEqual(AgentInputBox.check(pasted: "short", rows: ["› [Pasted Content 1500 chars]"]), .differs)
        XCTAssertEqual(AgentInputBox.check(pasted: "go", rows: ["› old go", "", "  ⏎ send"]), .differs)
        XCTAssertEqual(AgentInputBox.check(pasted: "go", rows: ["› ", "", "  ⏎ send"]), .empty)
        // Claude Code: two collapsed tokens.
        let lines = (1...400).map { "line \($0)" }.joined(separator: "\n")
        XCTAssertEqual(AgentInputBox.check(pasted: lines, rows: claude(["❯ [Pasted text #1 +200 lines][Pasted text #2 +200 lines]"])), .matches)
        // An arrow in the session's name is not a scroll note.
        let titled = ["⏺ Done.", "── fix ↑ bug " + String(repeating: "─", count: 47), "❯ continue", rule, "  ⏵⏵ auto"]
        XCTAssertEqual(AgentInputBox.check(pasted: "continue", rows: titled), .matches)
        // A soft hyphen the terminal does not draw.
        XCTAssertEqual(AgentInputBox.check(pasted: "co\u{AD}operate", rows: claude(["❯ cooperate"])), .matches)
    }
}
