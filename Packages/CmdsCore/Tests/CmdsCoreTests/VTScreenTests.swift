import XCTest
@testable import CmdsCore

extension VTScreen {
    /// Characters as a program prints them; their widths come from the tables.
    mutating func print(_ text: String, width _: Int) { for scalar in text.unicodeScalars { printScalar(scalar) } }
}

final class VTScreenTests: XCTestCase {
    private func write(_ screen: inout VTScreen, _ text: String) {
        for character in text {
            let s = String(character)
            screen.print(s, width: s.unicodeScalars.first.map { $0.value >= 0x1100 ? 2 : 1 } ?? 1)
        }
    }

    // MARK: Parameters

    func testExplicitZeroReadsAsOne() {
        XCTAssertEqual(VTParameters.count([[0]], 0), 1)
        XCTAssertEqual(VTParameters.count([[-1]], 0), 1)
        XCTAssertEqual(VTParameters.count([], 0), 1)
        XCTAssertEqual(VTParameters.count([[5], [0]], 1), 1)
        XCTAssertEqual(VTParameters.count([[7, 2]], 0), 7)
        // Selectors keep 0.
        XCTAssertEqual(VTParameters.selector([[0]], 0, default: 0), 0)
        XCTAssertEqual(VTParameters.selector([[-1]], 0, default: 2), 2)
        XCTAssertEqual(VTParameters.selector([[3]], 0), 3)
    }

    // MARK: Pending wrap

    func testPendingWrapThenWrap() {
        var screen = VTScreen(rows: 3, columns: 4)
        write(&screen, "abcd")
        XCTAssertTrue(screen.pendingWrap)
        XCTAssertEqual(screen.cursorColumn, 3)
        write(&screen, "e")
        XCTAssertEqual(screen.text, "abcd\ne\n")
        XCTAssertTrue(screen.grid[0].wrapped)
    }

    func testNoWrapWithoutAutowrap() {
        var screen = VTScreen(rows: 2, columns: 4)
        screen.setAutowrap(false)
        write(&screen, "abcdef")
        XCTAssertEqual(screen.text, "abcf\n")
        // A wide character that does not fit is dropped.
        screen.moveTo(row: 1, column: 3)
        write(&screen, "日")
        XCTAssertEqual(screen.grid[1].text, "")
    }

    func testAPendingWrapGoesByTheModeOfTheNextCharacter() {
        var screen = VTScreen(rows: 2, columns: 4)
        write(&screen, "abcd")
        screen.setAutowrap(false)
        write(&screen, "x")
        XCTAssertEqual(screen.text, "abcx\n")
        screen.setAutowrap(true)
        write(&screen, "y")
        XCTAssertEqual(screen.text, "abcx\ny")
    }

    func testBackspaceEndsAPendingWrapAndATabKeepsIt() {
        var screen = VTScreen(rows: 2, columns: 4)
        write(&screen, "abcd")
        screen.cursorBackward(1)
        XCTAssertFalse(screen.pendingWrap)
        XCTAssertEqual(screen.cursorColumn, 2)
        write(&screen, "X")
        XCTAssertEqual(screen.text, "abXd\n")

        var tabbed = VTScreen(rows: 2, columns: 4)
        write(&tabbed, "abcd")
        tabbed.tab()
        write(&tabbed, "Y")
        XCTAssertEqual(tabbed.text, "abcd\nY")
    }

    func testRestoreCursorKeepsPendingWrapOnlyOnSameColumn() {
        var screen = VTScreen(rows: 2, columns: 4)
        write(&screen, "abcd")
        screen.saveCursor()
        screen.moveTo(row: 1, column: 0)
        screen.restoreCursor()
        XCTAssertTrue(screen.pendingWrap)

        var other = VTScreen(rows: 2, columns: 4)
        other.saveCursor() // column 0, no wrap
        write(&other, "abcd")
        other.restoreCursor()
        XCTAssertFalse(other.pendingWrap)
        XCTAssertEqual(other.cursorColumn, 0)
    }

