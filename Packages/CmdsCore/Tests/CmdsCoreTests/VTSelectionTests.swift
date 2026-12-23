@testable import CmdsCore
import XCTest

/// The selection model (#1047 stage 4 item 6), ported from libghostty's tests in `terminal/Selection.zig` and
/// `terminal/Screen.zig` with their expected values. Points are written `pt(x, y)` as there (column, row).
final class VTSelectionTests: XCTestCase {
    private typealias Point = VTSelection.Point

    private func pt(_ x: Int, _ y: Int) -> Point { Point(row: y, column: x) }

    private func sel(_ start: Point, _ end: Point, rect: Bool = false) -> VTSelection {
        VTSelection(start: start, end: end, rectangle: rect)
    }

    /// A terminal with `text` written as libghostty's `testWriteString` does ("\n" moves to the next line's start).
    private func terminal(_ text: String, columns: Int, rows: Int, scrollback: Int = 0) -> VTTerminal {
        var terminal = VTTerminal(rows: rows, columns: columns, scrollbackLimit: scrollback)
        write(&terminal, text)
        return terminal
    }

    private func write(_ terminal: inout VTTerminal, _ text: String) {
        _ = terminal.feed(Array(text.replacingOccurrences(of: "\n", with: "\r\n").utf8))
    }

    private func screen(_ text: String, columns: Int, rows: Int, scrollback: Int = 0) -> VTScreen {
        terminal(text, columns: columns, rows: rows, scrollback: scrollback).screen
    }

