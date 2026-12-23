import XCTest
@testable import CmdsCore

final class VTResizeTests: XCTestCase {
    @discardableResult
    private func feed(_ t: inout VTTerminal, _ text: String) -> [VTEvent] { t.feed(Array(text.utf8)) }

    private func assertWhole(_ s: VTScreen, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(s.grid.count, s.rows, file: file, line: line)
        XCTAssertEqual(s.inactive.grid.count, s.rows, file: file, line: line)
        for row in s.grid + s.inactive.grid + Array(s.scrollback) {
            XCTAssertEqual(row.cells.count, s.columns, file: file, line: line)
            for (c, cell) in row.cells.enumerated() {
                if cell.isWideTail { XCTAssertTrue(c > 0 && row.cells[c - 1].width == 2, file: file, line: line) }
                if cell.width == 2 { XCTAssertTrue(c + 1 < row.cells.count && row.cells[c + 1].isWideTail, file: file, line: line) }
            }
        }
        XCTAssertTrue((0..<s.rows).contains(s.cursorRow) && (0..<s.columns).contains(s.cursorColumn), file: file, line: line)
        XCTAssertLessThanOrEqual(s.scrollback.count, s.scrollbackLimit, file: file, line: line)
    }

    func testScrollbackRingKeepsTheNewest() {
        var ring = VTScrollback(limit: 3)
        for i in 0..<10 {
            var row = VTRow(columns: 1)
            row.cells[0].text = "\(i)"
            ring.append(row)
        }
        XCTAssertEqual(ring.map(\.text), ["7", "8", "9"])
        ring.setLimit(2)
        XCTAssertEqual(ring.map(\.text), ["8", "9"])
        ring.setLimit(0)
        XCTAssertTrue(ring.isEmpty)
    }

    func testSameSizeDoesNothing() {
        var t = VTTerminal(rows: 3, columns: 5)
        feed(&t, "abcdefg")
        let before = t.screen.grid
        t.resize(rows: 3, columns: 5)
        XCTAssertEqual(t.screen.grid, before)
        XCTAssertTrue(t.screen.pendingWrap == false || t.screen.cursorColumn == 1)
    }

    func testReflowNarrowerAndBack() {
        var t = VTTerminal(rows: 4, columns: 10)
        feed(&t, "abcdefgh\r\nxy")
        t.resize(rows: 4, columns: 4)
        XCTAssertEqual(t.screen.text, "abcd\nefgh\nxy\n")
        XCTAssertEqual(t.screen.cursorRow, 2)
        XCTAssertEqual(t.screen.cursorColumn, 2)
        t.resize(rows: 4, columns: 10)
        XCTAssertEqual(t.screen.text, "abcdefgh\nxy\n\n")
        XCTAssertEqual(t.screen.cursorRow, 1)
        XCTAssertEqual(t.screen.cursorColumn, 2)
        assertWhole(t.screen)
    }

    func testWideCharactersStayWhole() {
        var t = VTTerminal(rows: 3, columns: 6)
        feed(&t, "a日本語")
        t.resize(rows: 3, columns: 4)
        XCTAssertEqual(t.screen.grid[0].text, "a日")
        XCTAssertEqual(t.screen.grid[1].text, "本語")
        assertWhole(t.screen)
        t.resize(rows: 3, columns: 1)
        XCTAssertEqual(t.screen.columns, 2, "at least 2 columns, so a wide character always fits")
        assertWhole(t.screen)
        t.resize(rows: 3, columns: 8)
        XCTAssertEqual(t.screen.grid[0].text, "a日本語", "wide characters come back whole")
        assertWhole(t.screen)
    }

    func testSizeIsBounded() {
        var t = VTTerminal(rows: 2, columns: 4)
        t.resize(rows: 1_000_000, columns: 1_000_000)
        XCTAssertEqual(t.screen.rows, VTScreen.maxRows)
        XCTAssertEqual(t.screen.columns, VTScreen.maxColumns)
    }