    func testInsertBlanksClearsPendingWrap() {
        var screen = VTScreen(rows: 2, columns: 4)
        write(&screen, "abcd")
        screen.insertBlanks(1)
        XCTAssertFalse(screen.pendingWrap)
        XCTAssertEqual(screen.text, "abc\n")
    }

    // MARK: Cursor and margins

    func testCursorUpDownOneSidedMargins() {
        var screen = VTScreen(rows: 10, columns: 4)
        screen.setScrollRegion(top: 3, bottom: 6) // rows 2…5
        // Below the region: up stops at the top margin, down at the last row.
        screen.moveTo(row: 8, column: 0)
        screen.cursorUp(20)
        XCTAssertEqual(screen.cursorRow, 2)
        screen.moveTo(row: 8, column: 0)
        screen.cursorDown(20)
        XCTAssertEqual(screen.cursorRow, 9)
        // Above the region: down stops at the bottom margin, up at row 0.
        screen.moveTo(row: 0, column: 0)
        screen.cursorDown(20)
        XCTAssertEqual(screen.cursorRow, 5)
        screen.moveTo(row: 1, column: 0)
        screen.cursorUp(20)
        XCTAssertEqual(screen.cursorRow, 0)
    }

    func testZeroCountsMoveOne() {
        var screen = VTScreen(rows: 5, columns: 10)
        screen.moveTo(row: 2, column: 5)
        screen.cursorUp(0)
        XCTAssertEqual(screen.cursorRow, 1)
        screen.cursorDown(0)
        XCTAssertEqual(screen.cursorRow, 2)
        screen.cursorForward(0)
        XCTAssertEqual(screen.cursorColumn, 6)
        screen.cursorBackward(0)
        XCTAssertEqual(screen.cursorColumn, 5)
    }

    func testOriginModeIsRelativeToRegion() {
        var screen = VTScreen(rows: 10, columns: 10)
        screen.setScrollRegion(top: 3, bottom: 6)
        screen.setOrigin(true)
        XCTAssertEqual(screen.cursorRow, 2)
        screen.moveTo(row: 50, column: 0)
        XCTAssertEqual(screen.cursorRow, 5)
    }

    func testTabsWithHugeCountStopEarly() {
        var screen = VTScreen(rows: 2, columns: 30)
        screen.tab()
        XCTAssertEqual(screen.cursorColumn, 8)
        screen.tab(65_535)
        XCTAssertEqual(screen.cursorColumn, 29)
        screen.backTab(1)
        XCTAssertEqual(screen.cursorColumn, 24)
        screen.backTab(65_535)
        XCTAssertEqual(screen.cursorColumn, 0)
        screen.moveTo(row: 0, column: 3)
        screen.setTabStop()
        screen.moveTo(row: 0, column: 0)
        screen.tab()
        XCTAssertEqual(screen.cursorColumn, 3)
        screen.clearTabStops(all: true)
        screen.tab()
        XCTAssertEqual(screen.cursorColumn, 29)
    }

    // MARK: Wide characters

    func testEditsNeverLeaveHalfAWideCharacter() {
        // Erase over the tail.
        var screen = VTScreen(rows: 1, columns: 6)
        write(&screen, "a日b")
        screen.moveTo(row: 0, column: 2)
        screen.eraseCharacters(1)
        XCTAssertEqual(screen.grid[0].text, "a  b")
        XCTAssertFalse(screen.grid[0].cells.contains { $0.isWideTail })

        // Delete the head: the tail must not shift into place alone.
        screen = VTScreen(rows: 1, columns: 6)
        write(&screen, "日本")
        screen.moveTo(row: 0, column: 0)
        screen.deleteCharacters(1)
        XCTAssertEqual(screen.grid[0].text, " 本")
        assertNoHalves(screen)

        // Insert pushes a wide character over the edge: its head must not stay alone at the last column.
        screen = VTScreen(rows: 1, columns: 4)
        write(&screen, "ab日")
        screen.moveTo(row: 0, column: 0)
        screen.insertBlanks(1)
        XCTAssertEqual(screen.grid[0].text, " ab")
        assertNoHalves(screen)

        // EL from the middle of a wide character.
        screen = VTScreen(rows: 1, columns: 6)
        write(&screen, "日本")
        screen.moveTo(row: 0, column: 3)
        screen.eraseLine(0)
        XCTAssertEqual(screen.grid[0].text, "日")
        screen = VTScreen(rows: 1, columns: 6)
        write(&screen, "日本")
        screen.moveTo(row: 0, column: 2)
        screen.eraseLine(1)
        XCTAssertEqual(screen.grid[0].text, "")
        assertNoHalves(screen)

        // Printing over the tail blanks the head.
        screen = VTScreen(rows: 1, columns: 6)
        write(&screen, "日")
        screen.moveTo(row: 0, column: 1)
        write(&screen, "x")
        XCTAssertEqual(screen.grid[0].text, " x")
        assertNoHalves(screen)
    }

