@testable import CmdsCore
import XCTest

/// Left and right margins (DECLRMM, mode 69, and DECSLRM, CSI l;r s), which xterm-ghostty announces (Enmg, Cmg):
/// libghostty's Terminal.zig tests, driven through the escape sequences.
final class VTMarginTests: XCTestCase {
    private let e = "\u{1B}"

    private func run(_ columns: Int, _ rows: Int, _ text: String) -> VTTerminal {
        var terminal = VTTerminal(rows: rows, columns: columns)
        _ = terminal.feed(Array(text.utf8))
        return terminal
    }

    private func text(_ terminal: VTTerminal) -> String {
        var text = terminal.screen.text
        while text.hasSuffix("\n") { text.removeLast() }
        return text
    }

    private func check(_ columns: Int, _ rows: Int, _ input: String, _ expected: String,
                       file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(text(run(columns, rows, input)), expected, file: file, line: line)
    }

    private var abc: String { "ABC123\r\nDEF456\r\nGHI789" }
    private var nine: String { "ABC\r\nDEF\r\nGHI" }

    func testPrintAtTheRightMargin() {
        let margins = "123456789\(e)[?69h\(e)[3;5s"
        let wrap = run(10, 5, margins + "\(e)[1;5HXY")
        XCTAssertEqual(text(wrap), "1234X6789\n  Y")
        XCTAssertFalse(wrap.screen.grid[0].wrapped, "a margin wrap does not join the rows")
        check(10, 5, margins + "\(e)[1;6HXY", "12345XY89")
        check(10, 5, margins + "\(e)[1;10HXY", "123456789X\n  Y")
    }

    func testWideCharacterAtTheRightMargin() {
        let terminal = run(10, 10, "\(e)[?69h\(e)[3;5s\(e)[1;5H😀")
        XCTAssertEqual(terminal.screen.cursorRow, 1)
        XCTAssertEqual(terminal.screen.cursorColumn, 4)
        XCTAssertEqual(terminal.screen.grid[0].cells[4].text, "")
        XCTAssertFalse(terminal.screen.grid[0].wrapped)
        XCTAssertEqual(terminal.screen.grid[1].cells[2].text, "😀")
        XCTAssertEqual(terminal.screen.grid[1].cells[2].width, 2)
    }

    /// The cursor can be before the region in origin mode: ED 22 takes it to the first cell.
    func testRelativeMovesFromBeforeTheRegionInOriginMode() {
        let right = run(11, 6, "\(e)[?69h\(e)[3;8s\(e)[?6hq\(e)[22J\(e)[2a").screen
        XCTAssertEqual([right.cursorRow, right.cursorColumn], [0, 4])
        let down = run(11, 6, "\(e)[3;6r\(e)[?6hq\(e)[22J\(e)[2e").screen
        XCTAssertEqual([down.cursorRow, down.cursorColumn], [4, 0])
    }

    func testCarriageReturnAndCursorMoves() {
        let margins = "\(e)[?69h\(e)[3;10s"
        XCTAssertEqual(run(10, 5, margins + "\(e)[1;2H\r").screen.cursorColumn, 0, "left of the margin: column 0")
        XCTAssertEqual(run(10, 5, margins + "\(e)[1;4H\r").screen.cursorColumn, 2, "right of it: the margin")
        XCTAssertEqual(run(10, 5, margins + "\(e)[?6h\(e)[1;1H\r").screen.cursorColumn, 2, "origin mode: the margin")
        check(5, 5, "\(e)[?69h\(e)[3s\(e)[1;4H\(e)[100DX", "  X")
        check(5, 5, "\(e)[?69h\(e)[4s\(e)[1;3H\(e)[100DX", "X")
        check(5, 5, "\(e)[?69h\(e)[3s\(e)[1;3H\u{8}X", "  X")
        check(5, 5, "\(e)[?69h\(e)[1;3s\(e)[100CX", "  X")
        check(5, 5, "\(e)[?69h\(e)[1;3s\(e)[1;4H\(e)[100CX", "    X")
        check(5, 5, "\(e)[3;4r\(e)[?69h\(e)[3;5s\(e)[?6h\(e)[1;1HX", "\n\n  X")
    }

    func testTabs() {
        check(20, 5, "\(e)[?69h\(e)[3;6s\(e)[1;1HX\tA", "X    A")
        check(20, 5, "\(e)[?6h\(e)[?69h\(e)[3;6s\(e)[1;2HX\(e)[ZA", "  AX")
        check(20, 5, "\(e)[?6h\(e)7\(e)[?69h\(e)[5s\(e)8\(e)[ZX", "X")
    }

    func testSettingTheMargins() {
        check(5, 5, nine + "\(e)[?69h\(e)[0;0s\(e)[X", " BC\nDEF\nGHI")
        let leftOnly = run(5, 5, nine + "\(e)[?69h\(e)[2s")
        XCTAssertEqual(leftOnly.screen.leftMargin, 1)
        XCTAssertEqual(leftOnly.screen.rightMargin, 4)
        check(5, 5, nine + "\(e)[?69h\(e)[2s\(e)[1;2H\(e)[L", "A\nDBC\nGEF\n HI")
        check(5, 5, nine + "\(e)[?69h\(e)[1;2s\(e)[1;2H\(e)[L", "  C\nABF\nDEI\nGH")
        check(5, 5, nine + "\(e)[?69h\(e)[2;2s\(e)[1;2H\(e)[L", "\nABC\nDEF\nGHI")
        check(5, 5, nine + "\(e)[1;2s\(e)[1;2H\(e)[L", "\nABC\nDEF\nGHI")
    }