    func testPendingWrapMovesWithTheCursor() {
        // Widening: the next character goes after the last one.
        var t = VTTerminal(rows: 5, columns: 10)
        feed(&t, "0123456789")
        t.resize(rows: 5, columns: 20)
        feed(&t, "A")
        XCTAssertEqual(t.screen.grid[0].text, "0123456789A")
        // Narrowing.
        var u = VTTerminal(rows: 5, columns: 10)
        feed(&u, "0123456789")
        u.resize(rows: 5, columns: 6)
        feed(&u, "A")
        XCTAssertEqual(u.screen.grid[0].text, "012345")
        XCTAssertEqual(u.screen.grid[1].text, "6789A")
        // Narrowing onto a row boundary: still pending.
        var w = VTTerminal(rows: 5, columns: 10)
        feed(&w, "0123456789")
        w.resize(rows: 5, columns: 5)
        XCTAssertTrue(w.screen.pendingWrap)
        feed(&w, "A")
        XCTAssertEqual(w.screen.grid[1].text, "56789")
        XCTAssertEqual(w.screen.grid[2].text, "A")
        // Height only.
        var v = VTTerminal(rows: 5, columns: 10)
        feed(&v, "0123456789")
        v.resize(rows: 6, columns: 10)
        feed(&v, "A")
        XCTAssertEqual(v.screen.grid[0].text, "0123456789")
        XCTAssertEqual(v.screen.grid[1].text, "A")
        // The saved cursor's pending wrap too.
        var x = VTTerminal(rows: 5, columns: 10)
        feed(&x, "0123456789\u{1B}7")
        x.resize(rows: 5, columns: 20)
        feed(&x, "\u{1B}8A")
        XCTAssertEqual(x.screen.grid[0].text, "0123456789A")
    }

    /// Fewer rows: the bottom ones stay, whatever row the cursor is on.
    func testAlternateScreenKeepsItsBottomRows() {
        var t = VTTerminal(rows: 5, columns: 10)
        feed(&t, "\u{1B}[?1049h\u{1B}[1;1Hr0\u{1B}[2;1Hr1\u{1B}[3;1Hr2\u{1B}[4;1Hr3\u{1B}[5;1Hr4\u{1B}[2;1H")
        t.resize(rows: 2, columns: 10)
        XCTAssertEqual(t.screen.grid.map(\.text), ["r3", "r4"])
        XCTAssertEqual(t.screen.cursorRow, 0)
        assertWhole(t.screen)
    }

    func testPrimaryUnderModeFortySevenKeepsItsBottomRows() {
        var t = VTTerminal(rows: 6, columns: 10)
        for i in 0..<6 { feed(&t, "p\(i)" + (i < 5 ? "\r\n" : "")) }
        feed(&t, "\u{1B}[?1047h\u{1B}[H")
        t.resize(rows: 3, columns: 10)
        feed(&t, "\u{1B}[?1047l")
        XCTAssertEqual(t.screen.grid.map(\.text), ["p3", "p4", "p5"])
        XCTAssertEqual(t.screen.scrollback.map(\.text), ["p0", "p1", "p2"])
    }

    func testBlankCellsBeforeTheCursorAreWrapped() {
        var t = VTTerminal(rows: 5, columns: 80)
        feed(&t, "hello\u{1B}[1;71H")
        t.resize(rows: 5, columns: 20)
        XCTAssertEqual(t.screen.grid[0].text, "hello")
        XCTAssertEqual(t.screen.grid.map(\.wrapped), [true, true, true, false, false])
        XCTAssertEqual(t.screen.cursorRow, 3)
        XCTAssertEqual(t.screen.cursorColumn, 10)
    }

    func testTabStopsAreKeptAtTheSameWidth() {
        var t = VTTerminal(rows: 4, columns: 20)
        feed(&t, "\u{1B}[3g\u{1B}[5G\u{1B}H\u{1B}[1G")
        t.resize(rows: 5, columns: 20)
        feed(&t, "\tx")
        XCTAssertEqual(t.screen.grid[0].text, "    x")
        // Another width sets them anew.
        t.resize(rows: 5, columns: 40)
        feed(&t, "\r\n\t\tx")
        XCTAssertEqual(t.screen.grid[1].text, String(repeating: " ", count: 16) + "x")
    }

    func testAlternateRowsOfAnotherWidthDoNotWrap() {
        var t = VTTerminal(rows: 5, columns: 10)
        feed(&t, "\u{1B}[?1049h0123456789abcde")
        XCTAssertTrue(t.screen.grid[0].wrapped)
        t.resize(rows: 5, columns: 20)
        XCTAssertFalse(t.screen.grid[0].wrapped)
    }