    func testWideCharacterAtLastColumnWraps() {
        var screen = VTScreen(rows: 2, columns: 3)
        write(&screen, "ab日")
        XCTAssertEqual(screen.text, "ab\n日")
        XCTAssertTrue(screen.grid[0].wrapped)
    }

    // MARK: Scrolling

    func testScrollbackFromARegionAtTheTop() {
        var screen = VTScreen(rows: 4, columns: 4)
        write(&screen, "1")
        // A region below a top status line feeds no scrollback, and the status line stays.
        screen.setScrollRegion(top: 2, bottom: 4) // rows 1…3
        screen.moveTo(row: 3, column: 0)
        for _ in 0..<5 { screen.newLine() }
        XCTAssertTrue(screen.scrollback.isEmpty)
        XCTAssertEqual(screen.grid[0].text, "1")
        // A region above a bottom status line does, as in libghostty: what leaves the top is history.
        screen.setScrollRegion(top: 1, bottom: 3) // rows 0…2
        screen.moveTo(row: 2, column: 0)
        screen.newLine()
        XCTAssertEqual(screen.scrollback.map(\.text), ["1"])
        // The full screen does.
        screen.setScrollRegion(top: 0, bottom: 0)
        screen.moveTo(row: 0, column: 0)
        write(&screen, "2")
        screen.moveTo(row: 3, column: 0)
        screen.newLine()
        XCTAssertEqual(screen.scrollback.map(\.text), ["1", "2"])
    }

    func testScrollbackIsBounded() {
        var screen = VTScreen(rows: 2, columns: 4, scrollbackLimit: 3)
        for i in 0..<10 {
            write(&screen, "\(i)")
            screen.newLine(); screen.carriageReturn()
        }
        XCTAssertEqual(screen.scrollback.map(\.text), ["6", "7", "8"])
    }

    func testInsertAndDeleteLinesStayInRegion() {
        var screen = VTScreen(rows: 4, columns: 2)
        for (i, t) in ["a", "b", "c", "d"].enumerated() {
            screen.moveTo(row: i, column: 0)
            write(&screen, t)
        }
        screen.setScrollRegion(top: 2, bottom: 3) // rows 1…2
        screen.moveTo(row: 0, column: 1)
        screen.insertLines(1) // above the region: nothing
        XCTAssertEqual(screen.text, "a\nb\nc\nd")
        screen.moveTo(row: 1, column: 1)
        screen.insertLines(5)
        XCTAssertEqual(screen.text, "a\n\n\nd")
        screen.deleteLines(1)
        XCTAssertEqual(screen.text, "a\n\n\nd")
        // Outside the region: nothing.
        screen.moveTo(row: 3, column: 0)
        screen.insertLines(1)
        XCTAssertEqual(screen.text, "a\n\n\nd")
    }

    func testRepeatIsBounded() {
        var screen = VTScreen(rows: 3, columns: 4)
        write(&screen, "x")
        screen.repeatLast(65_535)
        // A screenful (12 cells) and 1024 more, not all of them.
        XCTAssertEqual((screen.scrollback.map(\.text) + screen.grid.map(\.text)).joined().count, 1 + 12 + 1024)
    }

    // MARK: Review cases

