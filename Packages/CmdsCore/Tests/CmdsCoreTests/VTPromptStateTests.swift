@testable import CmdsCore
import XCTest

/// The shell integration's marks (OSC 133) kept per cell and row as libghostty keeps them, and the prompt state cmds
/// reads from them (patch 0003's `ghostty_surface_prompt_state`).
final class VTPromptStateTests: XCTestCase {
    private let e = "\u{1B}"
    private func mark(_ m: String) -> String { "\(e)]133;\(m)\u{07}" }

    private func terminal(_ text: String, columns: Int = 20, rows: Int = 5) -> VTTerminal {
        var terminal = VTTerminal(rows: rows, columns: columns)
        _ = terminal.feed(Array(text.utf8))
        return terminal
    }

    private func state(_ text: String, columns: Int = 20) -> ShellPromptState {
        terminal(text, columns: columns).screen.shellPromptState
    }

    func testEmptyAndTypedCommandLine() {
        let prompt = mark("A") + "% " + mark("B")
        XCTAssertTrue(state(prompt).isEmptyCommandLine)
        XCTAssertEqual(state(prompt + "ls -l"), ShellPromptState(atPrompt: true, inInput: true, inputCells: 4))
        // Wide characters count once (their tails hold no text).
        XCTAssertEqual(state(prompt + "日本").inputCells, 2)
        // Without marks the shell's prompt is only output.
        XCTAssertEqual(state("% "), ShellPromptState(atPrompt: false, inInput: false, inputCells: 0))
    }

    func testOutputAndTheNextPrompt() {
        let run = mark("A") + "% " + mark("B") + "ls\r\n" + mark("C") + "file\r\n" + mark("D;0")
        // Not at a prompt; the count still reaches up to the last prompt's row ("ls"), as patch 0003 counts.
        XCTAssertEqual(state(run), ShellPromptState(atPrompt: false, inInput: false, inputCells: 2))
        XCTAssertTrue(state(run + mark("A") + "% " + mark("B")).isEmptyCommandLine)
        // A after text on the line starts a fresh line first.
        let screen = terminal("out" + mark("A") + "% ").screen
        XCTAssertEqual(screen.cursorRow, 1)
        XCTAssertEqual(screen.grid[1].prompt, .prompt)
    }

    func testContinuationLines() {
        // A command line goes on after a backslash: the rows up to the prompt's count.
        let text = mark("A") + "% " + mark("B") + "echo \\\r\n" + "> foo"
        let terminal = self.terminal(text)
        XCTAssertEqual(terminal.screen.grid[1].prompt, .continuation)
        // "echo\" and "> foo" ('>' is typed text here, written as input).
        XCTAssertEqual(terminal.screen.shellPromptState.inputCells, 9)
        // A continuation prompt marked by the shell.
        XCTAssertEqual(self.terminal(mark("A;k=s") + "> ").screen.grid[0].prompt, .continuation)
        XCTAssertEqual(self.terminal(mark("P;k=i") + "> ").screen.grid[0].prompt, .prompt)
        // Soft wraps keep the command line.
        XCTAssertEqual(state(mark("A") + "% " + mark("B") + "abcdefghijk", columns: 8).inputCells, 11)
    }

    func testCommandLineEndingAtTheEndOfTheLine() {
        // OSC 133;I: after the line ends, what follows is output again.
        let text = mark("A") + "% " + mark("I") + "x\r\n" + "out"
        XCTAssertEqual(state(text), ShellPromptState(atPrompt: false, inInput: false, inputCells: 1))
    }

    func testRightPromptIsNotTyped() {
        // zsh draws RPROMPT after 133;B at the right edge and moves back.
        let text = mark("A") + "% " + mark("B") + "\(e)7\(e)[1;15H[main]\(e)8"
        XCTAssertTrue(state(text).isEmptyCommandLine)
        // Typed text right of the cursor (moved back into the line) still counts.
        XCTAssertEqual(state(mark("A") + "% " + mark("B") + "abc\(e)[2D").inputCells, 3)
    }

    func testAlternateScreenAndOutputMarkAtTheStart() {
        XCTAssertFalse(state(mark("A") + "% " + mark("B") + "\(e)[?1049h").atPrompt)
        // Back on the primary screen the command line is there again.
        XCTAssertTrue(state(mark("A") + "% " + mark("B") + "\(e)[?1049h\(e)[?1049l").isEmptyCommandLine)
        // 133;C at column 0 of a prompt row takes the mark away (fish).
        let screen = terminal(mark("A") + "% " + mark("B") + "\r" + mark("C")).screen
        XCTAssertEqual(screen.grid[0].prompt, .none)
        XCTAssertFalse(screen.cursorIsAtPrompt)
    }

    func testMarksSurviveAResize() {
        var terminal = self.terminal("\(e)]133;A;redraw=0\u{07}% " + mark("B") + "abc", columns: 10)
        terminal.resize(rows: 5, columns: 6)
        XCTAssertEqual(terminal.screen.grid[0].prompt, .prompt)
        XCTAssertEqual(terminal.screen.shellPromptState, ShellPromptState(atPrompt: true, inInput: true, inputCells: 3))
    }

    /// The shell draws its prompt anew after a resize: what is there of it is blanked, the cursor stays (Screen.zig's
    /// "resize … prompt" tests).
    func testAResizeBlanksThePromptTheShellDrawsAnew() {
        func rows(_ text: String, columns: Int = 30) -> [String] {
            var terminal = self.terminal(text, columns: 20)
            let cursor = (terminal.screen.cursorRow, terminal.screen.cursorColumn)
            terminal.resize(rows: 5, columns: columns)
            if columns > 20 { XCTAssertTrue(cursor == (terminal.screen.cursorRow, terminal.screen.cursorColumn)) }
            return terminal.screen.grid.map(\.text)
        }
        func prompt(_ options: String = "") -> String { "ABCDE\r\n\(e)]133;A\(options)\u{07}one\r\ntwo> " + mark("B") + "echo" }
        XCTAssertEqual(rows(prompt()), ["ABCDE", "", "", "", ""])
        XCTAssertEqual(rows(prompt(";redraw=1")), ["ABCDE", "", "", "", ""])
        XCTAssertEqual(rows(prompt(";redraw=last")), ["ABCDE", "one", "", "", ""])
        XCTAssertEqual(rows(prompt(";redraw=0")), ["ABCDE", "one", "two> echo", "", ""])
        // The prompt's first row is gone: from the cursor's row on.
        XCTAssertEqual(rows("\(e)]133;A\u{07}\r\n\n\n\nx\r\ny\(e)[3J"), ["", "", "", "x", ""])
        // Not while a command runs, nor below its output.
        XCTAssertEqual(rows(prompt() + "\r\n" + mark("C") + "output"), ["ABCDE", "one", "two> echo", "output", ""])
        // A command line wrapped by the resize goes as a whole.
        XCTAssertEqual(rows(prompt() + " a b c d e", columns: 8), ["ABCDE", "", "", "", ""])
    }

    func testPromptMarkEventsStay() {
        var terminal = VTTerminal(rows: 3, columns: 10)
        XCTAssertEqual(terminal.feed(Array(mark("D;2").utf8)), [.promptMark("D", exitCode: 2)])
        XCTAssertEqual(terminal.feed(Array(mark("P;k=i").utf8)), [])
        XCTAssertEqual(terminal.feed(Array(mark("AB").utf8)), [], "a letter must stand alone or before ';'")
    }
}
