@testable import CmdsCore
import Foundation
import XCTest

/// The viewport scrolled through the history (#1047 stage 4), as libghostty's `PageList.scroll` and its viewport pin
/// behave (PageList.zig's scroll tests where they apply).
final class VTViewportTests: XCTestCase {
    private func terminal(_ text: String, rows: Int = 3, columns: Int = 10, scrollback: Int = 100) -> VTTerminal {
        var terminal = VTTerminal(rows: rows, columns: columns, scrollbackLimit: scrollback)
        write(&terminal, text)
        return terminal
    }

    private func write(_ terminal: inout VTTerminal, _ text: String) {
        _ = terminal.feed(Array(text.utf8))
    }

    private func lines(_ range: ClosedRange<Int>) -> String {
        range.map(String.init).joined(separator: "\r\n")
    }

    func testScrollDeltaTopRowAndActive() {
        // 10 rows: 7 in the history, 8 9 10 on the grid.
        var t = terminal(lines(1...10))
        XCTAssertTrue(t.screen.viewportIsActive)
        XCTAssertEqual(t.screen.viewportTop, 7)
        XCTAssertEqual(t.screen.viewportText, "8\n9\n10")

        t.screen.scrollViewport(.deltaRow(-1))
        XCTAssertFalse(t.screen.viewportIsActive)
        XCTAssertEqual(t.screen.viewportText, "7\n8\n9")
        t.screen.scrollViewport(.top)
        XCTAssertEqual(t.screen.viewportTop, 0)
        XCTAssertEqual(t.screen.viewportText, "1\n2\n3")
        t.screen.scrollViewport(.deltaRow(-5))
        XCTAssertEqual(t.screen.viewportTop, 0, "clamped at the top")
        t.screen.scrollViewport(.deltaRow(100))
        XCTAssertTrue(t.screen.viewportIsActive, "clamped at the output, which it follows again")

        t.screen.scrollViewport(.row(4))
        XCTAssertEqual(t.screen.viewportText, "5\n6\n7")
        t.screen.scrollViewport(.deltaRow(2))
        XCTAssertEqual(t.screen.viewportTop, 6)
        XCTAssertFalse(t.screen.viewportIsActive)
        t.screen.scrollViewport(.deltaRow(1))
        XCTAssertTrue(t.screen.viewportIsActive, "reaching the grid's top row follows the output")
        t.screen.scrollViewport(.row(7))
        XCTAssertTrue(t.screen.viewportIsActive)
        t.screen.scrollViewport(.row(2))
        t.screen.scrollViewport(.active)
        XCTAssertTrue(t.screen.viewportIsActive)
        XCTAssertEqual(t.screen.viewportText, "8\n9\n10")
    }

    func testOutputKeepsThePinnedRowsShown() {
        var t = terminal(lines(1...10))
        t.screen.scrollViewport(.row(2))
        write(&t, "\r\n" + lines(11...15))
        XCTAssertFalse(t.screen.viewportIsActive)
        XCTAssertEqual(t.screen.viewportText, "3\n4\n5")
        XCTAssertEqual(t.screen.viewportTop, 2)
        // While following the output, the viewport moves with it.
        t.screen.scrollViewport(.active)
        write(&t, "\r\n16")
        XCTAssertEqual(t.screen.viewportText, "14\n15\n16")
    }

    func testPrunedRowsMoveTheViewportUpAndClampToTheTop() {
        // A history of 5 rows: 6 7 8 9 10 kept, 11 12 13 on the grid.
        var t = terminal(lines(1...13), scrollback: 5)
        t.screen.scrollViewport(.row(3))
        XCTAssertEqual(t.screen.viewportText, "9\n10\n11")
        write(&t, "\r\n14\r\n15")
        XCTAssertEqual(t.screen.viewportTop, 1, "the same rows, two rows higher")
        XCTAssertEqual(t.screen.viewportText, "9\n10\n11")
        write(&t, "\r\n16\r\n17\r\n18")
        XCTAssertEqual(t.screen.viewportTop, 0, "its row was pruned: the top")
        XCTAssertFalse(t.screen.viewportIsActive)
        XCTAssertEqual(t.screen.viewportText, "11\n12\n13")
        write(&t, "\r\n19")
        XCTAssertEqual(t.screen.viewportText, "12\n13\n14", "it stays at the top")
    }

    func testErasingTheHistoryFollowsTheOutput() {
        var t = terminal(lines(1...10))
        t.screen.scrollViewport(.row(2))
        write(&t, "\u{1B}[3J")
        XCTAssertTrue(t.screen.viewportIsActive)
        XCTAssertEqual(t.screen.viewportTop, 0)
        XCTAssertEqual(t.screen.viewportText, "8\n9\n10")
    }

    func testSmallerLimitClampsToTheTop() {
        var t = terminal(lines(1...10))
        t.screen.scrollViewport(.row(1))
        t.screen.scrollbackLimit = 3
        XCTAssertEqual(t.screen.viewportTop, 0)
        XCTAssertEqual(t.screen.viewportText, "5\n6\n7")
        t.screen.scrollbackLimit = 0
        XCTAssertTrue(t.screen.viewportIsActive, "no history left")
    }