    func testHugeCountsDoNotOverflow() {
        var screen = VTScreen(rows: 5, columns: 5)
        screen.moveTo(row: 1, column: 1)
        screen.cursorDown(Int.max)
        XCTAssertEqual(screen.cursorRow, 4)
        screen.cursorForward(Int.max)
        XCTAssertEqual(screen.cursorColumn, 4)
        screen.cursorUp(Int.max)
        screen.cursorBackward(Int.max)
        XCTAssertEqual(screen.cursorRow, 0)
        XCTAssertEqual(screen.cursorColumn, 0)
        screen.moveTo(row: 0, column: 1)
        screen.eraseCharacters(Int.max)
        screen.insertBlanks(Int.max)
        screen.deleteCharacters(Int.max)
        screen.scrollUp(Int.max)
        screen.scrollDown(Int.max)
        screen.insertLines(Int.max)
        screen.deleteLines(Int.max)
        screen.repeatLast(Int.max)
        screen.tab(Int.max)
        screen.backTab(Int.max)
        screen.setScrollRegion(top: 2, bottom: 5)
        screen.setOrigin(true)
        screen.moveTo(row: Int.max, column: Int.max)
        XCTAssertEqual(screen.cursorRow, 4)
        screen.moveTo(row: Int.min, column: Int.min)
        XCTAssertEqual(screen.cursorRow, 1)
        screen.setScrollRegion(top: Int.max, bottom: Int.max)
        screen.setScrollRegion(top: Int.min, bottom: Int.min)
    }

    func testNegativeScrollbackLimitCountsAsZero() {
        var screen = VTScreen(rows: 2, columns: 4, scrollbackLimit: -5)
        screen.scrollbackLimit = Int.min
        XCTAssertEqual(screen.scrollbackLimit, 0)
        screen.scrollUp(1)
        XCTAssertTrue(screen.scrollback.isEmpty)
    }

    func testDeleteAcrossTwoWideCharactersBlanksBoth() {
        var screen = VTScreen(rows: 1, columns: 4)
        var red = VTStyle(); red.background = .indexed(1)
        var blue = VTStyle(); blue.background = .indexed(4)
        screen.setStyle(red); screen.print("漢", width: 2)
        screen.setStyle(blue); screen.print("字", width: 2)
        screen.setStyle(VTStyle())
        screen.moveTo(row: 0, column: 1)
        screen.deleteCharacters(2)
        XCTAssertEqual(screen.grid[0].text, "")
        XCTAssertFalse(screen.grid[0].cells.contains { $0.width != 1 })
    }

    func testWideCharacterWrapBlanksTheLastColumn() {
        var screen = VTScreen(rows: 2, columns: 4)
        write(&screen, "1234")
        screen.carriageReturn()
        write(&screen, "abc日")
        XCTAssertEqual(screen.text, "abc\n日")
    }

    func testARestoredCursorKeepsItsRow() {
        var screen = VTScreen(rows: 10, columns: 10)
        screen.setScrollRegion(top: 5, bottom: 8)
        screen.setOrigin(true)
        screen.saveCursor()
        screen.setScrollRegion(top: 1, bottom: 3)
        screen.restoreCursor()
        XCTAssertEqual(screen.cursorRow, 4, "also outside a region set since")
    }

    func testMarkAtLastColumnWithoutAutowrap() {
        var screen = VTScreen(rows: 1, columns: 4)
        screen.setAutowrap(false)
        write(&screen, "abcd")
        screen.print("\u{0301}", width: 0)
        XCTAssertEqual(screen.grid[0].cells[3].text, "d\u{0301}")
        XCTAssertEqual(screen.grid[0].cells[2].text, "c")
    }

    func testInsertAndDeleteCharactersClearTheSoftWrap() {
        var screen = VTScreen(rows: 2, columns: 4)
        write(&screen, "abcde")
        XCTAssertTrue(screen.grid[0].wrapped)
        screen.moveTo(row: 0, column: 0)
        screen.deleteCharacters(2)
        XCTAssertFalse(screen.grid[0].wrapped)
    }

    func testScrollbackEraseKeepsPendingWrap() {
        var screen = VTScreen(rows: 2, columns: 4)
        write(&screen, "abcd")
        screen.eraseDisplay(3)
        screen.eraseDisplay(99)
        screen.eraseLine(99)
        XCTAssertTrue(screen.pendingWrap)
        write(&screen, "e")
        XCTAssertEqual(screen.text, "abcd\ne")
    }

