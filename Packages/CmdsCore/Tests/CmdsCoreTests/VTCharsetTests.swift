@testable import CmdsCore
import XCTest

/// Character sets (terminfo's smacs/rmacs/acsc in xterm-ghostty), as libghostty's charsets.zig and Terminal.zig.
final class VTCharsetTests: XCTestCase {
    private let e = "\u{1B}"

    private func screen(_ text: String, columns: Int = 40) -> String {
        var terminal = VTTerminal(rows: 3, columns: columns)
        _ = terminal.feed(Array(text.utf8))
        return terminal.screen.grid[0].text
    }

    func testLineDrawing() {
        XCTAssertEqual(screen("\(e)(0lqk\(e)(Bq"), "┌─┐q")
        XCTAssertEqual(screen("\(e)(0`afgjklmnopqrstuvwxyz{|}~"), "◆▒°±┘┐┌└┼⎺⎻─⎼⎽├┤┴┬│≤≥π≠£·")
        // Outside 0x60–0x7E (and above 0xFF) nothing changes.
        XCTAssertEqual(screen("\(e)(0AZ_é"), "AZ_é")
    }

    func testBritishAndASCII() {
        XCTAssertEqual(screen("\(e)(A#\(e)(B#"), "£#")
    }

    func testShifts() {
        // SO/SI invoke G1/G0; LS2 and LS3 lock G2/G3; SS2/SS3 shift one character.
        XCTAssertEqual(screen("\(e))0q\u{0E}q\u{0F}q"), "q─q")
        XCTAssertEqual(screen("\(e)*0\(e)nq\(e)(Bq"), "──", "LS2 keeps G2 in GL whatever G0 is")
        XCTAssertEqual(screen("\(e)+0\(e)Oqq"), "─q")
        XCTAssertEqual(screen("\(e)*0\(e)Nq\(e)Nxq"), "─│q")
        // Unknown designations and intermediates are ignored.
        XCTAssertEqual(screen("\(e)(0\(e)(Zq\(e)-Aq"), "──")
    }

    func testSavedWithTheCursorAndReset() {
        // DECSC keeps the sets; DECRC brings them back.
        XCTAssertEqual(screen("\(e)(0\(e)7\(e)(Bq\(e)8q"), "─", "restored over the same cell")
        XCTAssertEqual(screen("\(e)(0q\(e)7\(e)(B\(e)8q"), "──")
        // DECRC without a saved cursor and DECSTR go back to UTF-8.
        XCTAssertEqual(screen("\(e)(0\(e)8q"), "q")
        XCTAssertEqual(screen("\(e)(0\(e)[!pq"), "q")
        XCTAssertEqual(screen("\(e)(0\(e)cq"), "q")
    }

    func testKeptAcrossTheScreens() {
        var terminal = VTTerminal(rows: 3, columns: 10)
        _ = terminal.feed(Array("\(e)(0\(e)[?47hq".utf8))
        XCTAssertEqual(terminal.screen.grid[0].text, "─")
    }
}
