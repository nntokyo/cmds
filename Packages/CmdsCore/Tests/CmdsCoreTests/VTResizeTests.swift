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
        assertWhole(t.screen)
    }

    func testShrinkingTrimsBlankRowsBelowTheCursorFirst() {
        var t = VTTerminal(rows: 6, columns: 5)
        feed(&t, "1\r\n2")
        t.resize(rows: 3, columns: 5)
        XCTAssertEqual(t.screen.text, "1\n2\n")
        XCTAssertTrue(t.screen.scrollback.isEmpty)
        // With text to the bottom, the top rows go to the scrollback and the cursor's row stays.
        var u = VTTerminal(rows: 4, columns: 5)
        feed(&u, "1\r\n2\r\n3\r\n4")
        u.resize(rows: 2, columns: 5)
        XCTAssertEqual(u.screen.text, "3\n4")
        XCTAssertEqual(u.screen.scrollback.map(\.text), ["1", "2"])
        XCTAssertEqual(u.screen.cursorRow, 1)
        // The cursor at the top with text below: the cursor's row is kept.
        var v = VTTerminal(rows: 4, columns: 5)
        feed(&v, "\u{1B}[4;1Hbottom\u{1B}[1;1H")
        v.resize(rows: 2, columns: 5)
        XCTAssertEqual(v.screen.cursorRow, 0)
        assertWhole(v.screen)
    }

    func testAlternateScreenResizedWithoutReflowAndPrimaryWithIt() {
        // The old crash: resize on the alternate screen, then leave it.
        var t = VTTerminal(rows: 5, columns: 10)
        feed(&t, "primary text\u{1B}[?1049h\u{1B}[2;1Halt")
        t.resize(rows: 3, columns: 4)
        assertWhole(t.screen)
        feed(&t, "\u{1B}[?1049l")
        assertWhole(t.screen)
        XCTAssertFalse(t.screen.onAlternateScreen)
        XCTAssertTrue(t.screen.text.contains("prim") || t.screen.scrollback.map(\.text).joined().contains("prim"))
        // Grow while on the alternate screen, then leave.
        feed(&t, "\u{1B}[?1049h")
        t.resize(rows: 8, columns: 20)
        feed(&t, "\u{1B}[?1049l")
        assertWhole(t.screen)
    }

    func testSavedCursorMovesWithItsText() {
        var t = VTTerminal(rows: 4, columns: 10)
        feed(&t, "abcdefgh\u{1B}7\r\n")
        t.resize(rows: 4, columns: 4)
        feed(&t, "\u{1B}8")
        // The saved point was just after "h" (column 8): at 4 columns that is the start of row 2.
        XCTAssertEqual(t.screen.grid[1].text, "efgh")
        XCTAssertEqual(t.screen.cursorRow, 2)
        XCTAssertEqual(t.screen.cursorColumn, 0)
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
