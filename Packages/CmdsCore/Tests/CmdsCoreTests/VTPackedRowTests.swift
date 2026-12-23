@testable import CmdsCore
import XCTest

/// Cells as plain values and history rows in little memory (#1047 stage 4).
final class VTPackedRowTests: XCTestCase {
    func testARowComesBackAsItWas() {
        let columns = 40
        var terminal = VTTerminal(rows: 12, columns: columns, scrollbackLimit: 10)
        terminal.feed(Data(("plain text\r\n\r\n\u{1B}[1;4:3;38;2;1;2;3;58:2::9:8:7mstyled \u{1B}[44mblue\u{1B}[m  \r\n日本語 e\u{301} "
            + "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467} é ÿ\r\n\u{1B}]8;;http://a/\u{7}link\u{1B}]8;;\u{7} no link\r\n\u{1B}[41m\u{1B}[2K\u{1B}[m\r\n"
            + "\u{1B}]133;A\u{7}$ \u{1B}]133;B\u{7}typed\u{1B}]133;C\u{7}\r\n" + String(repeating: "wrapped ", count: 9)).utf8))
        for row in terminal.screen.grid {
            let packed = VTPackedRow(row)
            XCTAssertEqual(packed.row, row)
            var links: Set<Int32> = []
            packed.forEachLink { links.insert($0) }
            XCTAssertEqual(links, Set(row.cells.map(\.link)).subtracting([0]))
        }
        XCTAssertEqual(VTPackedRow(VTRow(columns: columns)).row, VTRow(columns: columns))
    }

    /// A cell's text is exactly its scalars, also where `String` counts two spellings as equal.
    func testACellsText() {
        for text in ["", "a", "é", "e\u{301}", "\u{FA19}", "\u{795E}", "q\u{307}\u{323}", "q\u{323}\u{307}", "\u{10FFFF}"] {
            let cell = VTCell(text: text, style: VTStyle(), width: 1, link: 0)
            XCTAssertEqual(Array(cell.text.unicodeScalars), Array(text.unicodeScalars))
        }
        func cell(_ text: String) -> VTCell { VTCell(text: text, style: VTStyle(), width: 1, link: 0) }
        XCTAssertNotEqual(cell("q\u{307}\u{323}"), cell("q\u{323}\u{307}"))
        XCTAssertNotEqual(cell("\u{FA19}"), cell("\u{795E}"))
        XCTAssertEqual(cell("e\u{301}"), cell("e\u{301}"))
        XCTAssertTrue(_isPOD(VTCell.self), "no reference to count for each cell")
    }

    /// Text in runs is what it is one byte at a time, whatever is under it and wherever the reads are cut.
    func testRunsOfText() {
        let parts = ["\u{1B}[3;1H日本語日本語日本語", "\u{1B}[3;2Hab", "\u{1B}[?7labcdefghijklmnopqrstuvwxyz\u{1B}[?7h", "\r\nabcdefghijklmnopqrstuvwxyz",
                     "\u{1B}[4hins\u{1B}[4l", "\u{1B}(0qqx\u{1B}(Bq\u{1B}Nq", "e\u{301}x\u{301}", "\u{1B}[?69h\u{1B}[3;8sabcdefghijk\u{1B}[?69l", "ab\u{1B}[5b"]
        let bytes = Array(parts.joined().utf8)
        var whole = VTTerminal(rows: 6, columns: 11, scrollbackLimit: 20), single = whole
        whole.feed(bytes)
        for byte in bytes { single.feed([byte]) }
        XCTAssertEqual(whole.screen.grid, single.screen.grid)
        XCTAssertEqual(Array(whole.screen.scrollback), Array(single.screen.scrollback))
        XCTAssertEqual(whole.screen.cursorColumn, single.screen.cursorColumn)
    }
}