    func testLinesAndScrolling() {
        let margins = abc + "\(e)[?69h\(e)[2;4s"
        check(10, 10, margins + "\(e)[2;2H\(e)[L", "ABC123\nD   56\nGEF489\n HI7")
        check(10, 10, margins + "\(e)[2;2H\(e)[M", "ABC123\nDHI756\nG   89")
        check(10, 10, margins + "\(e)[1;2H\(e)[M", "AEF423\nDHI756\nG   89")
        check(10, 10, margins + "\(e)[2;2H\(e)[100M", "ABC123\nD   56\nG   89")
        let up = run(10, 10, margins + "\(e)[2;2H\(e)[S")
        XCTAssertEqual(text(up), "AEF423\nDHI756\nG   89")
        XCTAssertEqual(up.screen.cursorRow, 1)
        XCTAssertEqual(up.screen.cursorColumn, 1)
        check(10, 10, margins + "\(e)[2;2H\(e)[T", "A   23\nDBC156\nGEF489\n HI7")
        check(10, 10, margins + "\(e)[1;1H\(e)[T", "A   23\nDBC156\nGEF489\n HI7")
        check(5, 5, "top\(e)[5;1HABCDE\(e)[?69h\(e)[2;5r\(e)[2;4s\(e)[4S", "top\n\n\n\nA   E")
    }

    func testIndexAndReverseIndex() {
        let rows = "ABC\(e)[2;1HDEF\(e)[3;1HGHI\(e)[?69h\(e)[2;3s"
        check(5, 5, rows + "\(e)[1;2H\(e)M", "A\nDBC\nGEF\n HI")
        check(5, 5, rows + "\(e)[1;1H\(e)M", "ABC\nDEF\nGHI")
        check(10, 5, "\(e)[1;3r\(e)[?69h\(e)[4;6s\(e)[3;3HA\(e)[3;1H\(e)DX", "\n\nX A")
        let inside = run(10, 5, "AAAAAA\r\nAAAAAA\r\nAAAAAA\(e)[?69h\(e)[1;3r\(e)[1;3s\(e)[3;1H\(e)D")
        XCTAssertEqual(text(inside), "AAAAAA\nAAAAAA\n   AAA")
        XCTAssertEqual(inside.screen.cursorRow, 2)
        XCTAssertEqual(inside.screen.cursorColumn, 0)
    }

    func testInsertAndDeleteCharacters() {
        check(10, 10, "\(e)[?69h\(e)[3;5s\(e)[1;3HABC\(e)[1;3H\(e)[2@X", "  X A")
        check(10, 10, "\(e)[?6h\(e)[?69h\(e)[3;5s\(e)[1;1H\(e)[140@X", "  X")
        check(10, 10, "ABCDEFGHIJ\(e)[?69h\(e)[3;5s\(e)[1;3H\(e)[P", "ABDE FGHIJ")
        check(10, 10, "ABCDEFGHIJ\(e)[?69h\(e)[3;5s\(e)[1;3H\(e)[@", "AB CDFGHIJ")
        // Outside the margins DCH keeps a pending wrap (the next character wraps); ICH clears it.
        check(10, 3, "\(e)[?69h\(e)[2;4s\(e)[1;10HX\(e)[PY", "         X\n Y")
        check(10, 3, "\(e)[?69h\(e)[2;4s\(e)[1;10HX\(e)[@Y", "         Y")
    }

    func testInsertBlanksKeepsTheSoftWrap() {
        // libghostty's insertBlanks leaves the row's wrap flag; deleteChars resets it.
        var terminal = run(5, 3, "ABCDEFG\(e)[1;2H\(e)[@")
        XCTAssertTrue(terminal.screen.grid[0].wrapped)
        terminal = run(5, 3, "ABCDEFG\(e)[1;2H\(e)[P")
        XCTAssertFalse(terminal.screen.grid[0].wrapped)
    }

    func testModeOffResetsAndReports() {
        var terminal = run(10, 5, "\(e)[?69h\(e)[3;5s")
        XCTAssertEqual(terminal.feed(Array("\(e)[?69$p".utf8)), [.reply(Array("\(e)[?69;1$y".utf8))])
        _ = terminal.feed(Array("\(e)[?69l".utf8))
        XCTAssertEqual(terminal.screen.leftMargin, 0)
        XCTAssertEqual(terminal.screen.rightMargin, 9)
        XCTAssertEqual(terminal.feed(Array("\(e)[?69$p".utf8)), [.reply(Array("\(e)[?69;2$y".utf8))])
        // CSI s without DECLRMM saves the cursor (SCOSC).
        terminal = run(10, 5, "\(e)[2;3H\(e)[s\(e)[5;5H\(e)[uX")
        XCTAssertEqual(text(terminal), "\n  X")
        terminal = run(10, 5, "\(e)[?69h\(e)[3;5s\(e)[!p")
        XCTAssertEqual(terminal.screen.rightMargin, 9, "DECSTR gives back the whole width")
        XCTAssertFalse(terminal.screen.horizontalMarginsEnabled, "and switches DECLRMM off")
        terminal = run(10, 5, "\(e)[?69h\(e)[!p\(e)[2;3H\(e)[s\(e)[5;5H\(e)[uX")
        XCTAssertEqual(text(terminal), "\n  X", "after DECSTR CSI s saves the cursor again")
        terminal = run(10, 5, "\(e)[?69h\(e)[3;5s")
        terminal.resize(rows: 5, columns: 12)
        XCTAssertEqual(terminal.screen.leftMargin, 0)
        XCTAssertEqual(terminal.screen.rightMargin, 11)
    }
}