    /// Without a history SU above other rows deletes lines, so none of them goes on in the next.
    func testScrollingUpAboveOtherRowsEndsLinesWithoutAHistory() {
        var t = VTTerminal(rows: 6, columns: 8, scrollbackLimit: 0)
        feed(&t, "\u{1B}[2;1HW1-------------\u{1B}[1;3r\u{1B}[3;3H\u{1B}[1S")
        XCTAssertEqual(t.screen.grid[0].text, "W1------")
        XCTAssertFalse(t.screen.grid[0].wrapped)
        t.resize(rows: 6, columns: 20)
        XCTAssertEqual(t.screen.grid.prefix(2).map(\.text), ["W1------", "-------"])
    }

    /// Text as wide as the screen with the cursor after it: a line feed there ends the line, also for later resizes. (In
    /// libghostty the next line is joined to it.)
    func testALineFeedAfterAFullRowEndsTheLine() {
        for (output, expected) in [("\r\nout", ["$ make test-all", "out", ""]), ("\r\n\r\nx", ["$ make test-all", "", "x"])] {
            var t = VTTerminal(rows: 5, columns: 20)
            feed(&t, "$ make test-all")
            t.resize(rows: 5, columns: 15)
            feed(&t, output)
            t.resize(rows: 5, columns: 20)
            XCTAssertEqual(t.screen.grid.prefix(3).map(\.text), expected)
            XCTAssertFalse(t.screen.grid[0].wrapped)
        }
    }

    func testAnErasedEdgeEndsTheLine() {
        var t = VTTerminal(rows: 5, columns: 5)
        feed(&t, "abcdあ\u{1B}[1;5H\u{1B}[41m\u{1B}[1X\u{1B}[0m\u{1B}[2;3H")
        t.resize(rows: 5, columns: 10)
        XCTAssertEqual(t.screen.grid[0].cells[4].style.background, .indexed(1))
        XCTAssertEqual(t.screen.grid.prefix(2).map(\.text), ["abcd", "あ"])
    }

    func testScreenStartAfterAnErasedContinuation() {
        var t = VTTerminal(rows: 2, columns: 4)
        // Scrollback "aaaa", "bbbb" (both soft-wrapped); the screen's first row, their continuation, is erased.
        feed(&t, "aaaabbbbcccc\r\n\u{1B}[1;1H\u{1B}[2K\u{1B}[2;1Hcc")
        XCTAssertEqual(t.screen.scrollback.map(\.text), ["aaaa", "bbbb"])
        t.resize(rows: 4, columns: 4)
        // The cursor was on the last row, so the new rows are the scrollback's.
        XCTAssertEqual(t.screen.scrollback.map(\.text), [])
        XCTAssertEqual(t.screen.grid.map(\.text), ["aaaa", "bbbb", "", "cc"])
        assertWhole(t.screen)
    }

    func testReflowIsBoundedByTheScrollbackLimit() {
        var t = VTTerminal(rows: 3, columns: 80, scrollbackLimit: 50)
        for i in 0..<500 { feed(&t, String(repeating: "x", count: 70) + "\(i)\r\n") }
        t.resize(rows: 3, columns: 7)
        XCTAssertLessThanOrEqual(t.screen.scrollback.count, 50)
        assertWhole(t.screen)
    }

    func testRandomResizesKeepEverythingWhole() {
        var rng = SeededGenerator(seed: 1047)
        var t = VTTerminal(rows: 6, columns: 10, scrollbackLimit: 40)
        let pieces = ["abc", "日本", "\r\n", "\u{1B}[?1049h", "\u{1B}[?1049l", "\u{1B}[?47h", "\u{1B}[?47l", "\u{1B}7",
                      "\u{1B}8", "\u{1B}[2;4r", "\u{1B}[H", "\u{1B}[J", "🙂", "\u{2764}\u{FE0F}", "\t", "e\u{0301}"]
        for _ in 0..<2_000 {
            if rng.next() % 4 == 0 {
                t.resize(rows: Int(rng.next() % 9), columns: Int(rng.next() % 14))
            } else {
                feed(&t, pieces[Int(rng.next() % UInt64(pieces.count))])
            }
            assertWhole(t.screen)
        }
    }
}
