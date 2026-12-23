@testable import CmdsCore
import XCTest

/// Protected characters (DECSCA, SPA and EPA) and what erases around them: libghostty's Terminal.zig tests, driven through
/// the escape sequences, and a few more.
final class VTProtectionTests: XCTestCase {
    private let e = "\u{1B}"
    private var dec: String { "\(e)[1\"q" }
    private var off: String { "\(e)[0\"q" }
    private var iso: String { "\(e)V" }

    private func terminal(_ input: String, rows: Int = 5, columns: Int = 10) -> VTTerminal {
        var terminal = VTTerminal(rows: rows, columns: columns)
        _ = terminal.feed(Array(input.utf8))
        return terminal
    }

    private func check(_ input: String, _ expected: String, columns: Int = 10, file: StaticString = #filePath, line: UInt = #line) {
        var text = terminal(input, columns: columns).screen.text
        while text.hasSuffix("\n") { text.removeLast() }
        XCTAssertEqual(text, expected, file: file, line: line)
    }

    /// Every way to erase the `ABC` at the start, all from its columns.
    private var erasing: [String] {
        ["\(e)[H\(e)[3X", "\(e)[H\(e)[K", "\(e)[1;3H\(e)[1K", "\(e)[2K", "\(e)[H\(e)[J", "\(e)[2;1H\(e)[1J", "\(e)[2J"]
    }

    func testAfterSPAAllErasingLeavesThem() {
        for erase in erasing {
            check(iso + "ABC" + erase, "ABC")
            // Also after EPA.
            check(iso + "ABC\(e)W" + erase, "ABC")
            // Not when DECSCA protected last, nor what it protected.
            check(iso + "ABC" + dec + off + erase, "")
            check(dec + "ABC" + erase, "")
            // Nor what nobody protected.
            check(iso + "\(e)WABC" + erase, "")
        }
    }

    func testSelectiveErasingLeavesThem() {
        let text = "12345678\(e)[1;6H" + dec + "X" + off
        check(text + "\(e)[1;4H\(e)[?K", "123  X")
        check(text + "\(e)[1;8H\(e)[?1K", "     X")
        check(text + "\(e)[1;8H\(e)[?2K", "     X")
        let lines = "A\r\n123456789\(e)[2;6H" + dec + "X" + off
        check(lines + "\(e)[2;4H\(e)[?J", "A\n123  X")
        check(lines + "\(e)[2;8H\(e)[?1J", "\n     X  9")
        check(lines + "\(e)[2;4H\(e)[?2J", "\n     X")
        check(lines + "\(e)[1;1H\(e)[?J", "\n     X")
        check(lines + "\(e)[3;1H\(e)[?1J", "\n     X")
        // A second parameter makes nothing of it.
        check("ABC\(e)[H\(e)[?0;1K\(e)[?0;1J", "ABC")
    }

    func testDECSCA() {
        for (parameter, protects) in [("", false), ("0", false), ("1", true), ("2", false), ("3", true), ("0;1", true)] {
            // What makes nothing of it leaves the protection of before.
            check(dec + "\(e)[\(parameter)\"qA\(e)[?2K", protects ? "A" : "")
        }
    }

    func testCharactersOfTwoColumns() {
        check(dec + "日本" + off + "語\(e)[?2K", "日本")
        // One cut by the start goes whole, one cut by the end stays.
        check(iso + "日本\(e)[1;2H\(e)[1X", "  本")
        check(iso + "日本\(e)[1;1H\(e)[3X", "日本")
        // The second column came after the protection changed: the first decides.
        check(dec + "❤" + off + "\u{FE0F}\(e)[?2K", "❤\u{FE0F}")
        check("❤" + dec + "\u{FE0F}\(e)[?2K", "")
    }

    func testMovedReplacedAndErasedCells() {
        check(dec + "AB" + off + "\(e)[H\(e)[2@\(e)[?2K", "  AB")
        check(dec + "AB" + off + "\(e)[HC\(e)[?2K", " B")
        // An erased cell is nobody's: what DECSEL leaves is only what is printed protected.
        XCTAssertFalse(terminal(dec + "A\(e)[2K").screen.grid[0].cells[0].isProtected)
        XCTAssertFalse(terminal(dec + "\(e)#8").screen.grid[0].cells[0].isProtected)
        check(dec + "\(e)#8\(e)[2JA\(e)[?2K", "A")
    }

    /// Erased around protected cells a row keeps its marks; the mark of an empty last cell goes with that cell.
    func testRowMarks() {
        let wrapped = dec + "ABCD" + off + "E"
        XCTAssertTrue(terminal(wrapped + "\(e)[?2J", columns: 4).screen.grid[0].wrapped)
        XCTAssertFalse(terminal(wrapped + "\(e)[2J", columns: 4).screen.grid[0].wrapped)
        XCTAssertFalse(terminal("ABC日\(e)[?2J", columns: 4).screen.grid[0].hasEdge)
        XCTAssertTrue(terminal(dec + "ABC日\(e)[?2J", columns: 4).screen.grid[0].hasEdge)
        XCTAssertTrue(terminal("A" + dec + "BC日\(e)[?2J", columns: 4).screen.grid[0].hasEdge)
        // What erases the end of the cursor's row ends its wrap also then.
        XCTAssertFalse(terminal(wrapped + "\(e)[H\(e)[?K", columns: 4).screen.grid[0].wrapped)
        XCTAssertEqual(terminal("\(e)]133;A\u{7}$\r\n\(e)[?1J").screen.grid[0].prompt, .prompt)
        // A character that got too wide for the row takes its protection to the next one.
        XCTAssertTrue(terminal(dec + "ABC❤\u{FE0F}", columns: 4).screen.grid[1].cells[0].isProtected)
    }

    func testSavedWithTheCursor() {
        check(dec + "\(e)7" + off + "\(e)8A\(e)[?2K", "A")
        check("\(e)7" + dec + "\(e)8A\(e)[?2K", "")
        // Without a saved cursor it ends.
        check(dec + "\(e)8A\(e)[?2K", "")
    }

    func testResets() {
        for reset in ["\(e)[!p", "\(e)c"] {
            check(dec + reset + "A\(e)[?2K", "")
            check(iso + "A" + reset + "\(e)[2K", "")
        }
    }

    func testEachScreenHasItsOwn() {
        // The cursor goes along, what the last protection was does not.
        check(dec + "\(e)[?47hA\(e)[?2K", "A")
        check(iso + "\(e)[?47hA\(e)[2K", "")
        check(iso + "A\(e)[?47h\(e)[?47l\(e)[2K", "A")
        check("\(e)[?1049h" + dec + "\(e)[?1049lA\(e)[?2K", "")
        // The alternate screen is cleared around what SPA protected there.
        check("\(e)[?47h" + iso + "A\(e)[?1049h", "A")
        check("\(e)[?47h" + dec + "A\(e)[?1049h", "")
    }

    func testKeptInTheHistory() throws {
        var row = terminal(dec + "A" + off + "B").screen.grid[0]
        XCTAssertEqual(VTPackedRow(row).row.cells.map(\.isProtected).prefix(3), [true, false, false])
        row.cells[4].isProtected = true
        XCTAssertEqual(VTPackedRow(row).row, row)
    }
}