    // MARK: Random input

    func testRandomOperationsKeepTheGridWhole() {
        var rng = SeededGenerator(seed: 1047)
        var screen = VTScreen(rows: 7, columns: 9, scrollbackLimit: 20)
        let texts = ["a", "日", "🙂", "\u{0301}", "b"]
        for _ in 0..<20_000 {
            let n = Int(rng.next() % 4)
            switch rng.next() % 24 {
            case 0, 1, 2, 3, 4, 5:
                let t = texts[Int(rng.next() % UInt64(texts.count))]
                screen.print(t, width: t == "\u{0301}" ? 0 : (t == "a" || t == "b" ? 1 : 2))
            case 6: screen.newLine()
            case 7: screen.reverseIndex()
            case 8: screen.carriageReturn()
            case 9: screen.cursorBackward(1)
            case 10: screen.tab(n)
            case 11: screen.backTab(n)
            case 12: screen.moveTo(row: Int(rng.next() % 12) - 2, column: Int(rng.next() % 12) - 2)
            case 13: screen.cursorUp(n); screen.cursorForward(n)
            case 14: screen.cursorDown(n); screen.cursorBackward(n)
            case 15: screen.eraseLine(n)
            case 16: screen.eraseDisplay(n)
            case 17: screen.eraseCharacters(n)
            case 18: screen.insertBlanks(n)
            case 19: screen.deleteCharacters(n)
            case 20: if n % 2 == 0 { screen.insertLines(n) } else { screen.deleteLines(n) }
            case 21: screen.setScrollRegion(top: Int(rng.next() % 8), bottom: Int(rng.next() % 8))
            case 22: n == 0 ? screen.saveCursor() : screen.restoreCursor()
            default:
                screen.setAutowrap(rng.next() % 4 != 0)
                screen.setInsert(rng.next() % 5 == 0)
                screen.setOrigin(rng.next() % 6 == 0)
                screen.repeatLast(n)
            }
            XCTAssertEqual(screen.grid.count, 7)
            XCTAssertTrue(screen.grid.allSatisfy { $0.cells.count == 9 })
            XCTAssertTrue((0..<7).contains(screen.cursorRow))
            XCTAssertTrue((0..<9).contains(screen.cursorColumn))
            XCTAssertLessThanOrEqual(screen.scrollback.count, 20)
            assertNoHalves(screen)
        }
    }

    private func assertNoHalves(_ screen: VTScreen, file: StaticString = #filePath, line: UInt = #line) {
        // A single column has no room for the other half.
        for (r, row) in screen.grid.enumerated() where row.cells.count > 1 {
            for (c, cell) in row.cells.enumerated() {
                if cell.isWideTail {
                    XCTAssertTrue(c > 0 && row.cells[c - 1].width == 2, "tail alone at \(r),\(c)", file: file, line: line)
                }
                if cell.width == 2 {
                    XCTAssertTrue(c + 1 < row.cells.count && row.cells[c + 1].isWideTail, "head alone at \(r),\(c)",
                                  file: file, line: line)
                }
            }
        }
    }

    private func firstRow(_ text: String, columns: Int = 4) -> [String] {
        var terminal = VTTerminal(rows: 3, columns: columns)
        terminal.feed(Data(text.utf8))
        return terminal.screen.grid[0].cells.map(\.text)
    }

    /// A zero-width mark has nothing to join after an empty cell or at a row's start: dropped, as in libghostty.
    func testAMarkWithNothingBeforeItIsDropped() {
        XCTAssertEqual(firstRow("\u{1B}[2C\u{301}"), ["", "", "", ""])
        XCTAssertEqual(firstRow("\u{1B}[2C\u{301}b"), ["", "", "b", ""])
        XCTAssertEqual(firstRow("\u{301}a"), ["a", "", "", ""])
        // The start of a wrapped row: not the end of the row before.
        XCTAssertEqual(firstRow("abcde\r\u{301}"), ["a", "b", "c", "d"])
    }