    func testFullResetFollowsTheOutput() {
        var t = terminal(lines(1...10))
        t.screen.scrollViewport(.top)
        write(&t, "\u{1B}c")
        XCTAssertTrue(t.screen.viewportIsActive)
    }

    func testNoHistoryNeverScrolls() {
        var t = terminal(lines(1...10), scrollback: 0)
        t.screen.scrollViewport(.top)
        XCTAssertTrue(t.screen.viewportIsActive)
        t.screen.scrollViewport(.deltaRow(-1))
        XCTAssertTrue(t.screen.viewportIsActive)
    }

    func testResizeKeepsThePinnedRow() {
        var t = terminal(lines(1...10))
        t.screen.scrollViewport(.row(2))
        // Fewer rows push grid rows into the history; the pinned row keeps its text.
        t.screen.resize(rows: 2, columns: 10)
        XCTAssertFalse(t.screen.viewportIsActive)
        XCTAssertEqual(t.screen.viewportText, "3\n4")
        // Narrower: short lines do not rewrap, the row stays.
        t.screen.resize(rows: 2, columns: 6)
        XCTAssertEqual(t.screen.viewportText, "3\n4")
    }

    func testResizeFollowsTheOutputWhenThePinnedRowReachesTheGrid() {
        // "abcdefghij" + "KL" wraps; the history is that line's first row.
        var t = terminal("abcdefghijKL\r\n1\r\n2", rows: 3, columns: 10)
        XCTAssertEqual(t.screen.viewportTop, 1)
        t.screen.scrollViewport(.top)
        XCTAssertEqual(t.screen.viewportText, "abcdefghij\nKL\n1")
        // Wider: the line joins, nothing is left in the history.
        t.screen.resize(rows: 3, columns: 12)
        XCTAssertTrue(t.screen.viewportIsActive)
    }

    func testAlternateScreenFollowsTheOutputAndThePrimaryKeepsItsViewport() {
        var t = terminal(lines(1...10))
        t.screen.scrollViewport(.row(2))
        write(&t, "\u{1B}[?1049h")
        XCTAssertTrue(t.screen.viewportIsActive)
        t.screen.scrollViewport(.top)
        XCTAssertTrue(t.screen.viewportIsActive, "the alternate screen has no history")
        write(&t, "a\r\nb\r\nc\r\nd\r\ne")
        write(&t, "\u{1B}[?1049l")
        XCTAssertFalse(t.screen.viewportIsActive)
        XCTAssertEqual(t.screen.viewportText, "3\n4\n5")
    }

    func testHistoryChangesOnTheAlternateScreenReachThePrimaryViewport() {
        // History 1...7, grid 8 9 10; the primary screen shows 5 6 7 while a full-screen program runs.
        var t = terminal(lines(1...10))
        t.screen.scrollViewport(.row(4))
        write(&t, "\u{1B}[?1049h")
        t.screen.scrollbackLimit = 5  // 1 2 go: 3...7 stay
        write(&t, "\u{1B}[?1049l")
        XCTAssertEqual(t.screen.viewportText, "5\n6\n7", "the same rows, not the output")

        t.screen.scrollViewport(.row(0))  // 3 4 5
        write(&t, "\u{1B}[?1049h")
        t.screen.scrollbackLimit = 2      // 3 4 5 go: 6 7 stay
        write(&t, "\u{1B}[?1049l")
        XCTAssertEqual(t.screen.viewportTop, 0, "a pinned row that went stays at the top")
        XCTAssertEqual(t.screen.viewportText, "6\n7\n8")

        t.screen.scrollViewport(.row(0))
        write(&t, "\u{1B}[?1049h\u{1B}[3J\u{1B}[?1049l")
        XCTAssertTrue(t.screen.viewportIsActive, "no history left: it follows the output")
    }

    func testDeltaPrompt() {
        let prompt = "\u{1B}]133;A\u{7}"
        let output = "\u{1B}]133;C\u{7}"
        // Rows: 0 "$ a", 1 o1, 2 o2, 3 "$ b", 4 o3, 5 o4, 6 "$ c"; the grid shows rows 5 and 6.
        var t = terminal(prompt + "$ a" + output + "\r\no1\r\no2\r\n" + prompt + "$ b" + output + "\r\no3\r\no4\r\n"
                         + prompt + "$ c", rows: 2)
        XCTAssertEqual(t.screen.viewportTop, 5)
        t.screen.scrollViewport(.deltaPrompt(-1))
        XCTAssertEqual(t.screen.viewportText, "$ b\no3")
        t.screen.scrollViewport(.deltaPrompt(-1))
        XCTAssertEqual(t.screen.viewportText, "$ a\no1")
        t.screen.scrollViewport(.deltaPrompt(-1))
        XCTAssertEqual(t.screen.viewportTop, 0, "no prompt above: it stays")
        t.screen.scrollViewport(.deltaPrompt(1))
        XCTAssertEqual(t.screen.viewportTop, 3)
        t.screen.scrollViewport(.deltaPrompt(2))
        XCTAssertTrue(t.screen.viewportIsActive, "the last prompt is on the grid: follows the output")
        t.screen.scrollViewport(.deltaPrompt(-5))
        XCTAssertEqual(t.screen.viewportTop, 0, "as far as there are prompts")
    }

