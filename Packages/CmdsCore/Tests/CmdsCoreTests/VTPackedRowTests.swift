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
            for made in [row, packed.row] { XCTAssertTrue(made.cells[made.used...].allSatisfy { $0 == .blank }) }
            XCTAssertEqual(row.cells.indices.map(packed.cell), row.cells)
            XCTAssertEqual([packed.wrapped ? 1 : 0, packed.prompt.rawValue], [row.wrapped ? 1 : 0, row.prompt.rawValue])
            var links: Set<Int32> = []
            packed.forEachLink { links.insert($0) }
            XCTAssertEqual(links, Set(row.cells.map(\.link)).subtracting([0]))
        }
        XCTAssertEqual(VTPackedRow(VTRow(columns: columns)).row, VTRow(columns: columns))
    }

    /// libghostty's limits: bytes of its pages, so rows by the width, or lines; and never more bytes than that here.
    func testTheHistorysLimits() {
        var limits = VTScrollbackLimits()
        XCTAssertEqual(limits.rows(columns: 80), 72_916)
        XCTAssertEqual(limits.rows(columns: 200), 29_384)
        limits.lines = 20
        var t = VTTerminal(rows: 4, columns: 20)
        t.screen.scrollbackLimits = limits
        func print(_ count: Int, _ line: (Int) -> String) { t.feed(Array((0..<count).map { line($0) + "\r\n" }.joined().utf8)) }
        print(3_000) { "\($0)" }
        XCTAssertEqual(t.screen.scrollback.count, 20)
        XCTAssertEqual(t.screen.scrollback.last?.text, "2996")
        t.feed(Array("\u{1B}c".utf8))
        XCTAssertEqual(t.screen.scrollbackLimits, limits, "the user's, not the program's")

        limits.lines = .max
        limits.bytes = 100_000
        t.screen.scrollbackLimits = limits
        XCTAssertEqual(t.screen.scrollbackLimit, 562)
        print(700) { "\($0)" }
        XCTAssertEqual(t.screen.scrollback.count, 562)
        t.resize(rows: 4, columns: 40)
        XCTAssertEqual(t.screen.scrollback.count, 288, "half as many of twice the width")
        XCTAssertEqual(t.screen.scrollback.last?.text, "696")
        // Every cell of another colour.
        let removed = t.screen.scrollback.pruned
        print(400) { n in (0..<30).map { "\u{1B}[38;5;\(($0 + n) % 256)mx" }.joined() }
        XCTAssertLessThanOrEqual(t.screen.scrollback.bytes, 100_000)
        XCTAssertLessThan(t.screen.scrollback.count, 100)
        XCTAssertGreaterThan(t.screen.scrollback.pruned, removed)
        t.resize(rows: 4, columns: 7)
        XCTAssertLessThanOrEqual(t.screen.scrollback.bytes, 110_000)
        XCTAssertEqual(t.screen.scrollback.bytes, t.screen.scrollback.indices.reduce(0) { $0 + t.screen.scrollback.packed($1).size })
    }

    /// The history after a resize is what the same text gives at that width from the start: lines that fit, that wrap, that
    /// wrapped before, empty ones, wide characters at the edge.
    func testTheHistoryAtAnotherWidth() {
        let lines = (0..<60).map { i in
            String(repeating: ["ab", "日本", "x y ", "é"][i % 4], count: i * 7 % 23) + "\u{1B}[3\(i % 8)m\(i)\u{1B}[m"
        }
        let bytes = Array(lines.joined(separator: "\r\n").utf8)
        func terminal(_ columns: Int) -> VTTerminal {
            var t = VTTerminal(rows: 5, columns: columns, scrollbackLimit: 40)
            t.feed(bytes)
            return t
        }
        var resized = terminal(200)
        for columns in [30, 11, 12, 60, 7, 200] {
            // From a history that was never cut short at a narrower width.
            var t = terminal(200)
            t.resize(rows: 5, columns: columns)
            let fresh = terminal(columns)
            XCTAssertEqual(t.screen.scrollback.map(\.text).suffix(20), fresh.screen.scrollback.map(\.text).suffix(20), "\(columns)")
            resized.resize(rows: 5, columns: columns)
            XCTAssertTrue(resized.screen.scrollback.allSatisfy { $0.cells.count == columns })
        }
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

    /// A full table knows its clusters still, and takes no new ones.
    func testAFullTableOfClusters() {
        let table = VTCellText.Clusters(limit: 2)
        var quota = 9
        func index(_ before: UInt32) -> UInt32? { table.index(of: .init(before: before, last: 0x301), quota: &quota) }
        XCTAssertEqual(index(1), 0)
        XCTAssertEqual(index(2), 1)
        XCTAssertNil(index(3))
        XCTAssertEqual(index(1), 0)
        XCTAssertEqual(quota, 7)
    }

    /// A terminal that made up too many clusters shows no more new ones; what it shows stays, and others go on.
    func testOneTerminalsManyClusters() {
        var many = VTTerminal(rows: 3, columns: 40), other = many
        many.screen.clusterQuota = 100
        // Marks no other test puts together.
        let marks = (UInt32(0x1DC0)...0x1DDF).compactMap(Unicode.Scalar.init)
        many.feed(Data("e\u{301}\r\n".utf8))
        for a in marks { for b in marks { many.feed(Data("\rx\(a)\(b)".utf8)) } }
        XCTAssertEqual(many.screen.clusterQuota, 0)
        var reset = many
        reset.feed(Data("\u{1B}c".utf8))
        XCTAssertEqual(reset.screen.clusterQuota, 0, "a reset does not give more")
        XCTAssertEqual(many.screen.grid[0].cells[0].text.unicodeScalars.count, 2)
        XCTAssertEqual(many.screen.grid[1].cells[0].text, "x", "without its marks, not without its letter")
        XCTAssertEqual(many.screen.cursorColumn, 1)
        many.feed(Data("\r\ne\u{301}".utf8))
        XCTAssertEqual(many.screen.grid[2].cells[0].text, "e\u{301}", "known ones still show")
        other.feed(Data("y\u{1DC0}\u{1DC1}".utf8))
        XCTAssertEqual(Array(other.screen.grid[0].cells[0].text.unicodeScalars), ["y", "\u{1DC0}", "\u{1DC1}"])
    }

    /// The table of widths and joining says what looking each character up says.
    func testTheTableOfWidths() {
        for value in UInt32(0xA0)..<0x10000 {
            guard let scalar = Unicode.Scalar(value) else { continue }
            XCTAssertEqual(VTWidth.width(of: scalar), VTWidth.lookUpWidth(of: scalar), "\(value)")
            for before in ["a", "\u{AC00}", "\u{1100}", "\u{200D}", "\u{1F468}", "\u{2764}"] as [Unicode.Scalar] {
                XCTAssertEqual(VTWidth.extends(scalar, cluster: ["\u{2764}", before]),
                               VTWidth.lookUpExtends(scalar, first: "\u{2764}", last: before, count: 2), "\(value)")
            }
        }
    }

    /// Text in runs is what it is character by character, whatever state the screen is in.
    func testRunsAreTheirCharacters() {
        let states = ["", "\u{1B}[3;5H", "\u{1B}[6;11H.", "\u{1B}[?7l\u{1B}[2;9H", "\u{1B}[4h", "\u{1B}(0", "\u{1B}N", "\u{1B}[?69h\u{1B}[3;8s\u{1B}[6;5H",
                      "\u{1B}[?69h\u{1B}[3;8s\u{1B}[6;10H", "\u{1B}[31;44m\u{1B}]8;;http://a/\u{7}", "\u{1B}]133;A\u{7}\u{1B}[6;8H",
                      "\u{1B}[H" + String(repeating: "日本", count: 14) + "\u{1B}[1;2H", "\u{1B}[2;5r\u{1B}[5;9H"]
        for state in states {
            for text in ["a", "`q~ ", "0123456789", String(repeating: "abcdefg ", count: 12)] {
                var terminal = VTTerminal(rows: 6, columns: 11, scrollbackLimit: 20)
                terminal.feed(Array(state.utf8))
                var run = terminal.screen, single = terminal.screen
                Array(text.utf8).withUnsafeBufferPointer { run.printASCII($0) }
                for byte in text.utf8 { single.printScalar(single.charset.map(Unicode.Scalar(byte))) }
                // What follows depends on what was kept of the last character.
                run.printScalar("\u{301}")
                run.repeatLast(2)
                single.printScalar("\u{301}")
                single.repeatLast(2)
                let name = (state + "|" + text).debugDescription
                XCTAssertEqual(run.grid, single.grid, name)
                XCTAssertEqual(Array(run.scrollback), Array(single.scrollback), name)
                XCTAssertEqual([run.cursorRow, run.cursorColumn, run.pendingWrap ? 1 : 0],
                               [single.cursorRow, single.cursorColumn, single.pendingWrap ? 1 : 0], name)
            }
        }
    }

    /// Text comes out the same wherever the reads are cut.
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