    func testAMarkJoinsTheCharacterBeforeIt() {
        // Moved to, or just printed.
        XCTAssertEqual(firstRow("ab\u{1B}[1;2H\u{301}"), ["a\u{301}", "b", "", ""])
        XCTAssertEqual(firstRow("水\u{1B}[1;3H\u{301}"), ["水\u{301}", "", "", ""])
        XCTAssertEqual(firstRow("abcd\u{301}"), ["a", "b", "c", "d\u{301}"])
        // Without autowrap the cursor stays on the last column; while that is empty the mark joins the one before.
        XCTAssertEqual(firstRow("\u{1B}[?7labcd\u{1B}[m\u{301}"), ["a", "b", "c", "d\u{301}"])
        XCTAssertEqual(firstRow("abc\u{1B}[?7l\u{301}"), ["a", "b", "c\u{301}", ""])
        XCTAssertEqual(firstRow("\u{1B}[?7labcd\u{1B}[K\u{301}"), ["a", "b", "c\u{301}", ""])
        XCTAssertEqual(firstRow("\u{1B}[?7labc水\u{301}"), ["a", "b", "c\u{301}", ""])
        // The same at a right margin.
        XCTAssertEqual(firstRow("\u{1B}[?69h\u{1B}[1;4s\u{1B}[?7labcd\u{1B}[m\u{301}", columns: 8),
                       ["a", "b", "c", "d\u{301}", "", "", "", ""])
    }

    /// Printing repairs only the cells beside it: whatever was done before, no half of a wide character is left.
    func testNoHalfOfAWideCharacterIsEverLeft() {
        let text = ["a", "bc", "水", "火x", "👍🏽", "✌\u{FE0F}", "e\u{301}", "\u{301}", "\u{FE0E}", "\u{FE0F}", "🏽"]
        let codes = ["K", "1K", "J", "1J", "2J", "3@", "2P", "2X", "4h", "4l", "?7l", "?7h", "?69h", "?69l", "3;8s", "4;5s",
                     "L", "M", "2S", "2T", "1;2r", "r", "?6h", "?6l", "3b", "41m", "?1049h", "?1049l"]
        let pieces = text + ["\r", "\n", "\t", "\u{8}", "\u{1B}M", "\u{1B}7", "\u{1B}8"] + codes.map { "\u{1B}[" + $0 }
        for seed in 0..<400 {
            var random = SeededGenerator(seed: UInt64(seed))
            var terminal = VTTerminal(rows: 3, columns: .random(in: 1...12, using: &random))
            for _ in 0..<60 {
                let move = "\u{1B}[\(Int.random(in: 1...4, using: &random));\(Int.random(in: 1...12, using: &random))H"
                let piece = Int.random(in: 0..<4, using: &random) == 0 ? move : pieces.randomElement(using: &random)!
                terminal.feed(Data(piece.utf8))
                if Int.random(in: 0..<30, using: &random) == 0 {
                    terminal.resize(rows: 3, columns: .random(in: 1...12, using: &random))
                }
                assertNoHalves(terminal.screen)
                if testRun?.failureCount ?? 0 > 0 { return XCTFail("seed \(seed), after \(piece.debugDescription)") }
            }
        }
    }

    /// A row that is empty but for the cell a wide character had no room in goes to the history too.
    func testED22CountsTheEdgeOfAWrap() {
        var terminal = VTTerminal(rows: 3, columns: 5)
        _ = terminal.feed(Array("\u{1B}[1;5H日\u{1B}[2;2H\u{1B}[K\u{1B}[22J".utf8))
        XCTAssertEqual(terminal.screen.scrollback.count, 1)
        XCTAssertEqual(terminal.screen.cursorRow, 0)

        // Not a row that only wrapped.
        var wrapped = VTTerminal(rows: 3, columns: 5)
        _ = wrapped.feed(Array("ABCDE1\u{1B}[2K\u{1B}[1;5H\u{1B}[1K\u{1B}[22J".utf8))
        XCTAssertTrue(wrapped.screen.grid[0].wrapped)
        XCTAssertEqual(wrapped.screen.scrollback.count, 0)
    }
}