    func testSelectionRowsFollowTheViewport() {
        var t = terminal(lines(1...10))
        t.screen.selection = VTSelection(start: .init(row: 1, column: 0), end: .init(row: 2, column: 0))
        XCTAssertTrue(VTSession.selectionRows(of: t.screen).isEmpty, "not in the grid")
        t.screen.scrollViewport(.row(1))
        XCTAssertEqual(VTSession.selectionRows(of: t.screen).map(\.row), [0, 1])
    }

    func testScrollWheelDeltas() {
        var wheel = VTScrollWheel()
        // A discrete tick: at least one tick, three rows.
        XCTAssertTrue(wheel.deltas(x: 0, y: 0.1, precise: false, cellWidth: 8, cellHeight: 16) == (0, 3))
        XCTAssertTrue(wheel.deltas(x: 0, y: -2, precise: false, cellWidth: 8, cellHeight: 16) == (0, -6))
        // Precise deltas are pixels, kept until they make a row.
        XCTAssertTrue(wheel.deltas(x: 0, y: 10, precise: true, cellWidth: 8, cellHeight: 16) == (0, 0))
        XCTAssertTrue(wheel.deltas(x: 0, y: 10, precise: true, cellWidth: 8, cellHeight: 16) == (0, 1))
        XCTAssertTrue(wheel.deltas(x: 0, y: 40, precise: true, cellWidth: 8, cellHeight: 16) == (0, 2))
        // Horizontal: discrete rounded, precise per cell width.
        XCTAssertTrue(wheel.deltas(x: 1.6, y: 0, precise: false, cellWidth: 8, cellHeight: 16) == (2, 0))
        XCTAssertTrue(wheel.deltas(x: -9, y: 0, precise: true, cellWidth: 8, cellHeight: 16) == (-1, 0))
    }

    func testAlternateScrollMode() {
        var t = terminal("")
        XCTAssertTrue(t.alternateScroll, "on by default, as libghostty")
        write(&t, "\u{1B}[?1007l")
        XCTAssertFalse(t.alternateScroll)
        write(&t, "\u{1B}[?1007h")
        XCTAssertTrue(t.alternateScroll)
    }
}

#if os(macOS)
/// The session's viewport: reading, the scrollbar and the mouse's cells follow it.
final class VTSessionViewportTests: XCTestCase {
    func testReadingAndSelectingFollowTheViewport() throws {
        let output = (1...6).map { "line \($0)" }.joined(separator: "\r\n") + "\r\nend"
        let pty = try VTPTY(executable: "/bin/sh", arguments: ["sh", "-c", "printf '%s' \"$1\"; sleep 2", "sh", output],
                            environment: ["PATH=/usr/bin:/bin"], workingDirectory: nil,
                            size: VTPTYSize(rows: 4, columns: 10))
        let session = VTSession(pty: pty, rows: 4, columns: 10, delegateQueue: DispatchQueue(label: "test.viewport"))
        session.start()
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline, !session.scrollbackText(maxLines: 100).contains("end") { usleep(20_000) }

        XCTAssertTrue(session.viewportCursorPosition! == (3, 3))
        XCTAssertTrue(session.scrollViewport(.deltaRow(-2)))
        XCTAssertFalse(session.scrollViewport(.deltaRow(0)))
        XCTAssertEqual(session.visibleText(), "line 2\nline 3\nline 4\nline 5")
        XCTAssertEqual(session.visibleStyledRows().map(\.text), ["line 2", "line 3", "line 4", "line 5"])
        XCTAssertEqual(session.scrollbar(), TerminalScrollbar(total: 7, offset: 1, rows: 4, pruned: 0))
        XCTAssertEqual(session.historyRows(maxRows: 5), ["line 1"], "the rows above the viewport")
        XCTAssertEqual(session.historyStyledRows(maxRows: 5).map(\.text), ["line 1"])
        XCTAssertNil(session.viewportCursorPosition, "the cursor's row is below the viewport")
        XCTAssertTrue(session.cursorPosition == (3, 3))

        // Viewport row 0 is screen row 1 ("line 2").
        XCTAssertTrue(session.selectWordUnlessSelected(viewport: VTSelection.Point(row: 0, column: 0)))
        XCTAssertEqual(session.selectionText(), "line")
        XCTAssertEqual(session.selection?.start.row, 1)
        XCTAssertEqual(session.visibleSelection().map(\.row), [0])

        XCTAssertEqual(session.wheelTarget, .viewport)
        session.paste("")
        XCTAssertTrue(session.viewportIsActive, "a paste goes back to the output")
        XCTAssertEqual(session.visibleSelection().map(\.row), [], "the selection is above the viewport now")
        session.close()
    }
}
#endif