    /// The rows as libghostty's `dumpString` gives them in these tests: one line per row, written spaces kept, empty
    /// cells at the end of a row and blank rows at the end dropped.
    private func dump(_ screen: VTScreen) -> String {
        var lines = (Array(screen.scrollback) + screen.grid).map { row -> String in
            var cells = row.cells[...]
            while let last = cells.last, last.text.isEmpty { cells = cells.dropLast() }
            return cells.filter { !$0.isWideTail }.map { $0.text.isEmpty ? " " : $0.text }.joined()
        }
        while lines.last == "" { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    private let ghosttyBoundaries = VTSelection.defaultWordBoundaries

    // MARK: Selection.zig

    func testOrderStandard() {
        XCTAssertEqual(sel(pt(2, 1), pt(2, 2)).order, .forward)
        XCTAssertEqual(sel(pt(2, 2), pt(2, 1)).order, .reverse)
        XCTAssertEqual(sel(pt(2, 1), pt(3, 1)).order, .forward)
        XCTAssertEqual(sel(pt(2, 1), pt(2, 1)).order, .forward)
        XCTAssertEqual(sel(pt(2, 1), pt(1, 1)).order, .reverse)
    }

    func testOrderRectangle() {
        XCTAssertEqual(sel(pt(1, 1), pt(2, 2), rect: true).order, .forward)
        XCTAssertEqual(sel(pt(2, 2), pt(1, 1), rect: true).order, .reverse)
        XCTAssertEqual(sel(pt(3, 1), pt(1, 3), rect: true).order, .mirroredForward)
        XCTAssertEqual(sel(pt(1, 3), pt(3, 1), rect: true).order, .mirroredReverse)
        XCTAssertEqual(sel(pt(1, 1), pt(3, 1), rect: true).order, .forward)
        XCTAssertEqual(sel(pt(3, 1), pt(1, 1), rect: true).order, .reverse)
        XCTAssertEqual(sel(pt(2, 1), pt(2, 3), rect: true).order, .forward)
        XCTAssertEqual(sel(pt(2, 3), pt(2, 1), rect: true).order, .reverse)
        XCTAssertEqual(sel(pt(1, 1), pt(1, 1), rect: true).order, .forward)
    }

    func testTopLeftAndBottomRight() {
        XCTAssertEqual(sel(pt(1, 1), pt(3, 1), rect: true).topLeft, pt(1, 1))
        XCTAssertEqual(sel(pt(3, 1), pt(1, 1), rect: true).topLeft, pt(1, 1))
        XCTAssertEqual(sel(pt(3, 1), pt(1, 3), rect: true).topLeft, pt(1, 1))
        XCTAssertEqual(sel(pt(1, 3), pt(3, 1), rect: true).topLeft, pt(1, 1))
        XCTAssertEqual(sel(pt(1, 1), pt(3, 1)).bottomRight, pt(3, 1))
        XCTAssertEqual(sel(pt(3, 1), pt(1, 1)).bottomRight, pt(3, 1))
        XCTAssertEqual(sel(pt(3, 1), pt(1, 3), rect: true).bottomRight, pt(3, 3))
        XCTAssertEqual(sel(pt(1, 3), pt(3, 1), rect: true).bottomRight, pt(3, 3))
    }

    func testOrdered() {
        let forward = sel(pt(1, 1), pt(3, 1)), reverse = sel(pt(3, 1), pt(1, 1))
        XCTAssertEqual(forward.ordered(.forward), forward)
        XCTAssertEqual(forward.ordered(.reverse), reverse)
        XCTAssertEqual(forward.ordered(.mirroredForward), forward)
        XCTAssertEqual(reverse.ordered(.forward), forward)
        XCTAssertEqual(reverse.ordered(.reverse), reverse)
        XCTAssertEqual(reverse.ordered(.mirroredForward), forward)

        let rectForward = sel(pt(1, 1), pt(3, 3), rect: true), rectReverse = sel(pt(3, 3), pt(1, 1), rect: true)
        let mirroredForward = sel(pt(3, 1), pt(1, 3), rect: true)
        XCTAssertEqual(mirroredForward.ordered(.forward), rectForward)
        XCTAssertEqual(mirroredForward.ordered(.reverse), rectReverse)
        XCTAssertEqual(mirroredForward.ordered(.mirroredReverse), rectForward)
        let mirroredReverse = sel(pt(1, 3), pt(3, 1), rect: true)
        XCTAssertEqual(mirroredReverse.ordered(.forward), rectForward)
        XCTAssertEqual(mirroredReverse.ordered(.reverse), rectReverse)
        XCTAssertEqual(mirroredReverse.ordered(.mirroredForward), rectForward)
    }

    func testContains() {
        for s in [sel(pt(5, 1), pt(3, 2)), sel(pt(3, 2), pt(5, 1))] {
            XCTAssertTrue(s.contains(pt(6, 1)))
            XCTAssertTrue(s.contains(pt(1, 2)))
            XCTAssertFalse(s.contains(pt(1, 1)))
            XCTAssertFalse(s.contains(pt(5, 2)))
        }
        let line = sel(pt(5, 1), pt(8, 1))
        XCTAssertTrue(line.contains(pt(6, 1)))
        XCTAssertFalse(line.contains(pt(2, 1)))
        XCTAssertFalse(line.contains(row: 1, column: 9))
    }

    func testContainsRectangle() {
        for s in [sel(pt(3, 3), pt(7, 9), rect: true), sel(pt(7, 9), pt(3, 3), rect: true)] {
            for inside in [pt(5, 6), pt(3, 6), pt(7, 6), pt(5, 3), pt(5, 9)] { XCTAssertTrue(s.contains(inside)) }
            for outside in [pt(5, 2), pt(5, 10), pt(2, 6), pt(8, 6), pt(8, 3), pt(2, 9)] {
                XCTAssertFalse(s.contains(outside))
            }
        }
        let line = sel(pt(5, 1), pt(10, 1), rect: true)
        XCTAssertTrue(line.contains(pt(6, 1)))
        XCTAssertFalse(line.contains(pt(2, 1)))
        XCTAssertFalse(line.contains(pt(12, 1)))
    }

    func testContainedRow() {
        let columns = 10
        let s = sel(pt(5, 1), pt(3, 3))
        XCTAssertNil(s.containedRow(4, columns: columns))
        XCTAssertEqual(s.containedRow(1, columns: columns), sel(pt(5, 1), pt(9, 1)))
        XCTAssertEqual(s.containedRow(3, columns: columns), sel(pt(0, 3), pt(3, 3)))
        XCTAssertEqual(s.containedRow(2, columns: columns), sel(pt(0, 2), pt(9, 2)))

        let rect = sel(pt(3, 1), pt(6, 3), rect: true)
        XCTAssertNil(rect.containedRow(4, columns: columns))
        XCTAssertEqual(rect.containedRow(1, columns: columns), sel(pt(3, 1), pt(6, 1), rect: true))
        XCTAssertEqual(rect.containedRow(3, columns: columns), sel(pt(3, 3), pt(6, 3), rect: true))
        XCTAssertEqual(rect.containedRow(2, columns: columns), sel(pt(3, 2), pt(6, 2), rect: true))

        let single = sel(pt(2, 1), pt(6, 1))
        XCTAssertNil(single.containedRow(0, columns: columns))
        XCTAssertNil(single.containedRow(2, columns: columns))
        XCTAssertEqual(single.containedRow(1, columns: columns), single)
    }

    /// Review: a selection kept across a resize or a cleared history can be off the screen; adjusting it does not
    /// crash.
    func testAdjustOffScreenSelection() {
        let s = screen("ABC\nDEF", columns: 5, rows: 3)
        let starts = [Point(row: 30, column: 0), Point(row: -2, column: 0), Point(row: 0, column: -2),
                      Point(row: 1, column: 99)]
        for start in starts {
            for adjustment: VTSelection.Adjustment in [.left, .right, .up, .down, .home, .end, .pageUp, .pageDown,
                                                       .beginningOfLine, .endOfLine] {
                let adjusted = s.adjusted(VTSelection(start: start, end: start), adjustment)
                XCTAssertTrue((0..<s.screenRowCount).contains(adjusted.end.row), "\(start) \(adjustment)")
                XCTAssertTrue((0..<5).contains(adjusted.end.column), "\(start) \(adjustment)")
            }
        }
    }

    func testAdjustRight() {
        let s = screen("A1234\nB5678\nC1234\nD5678", columns: 10, rows: 10)
        XCTAssertEqual(s.adjusted(sel(pt(5, 1), pt(3, 3)), .right), sel(pt(5, 1), pt(4, 3)))
        XCTAssertEqual(s.adjusted(sel(pt(4, 1), pt(4, 2)), .right), sel(pt(4, 1), pt(0, 3)), "end of the line")
        XCTAssertEqual(s.adjusted(sel(pt(5, 1), pt(4, 3)), .right), sel(pt(5, 1), pt(4, 3)), "end of the screen")
    }

    func testAdjustLeft() {
        let s = screen("A1234\nB5678\nC1234\nD5678", columns: 10, rows: 10)
        XCTAssertEqual(s.adjusted(sel(pt(5, 1), pt(3, 3)), .left), sel(pt(5, 1), pt(2, 3)))
        XCTAssertEqual(s.adjusted(sel(pt(5, 1), pt(0, 3)), .left), sel(pt(5, 1), pt(4, 2)), "start of the line")
    }

    func testAdjustLeftSkipsBlanks() {
        let s = screen("A1234\nB5678\nC12\nD56", columns: 10, rows: 10)
        XCTAssertEqual(s.adjusted(sel(pt(5, 1), pt(4, 3)), .left), sel(pt(5, 1), pt(2, 3)))
        XCTAssertEqual(s.adjusted(sel(pt(5, 1), pt(0, 3)), .left), sel(pt(5, 1), pt(2, 2)))
    }

    func testAdjustUpAndDown() {
        let s = screen("A\nB\nC\nD\nE", columns: 10, rows: 10)
        XCTAssertEqual(s.adjusted(sel(pt(5, 1), pt(3, 3)), .up), sel(pt(5, 1), pt(3, 2)))
        XCTAssertEqual(s.adjusted(sel(pt(5, 1), pt(3, 0)), .up), sel(pt(5, 1), pt(0, 0)), "first line")
        XCTAssertEqual(s.adjusted(sel(pt(5, 1), pt(3, 3)), .down), sel(pt(5, 1), pt(3, 4)))
        XCTAssertEqual(s.adjusted(sel(pt(4, 1), pt(3, 4)), .down), sel(pt(4, 1), pt(9, 4)), "last line")
        let short = screen("A\nB\nC", columns: 10, rows: 10)
        XCTAssertEqual(short.adjusted(sel(pt(4, 1), pt(3, 2)), .down), sel(pt(4, 1), pt(9, 2)), "not full screen")
    }

    func testAdjustHomeAndEnd() {
        let s = screen("A\nB\nC", columns: 10, rows: 10)
        XCTAssertEqual(s.adjusted(sel(pt(4, 1), pt(1, 2)), .home), sel(pt(4, 1), pt(0, 0)))
        XCTAssertEqual(s.adjusted(sel(pt(4, 0), pt(1, 1)), .end), sel(pt(4, 0), pt(9, 2)))
    }

    func testAdjustBeginningAndEndOfLine() {
        let s = screen("A12 B34\nC12 D34", columns: 8, rows: 10)
        XCTAssertEqual(s.adjusted(sel(pt(5, 1), pt(5, 1)), .beginningOfLine), sel(pt(5, 1), pt(0, 1)))
        XCTAssertEqual(s.adjusted(sel(pt(5, 1), pt(0, 1)), .beginningOfLine), sel(pt(5, 1), pt(0, 1)))
        XCTAssertEqual(s.adjusted(sel(pt(0, 1), pt(5, 1)), .beginningOfLine), sel(pt(0, 1), pt(0, 1)))
        XCTAssertEqual(s.adjusted(sel(pt(1, 0), pt(1, 0)), .endOfLine), sel(pt(1, 0), pt(7, 0)))
        XCTAssertEqual(s.adjusted(sel(pt(1, 0), pt(7, 0)), .endOfLine), sel(pt(1, 0), pt(7, 0)))
        XCTAssertEqual(s.adjusted(sel(pt(7, 0), pt(1, 0)), .endOfLine), sel(pt(7, 0), pt(7, 0)))
    }

    // MARK: Screen.zig: selectAll, selectLine

    func testSelectAll() {
        var t = terminal("ABC  DEF\n 123\n456", columns: 10, rows: 10)
        XCTAssertEqual(t.screen.selectAll(), sel(pt(0, 0), pt(2, 2)))
        write(&t, "\nFOO\n BAR\n BAZ\n QWERTY\n 12345678")
        XCTAssertEqual(t.screen.selectAll(), sel(pt(0, 0), pt(8, 7)))
        XCTAssertNil(screen("   ", columns: 10, rows: 3).selectAll(), "only whitespace")
    }

    func testSelectLine() {
        let s = screen("ABC  DEF\n 123\n456", columns: 10, rows: 10)
        for x in [0, 7, 3, 9] { XCTAssertEqual(s.selectLine(at: pt(x, 0)), sel(pt(0, 0), pt(7, 0)), "x \(x)") }
    }

    func testSelectLineAcrossSoftWrap() {
        let s = screen(" 12 34012   \n 123", columns: 5, rows: 10)
        XCTAssertEqual(s.selectLine(at: pt(1, 0)), sel(pt(1, 0), pt(3, 1)))
        let full = screen("1ABCD2EFGH\n3IJKL", columns: 5, rows: 5)
        XCTAssertEqual(full.selectLine(at: pt(2, 1)), sel(pt(0, 0), pt(4, 1)))
    }

    func testSelectLineAcrossSoftWrapIgnoresBlankLines() {
        let s = screen(" 12 34012             \n 123", columns: 5, rows: 10)
        for p in [pt(1, 0), pt(1, 1), pt(3, 0)] { XCTAssertEqual(s.selectLine(at: p), sel(pt(1, 0), pt(3, 1))) }
    }

    func testSelectLineWithoutWhitespaceTrimming() {
        let s = screen(" 12 34012   \n 123", columns: 5, rows: 10)
        XCTAssertEqual(s.selectLine(at: pt(1, 0), whitespace: nil), sel(pt(0, 0), pt(4, 2)))
        XCTAssertEqual(s.selectLine(at: pt(1, 3), whitespace: nil), sel(pt(0, 3), pt(4, 3)))
    }

    func testSelectLineWithScrollback() {
        let s = screen("1A\n2B\n3C\n4D\n5E", columns: 2, rows: 3, scrollback: 10)
        let history = s.scrollback.count
        XCTAssertEqual(history, 2)
        // Active rows as libghostty's test addresses them, after the history.
        XCTAssertEqual(s.selectLine(at: pt(0, history)), sel(pt(0, history), pt(1, history)))
        XCTAssertEqual(s.selectLine(at: pt(0, history + 2)), sel(pt(0, history + 2), pt(1, history + 2)))
    }

    func testSelectLineSemanticPromptBoundary() {
        var t = terminal("ABCDE\n", columns: 5, rows: 10)
        t.screen.setSemantic(.prompt)
        write(&t, "A    ")
        t.screen.setSemantic(.output)
        write(&t, "> ")
        XCTAssertEqual(dump(t.screen), "ABCDE\nA    \n> ")
        let s = t.screen
        let line = s.selectLine(at: pt(1, 1))
        XCTAssertEqual(line.map { s.selectionString($0, trim: false) }, "A", "output stops at the prompt")
        XCTAssertEqual(s.selectLine(at: pt(1, 2)), sel(pt(0, 2), pt(0, 2)))
    }

    func testSelectLineSemanticBoundaryAroundUnwrittenCells() {
        var t = terminal("", columns: 5, rows: 1)
        t.screen.setSemantic(.prompt)
        write(&t, "x\u{1B}[2Cm")
        for x in 1..<3 { XCTAssertNil(t.screen.selectLine(at: pt(x, 0))) }
    }

    func testSelectLineSemanticPromptToInput() {
        var t = terminal("", columns: 10, rows: 5)
        t.screen.setSemantic(.prompt)
        write(&t, "$>")
        t.screen.setSemantic(.input)
        write(&t, "command")
        XCTAssertEqual(t.screen.selectLine(at: pt(0, 0)), sel(pt(0, 0), pt(1, 0)))
        XCTAssertEqual(t.screen.selectLine(at: pt(5, 0)), sel(pt(2, 0), pt(8, 0)))
    }

    func testSelectLineSemanticInputToOutput() {
        var t = terminal("", columns: 10, rows: 5)
        t.screen.setSemantic(.input)
        write(&t, "ls -la\n")
        t.screen.setSemantic(.output)
        write(&t, "file.txt")
        let s = t.screen
        XCTAssertEqual(s.selectLine(at: pt(2, 0)).map { s.selectionString($0, trim: false) }, "ls -la")
        XCTAssertEqual(s.selectLine(at: pt(2, 1)).map { s.selectionString($0, trim: false) }, "file.txt")
    }

    func testSelectLineSemanticMidRow() {
        var t = terminal("", columns: 10, rows: 5)
        write(&t, "out")
        t.screen.setSemantic(.prompt)
        write(&t, "$>")
        t.screen.setSemantic(.input)
        write(&t, "cmd")
        XCTAssertEqual(t.screen.selectLine(at: pt(1, 0)), sel(pt(0, 0), pt(2, 0)))
        XCTAssertEqual(t.screen.selectLine(at: pt(3, 0)), sel(pt(3, 0), pt(4, 0)))
        XCTAssertEqual(t.screen.selectLine(at: pt(6, 0)), sel(pt(5, 0), pt(7, 0)))
    }

    func testSelectLineSemanticSoftWrapWithMidRowTransition() {
        var t = terminal("", columns: 5, rows: 5)
        t.screen.setSemantic(.prompt)
        write(&t, "$ ")
        t.screen.setSemantic(.input)
        write(&t, "cmd12")
        t.screen.setSemantic(.output)
        write(&t, "out")
        let s = t.screen
        XCTAssertEqual(dump(s), "$ cmd\n12out")
        XCTAssertEqual(s.selectLine(at: pt(3, 0)).map { s.selectionString($0, trim: false) }, "cmd12")
        XCTAssertEqual(s.selectLine(at: pt(0, 1)).map { s.selectionString($0, trim: false) }, "cmd12")
        XCTAssertEqual(s.selectLine(at: pt(3, 1)).map { s.selectionString($0, trim: false) }, "out")
    }

    func testSelectLineSemanticBoundaryDisabled() {
        var t = terminal("", columns: 10, rows: 5)
        t.screen.setSemantic(.prompt)
        write(&t, "$ ")
        t.screen.setSemantic(.input)
        write(&t, "command")
        let s = t.screen
        let line = s.selectLine(at: pt(0, 0), semanticPromptBoundary: false)
        XCTAssertEqual(line.map { s.selectionString($0, trim: false) }, "$ command")
    }

    func testSelectLineSemanticBoundaryFirstCellOfRow() {
        var t = terminal("", columns: 5, rows: 5)
        t.screen.setSemantic(.input)
        write(&t, "12345")
        t.screen.setSemantic(.output)
        write(&t, "ABCDE")
        XCTAssertTrue(t.screen.grid[0].wrapped)
        XCTAssertEqual(t.screen.selectLine(at: pt(2, 0)), sel(pt(0, 0), pt(4, 0)))
        XCTAssertEqual(t.screen.selectLine(at: pt(2, 1)), sel(pt(0, 1), pt(4, 1)))
    }

    func testSelectLineSemanticAllSameContent() {
        var t = terminal("", columns: 5, rows: 5)
        t.screen.setSemantic(.prompt)
        write(&t, "prompt text")
        let s = t.screen
        XCTAssertEqual(dump(s), "promp\nt tex\nt")
        XCTAssertEqual(s.selectLine(at: pt(2, 1)).map { s.selectionString($0, trim: false) }, "prompt text")
    }

    // MARK: Screen.zig: selectWord

    func testSelectWord() {
        let s = screen("ABC  DEF\n 123\n456", columns: 10, rows: 10)
        for x in [0, 2, 1] { XCTAssertEqual(s.selectWord(at: pt(x, 0)), sel(pt(0, 0), pt(2, 0)), "x \(x)") }
        XCTAssertEqual(s.selectWord(at: pt(3, 0)), sel(pt(3, 0), pt(4, 0)), "whitespace")
        XCTAssertEqual(s.selectWord(at: pt(0, 1)), sel(pt(0, 1), pt(0, 1)), "whitespace single char")
        XCTAssertEqual(s.selectWord(at: pt(1, 2)), sel(pt(0, 2), pt(2, 2)), "end of screen")
        XCTAssertNil(s.selectWord(at: pt(9, 0)), "an unwritten cell")
    }

    func testSelectWordAtHardLineBreaks() {
        for (columns, text) in [(5, "abcde\nfghij"), (5, "     \n     "), (1, "a\nb"), (1, " \n ")] {
            let s = screen(text, columns: columns, rows: 2)
            for y in 0..<2 {
                for x in 0..<columns {
                    XCTAssertEqual(s.selectWord(at: pt(x, y), boundaries: ["\u{0}", " "]),
                                   sel(pt(0, y), pt(columns - 1, y)), "\(text.debugDescription) \(x),\(y)")
                }
            }
        }
    }

    func testSelectWordAcrossSoftWrapAtRightEdge() {
        let s = screen("abcdefghij\nklmno", columns: 5, rows: 3)
        for y in 0..<2 {
            for x in 0..<5 {
                XCTAssertEqual(s.selectWord(at: pt(x, y), boundaries: ["\u{0}", " "]), sel(pt(0, 0), pt(4, 1)))
            }
        }
    }

    func testSelectWordWideCharacters() {
        struct Case {
            var text: String
            var columns = 10
            var boundaries: Set<Unicode.Scalar> = ["\u{0}", " "]
            var start = 0
            var end: Int
            var expected: String
        }
        let cases = [
            Case(text: "日本語", end: 5, expected: "日本語"),
            Case(text: "日本語", boundaries: [" "], end: 5, expected: "日本語"),
            Case(text: "a日b語c", end: 6, expected: "a日b語c"),
            Case(text: " 日本語 ", start: 1, end: 6, expected: "日本語"),
            Case(text: "日本語", columns: 4, end: 5, expected: "日本語"),
            Case(text: "日本語", columns: 5, end: 6, expected: "日本語"),
            Case(text: "日本\n語文", columns: 4, end: 3, expected: "日本"),
            Case(text: "日本\n語文", columns: 4, start: 4, end: 7, expected: "語文"),
            Case(text: "a語b", boundaries: ["\u{0}", "語"], end: 0, expected: "a"),
            Case(text: "a語b", boundaries: ["\u{0}", "語"], start: 1, end: 2, expected: "語"),
            Case(text: "a語b", boundaries: ["\u{0}", "語"], start: 3, end: 3, expected: "b"),
            Case(text: "abcd語ef", columns: 5, boundaries: ["\u{0}", "語"], end: 3, expected: "abcd"),
            Case(text: "abcd語ef", columns: 5, boundaries: ["\u{0}", "語"], start: 4, end: 6, expected: "語"),
            Case(text: "abcd語ef", columns: 5, boundaries: ["\u{0}", "語"], start: 7, end: 8, expected: "ef"),
        ]
        for c in cases {
            let s = screen(c.text, columns: c.columns, rows: 4)
            let expected = sel(pt(c.start % c.columns, c.start / c.columns), pt(c.end % c.columns, c.end / c.columns))
            for offset in c.start...c.end {
                let word = s.selectWord(at: pt(offset % c.columns, offset / c.columns), boundaries: c.boundaries)
                XCTAssertEqual(word, expected, "\(c.text) at \(offset)")
                XCTAssertEqual(word.map { s.selectionString($0) }, c.expected, "\(c.text) at \(offset)")
            }
        }
    }

    func testSelectWordAcrossSoftWrap() {
        let s = screen(" 1234012\n 123", columns: 5, rows: 10)
        XCTAssertEqual(dump(s), " 1234\n012\n 123")
        for p in [pt(1, 0), pt(1, 1), pt(3, 0)] {
            XCTAssertEqual(s.selectWord(at: p, boundaries: ghosttyBoundaries), sel(pt(1, 0), pt(2, 1)))
        }
    }

    func testSelectWordWhitespaceAcrossSoftWrap() {
        let s = screen("1       1\n 123", columns: 5, rows: 10)
        for p in [pt(1, 0), pt(1, 1), pt(3, 0)] {
            XCTAssertEqual(s.selectWord(at: p, boundaries: ghosttyBoundaries), sel(pt(1, 0), pt(2, 1)))
        }
    }

    func testSelectWordWithCharacterBoundary() {
        let cases = [" 'abc' \n123", " \"abc\" \n123", " │abc│ \n123", " `abc` \n123", " |abc| \n123",
                     " :abc: \n123", " ;abc; \n123", " ,abc, \n123", " (abc( \n123", " )abc) \n123",
                     " [abc[ \n123", " ]abc] \n123", " {abc{ \n123", " }abc} \n123", " <abc< \n123",
                     " >abc> \n123", " $abc$ \n123"]
        for text in cases {
            let s = screen(text, columns: 20, rows: 10)
            for x in [2, 4, 3] { XCTAssertEqual(s.selectWord(at: pt(x, 0)), sel(pt(2, 0), pt(4, 0)), text) }
            // On the quote: libghostty's note says this is not ideal but kept.
            XCTAssertEqual(s.selectWord(at: pt(1, 0)), sel(pt(0, 0), pt(1, 0)), text)
        }
    }

    func testSelectWordBetween() {
        let s = screen("ABC  DEF", columns: 10, rows: 2)
        XCTAssertEqual(s.selectWordBetween(pt(9, 0), pt(0, 0), boundaries: ["\u{0}", " "]),
                       sel(pt(5, 0), pt(7, 0)), "nearest the start, going back")
        XCTAssertEqual(s.selectWordBetween(pt(0, 1), pt(9, 1)), nil, "no word between")
    }

    // MARK: Screen.zig: selectionString

    func testSelectionStringBasic() {
        let s = screen("1ABCD\n2EFGH\n3IJKL", columns: 5, rows: 3)
        XCTAssertEqual(s.selectionString(sel(pt(0, 1), pt(2, 2))), "2EFGH\n3IJ")
    }

    func testSelectionStringOutsideWrittenArea() {
        let s = screen("1ABCD\n2EFGH\n3IJKL", columns: 5, rows: 10)
        XCTAssertEqual(s.selectionString(sel(pt(0, 5), pt(2, 6))), "")
        XCTAssertEqual(s.selectionString(sel(pt(0, 2), pt(2, 6))), "3IJKL")
    }

    func testSelectionStringTrimSpace() {
        let s = screen("1AB  \n2EFGH\n3IJKL", columns: 5, rows: 3)
        let selection = sel(pt(0, 0), pt(2, 1))
        XCTAssertEqual(s.selectionString(selection), "1AB\n2EF")
        XCTAssertEqual(s.selectionString(selection, trim: false), "1AB  \n2EF")
    }

    func testSelectionStringTrimEmptyLine() {
        let s = screen("1AB  \n\n2EFGH\n3IJKL", columns: 5, rows: 5)
        let selection = sel(pt(0, 0), pt(2, 2))
        XCTAssertEqual(s.selectionString(selection), "1AB\n\n2EF")
        XCTAssertEqual(s.selectionString(selection, trim: false), "1AB  \n\n2EF")
    }

    func testSelectionStringSoftWrap() {
        let s = screen("1ABCD2EFGH3IJKL", columns: 5, rows: 3)
        XCTAssertEqual(s.selectionString(sel(pt(0, 1), pt(2, 2))), "2EFGH3IJ")
    }

    func testSelectionStringWideChar() {
        let s = screen("1A⚡", columns: 5, rows: 3)
        XCTAssertEqual(s.selectionString(sel(pt(0, 0), pt(3, 0))), "1A⚡")
        XCTAssertEqual(s.selectionString(sel(pt(0, 0), pt(2, 0))), "1A⚡")
        XCTAssertEqual(s.selectionString(sel(pt(3, 0), pt(3, 0))), "⚡")
        let header = screen("1ABC⚡", columns: 5, rows: 3)
        XCTAssertEqual(header.selectionString(sel(pt(0, 0), pt(4, 0))), "1ABC⚡")
    }

    func testSelectionStringEmptyWithSoftWrap() {
        var t = terminal("👨", columns: 5, rows: 2)
        write(&t, "      ")
        XCTAssertEqual(t.screen.selectionString(sel(pt(1, 0), pt(2, 0))), "👨")
    }

    func testSelectionStringWithZeroWidthJoiner() {
        let s = screen("👨\u{200D}", columns: 10, rows: 1)
        XCTAssertEqual(s.grid[0].cells[0].width, 2)
        XCTAssertEqual(s.selectionString(sel(pt(0, 0), pt(1, 0))), "👨\u{200D}")
    }

    private let lorem = "Lorem ipsum dolor\nsit amet, consectetur\nadipiscing elit, sed do\neiusmod tempor incididunt\n"
        + "ut labore et dolore"

    func testSelectionStringRectangleBasic() {
        let s = screen(lorem, columns: 30, rows: 5)
        XCTAssertEqual(s.selectionString(sel(pt(2, 1), pt(6, 3), rect: true)), "t ame\nipisc\nusmod")
    }

    func testSelectionStringRectangleWithEOL() {
        let s = screen(lorem, columns: 30, rows: 5)
        XCTAssertEqual(s.selectionString(sel(pt(12, 0), pt(26, 4), rect: true)),
                       "dolor\nnsectetur\nlit, sed do\nor incididunt\n dolore")
    }

    func testSelectionStringRectangleMoreComplexWithBreaks() {
        let s = screen(lorem + "\n\nmagna aliqua. Ut enim\nad minim veniam, quis", columns: 30, rows: 8)
        XCTAssertEqual(s.selectionString(sel(pt(11, 2), pt(26, 7), rect: true)),
                       "elit, sed do\npor incididunt\nt dolore\n\na. Ut enim\nniam, quis")
    }

    func testSelectionStringFromHistory() {
        // libghostty's multi-page test: the same rows read across the history and the screen.
        let s = screen("\n\n\n\n123456789\n!@#$%^&*(\n123456789", columns: 10, rows: 3, scrollback: 100)
        let history = s.scrollback.count
        XCTAssertEqual(s.selectionString(sel(pt(0, history), pt(2, history + 2))), "123456789\n!@#$%^&*(\n123")
        XCTAssertEqual(s.selectionString(sel(pt(0, history - 1), pt(2, history))), "\n123", "a blank history row")
    }

    // MARK: Screen.zig: the selection follows its text

    func testScrollingMovesSelection() {
        // libghostty's "scrolling moves selection": the selected row stays selected while it scrolls up, then into
        // the history.
        var t = terminal("1ABCD\n2EFGH\n3IJKL", columns: 5, rows: 3, scrollback: 100)
        t.screen.selection = sel(pt(0, 1), pt(4, 1))
        write(&t, "\n")
        XCTAssertEqual(t.screen.text, "2EFGH\n3IJKL\n")
        // Row 1 of the screen is now the first visible row (one row of history above it).
        XCTAssertEqual(t.screen.scrollback.count, 1)
        XCTAssertEqual(t.screen.selection, sel(pt(0, 1), pt(4, 1)))
        XCTAssertEqual(t.screen.selectionText(), "2EFGH")
        write(&t, "\n")
        XCTAssertEqual(t.screen.text, "3IJKL\n\n")
        XCTAssertEqual(t.screen.selectionText(), "2EFGH", "in the history now")
    }

    func testRegionLineFeedMovesSelection() {
        // libghostty's "cursorScrollRegionUp moves selection": a line feed at the bottom of a region moves the
        // selected row up with its text; SU in a region leaves it (the `deleteLines` path).
        var t = terminal("1ABCD\n2EFGH\n3IJKL\n4MNOP\n5QRST", columns: 5, rows: 5)
        t.screen.selection = sel(pt(0, 2), pt(4, 2))
        write(&t, "\u{1B}[2;4r\u{1B}[4;1H\n")
        XCTAssertEqual(t.screen.text, "1ABCD\n3IJKL\n4MNOP\n\n5QRST")
        XCTAssertEqual(t.screen.selection, sel(pt(0, 1), pt(4, 1)))
        XCTAssertEqual(t.screen.selectionText(), "3IJKL")
        write(&t, "\u{1B}[S")
        XCTAssertEqual(t.screen.selection, sel(pt(0, 1), pt(4, 1)), "SU leaves the points")
    }

    /// A region at the top scrolls into the history: a selection in it or below it stays on its text.
    func testARegionAtTheTopKeepsSelections() {
        for (row, text) in [(1, "2EFGH"), (4, "5QRST")] {
            for command in ["\u{1B}[3;1H\n\n", "\u{1B}[2S"] {
                var t = terminal("1ABCD\n2EFGH\n3IJKL\n4MNOP\n5QRST", columns: 5, rows: 5, scrollback: 10)
                t.screen.selection = sel(pt(0, row), pt(4, row))
                write(&t, "\u{1B}[1;3r" + command)
                XCTAssertEqual(t.screen.scrollback.map(\.text), ["1ABCD", "2EFGH"])
                XCTAssertEqual(t.screen.text, "3IJKL\n\n\n4MNOP\n5QRST")
                XCTAssertEqual(t.screen.selectionText(), text)
            }
        }
    }

    func testEvictionClampsSelectionToTheTop() {
        // A history of 2 rows: rows evicted from it take the selection's points to the top left cell, as libghostty
        // moves the tracked pins of a pruned page to the new first page's top left.
        var t = terminal("a1\nb2\nc3", columns: 5, rows: 3, scrollback: 2)
        t.screen.selection = sel(pt(0, 0), pt(1, 2))
        write(&t, "\nd4\ne5")
        XCTAssertEqual(t.screen.scrollback.count, 2)
        XCTAssertEqual(t.screen.removedRows, 0)
        XCTAssertEqual(t.screen.selectionText(), "a1\nb2\nc3", "still all there")
        write(&t, "\nf6")
        XCTAssertEqual(t.screen.removedRows, 1)
        XCTAssertEqual(t.screen.selection, sel(pt(0, 0), pt(1, 1)), "the start went to the top left")
        XCTAssertEqual(t.screen.selectionText(), "b2\nc3")
        write(&t, "\ng7\nh8")
        XCTAssertEqual(t.screen.selection, sel(pt(0, 0), pt(0, 0)), "both ends evicted")
        XCTAssertEqual(t.screen.selectionText(), "d")
    }

    func testNoHistoryAndAlternateScreen() {
        // With no history a scrolled-off row leaves at once; the alternate screen scrolls the same way.
        var t = terminal("a\nb\nc", columns: 5, rows: 3, scrollback: 0)
        t.screen.selection = sel(pt(0, 1), pt(0, 2))
        write(&t, "\nd")
        XCTAssertEqual(t.screen.selection, sel(pt(0, 0), pt(0, 1)))
        XCTAssertEqual(t.screen.selectionText(), "b\nc")
        write(&t, "\u{1B}[?1049h")
        XCTAssertNil(t.screen.selection, "switching screens clears it")
        write(&t, "\u{1B}[Hx\ny\nz")
        t.screen.selection = sel(pt(0, 2), pt(0, 2))
        write(&t, "\n")
        XCTAssertEqual(t.screen.selectionText(), "z")
        write(&t, "\u{1B}[?1049l")
        XCTAssertNil(t.screen.selection)
    }

    func testEraseHistoryAndSmallerLimit() {
        var t = terminal("a\nb\nc\nd\ne", columns: 5, rows: 3, scrollback: 10)
        XCTAssertEqual(t.screen.scrollback.count, 2)
        t.screen.selection = sel(pt(0, 1), pt(0, 3))
        t.screen.scrollbackLimit = 1
        XCTAssertEqual(t.screen.selection, sel(pt(0, 0), pt(0, 2)))
        XCTAssertEqual(t.screen.selectionText(), "b\nc\nd")
        write(&t, "\u{1B}[3J")
        XCTAssertEqual(t.screen.selection, sel(pt(0, 0), pt(0, 1)), "the start was in the erased history")
        XCTAssertEqual(t.screen.selectionText(), "c\nd")
    }

    func testResizeReflowKeepsSelection() {
        // libghostty keeps the selection through a resize (tracked pins follow the reflow).
        var t = terminal("abcdefgh\nxyz", columns: 8, rows: 4, scrollback: 10)
        t.screen.selection = sel(pt(2, 0), pt(5, 0))
        XCTAssertEqual(t.screen.selectionText(), "cdef")
        t.resize(rows: 4, columns: 4)
        XCTAssertEqual(t.screen.text, "abcd\nefgh\nxyz\n")
        XCTAssertEqual(t.screen.selection, sel(pt(2, 0), pt(1, 1)))
        XCTAssertEqual(t.screen.selectionText(), "cdef")
        t.resize(rows: 1, columns: 10)
        XCTAssertEqual(t.screen.scrollback.count, 1)
        XCTAssertEqual(t.screen.selection, sel(pt(2, 0), pt(5, 0)), "the row pushed into the history keeps it")
        t.resize(rows: 4, columns: 10)
        XCTAssertEqual(t.screen.selectionText(), "cdef")
    }

    func testResizeAlternateScreenCutsRows() {
        var t = terminal("\u{1B}[?1049h1\n2\n3\n4", columns: 5, rows: 4)
        t.screen.selection = sel(pt(0, 0), pt(0, 3))
        t.resize(rows: 2, columns: 5)
        XCTAssertEqual(t.screen.text, "3\n4")
        XCTAssertEqual(t.screen.selection, sel(pt(0, 0), pt(0, 1)), "the start's row was cut: the top left")
    }

    func testResetClearsSelection() {
        var t = terminal("abc", columns: 5, rows: 2)
        t.screen.selection = sel(pt(0, 0), pt(2, 0))
        write(&t, "\u{1B}c")
        XCTAssertNil(t.screen.selection)
    }

    func testAdjustSelectionAndSetterClamps() {
        var t = terminal("abc\ndef", columns: 5, rows: 3)
        t.screen.adjustSelection(.right)
        XCTAssertNil(t.screen.selection, "nothing without a selection")
        t.screen.selection = sel(pt(0, 0), pt(9, 9))
        XCTAssertEqual(t.screen.selection, sel(pt(0, 0), pt(4, 2)), "set points are kept on the screen")
        t.screen.selection = sel(pt(0, 0), pt(1, 0))
        t.screen.adjustSelection(.down)
        XCTAssertEqual(t.screen.selectionText(), "abc\nde")
    }
}

#if os(macOS)
/// The session's selection calls, on a real pty.
final class VTSessionSelectionTests: XCTestCase {
    func testSelectCopyAndFollowOutput() throws {
        let script = "printf 'hello world\\r\\nsecond line'; sleep 2"
        let pty = try VTPTY(executable: "/bin/sh", arguments: ["sh", "-c", script], environment: ["PATH=/usr/bin:/bin"],
                            workingDirectory: nil, size: VTPTYSize(rows: 3, columns: 20))
        let session = VTSession(pty: pty, rows: 3, columns: 20, delegateQueue: DispatchQueue(label: "test.selection"))
        session.start()
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline, !session.visibleText().contains("second line") { usleep(20_000) }
        XCTAssertNil(session.selection)
        XCTAssertEqual(session.selectWord(at: VTSelection.Point(row: 0, column: 7)).map { session.text(of: $0) },
                       "world")
        XCTAssertEqual(session.selectionText(), "world")
        _ = session.perform(.adjust(.down))
        XCTAssertEqual(session.selectionText(), "world\nsecond line")
        XCTAssertNotNil(session.selectLine(at: VTSelection.Point(row: 1, column: 0)))
        XCTAssertEqual(session.selectionText(), "second line")
        XCTAssertNotNil(session.selectAll())
        XCTAssertEqual(session.selectionText(), "hello world\nsecond line")
        session.clearSelection()
        XCTAssertNil(session.selectionText())
        session.selection = VTSelection(start: VTSelection.Point(row: 0, column: 0),
                                        end: VTSelection.Point(row: 0, column: 4))
        XCTAssertEqual(session.selectionText(), "hello")
        session.close()
    }
}
#endif
