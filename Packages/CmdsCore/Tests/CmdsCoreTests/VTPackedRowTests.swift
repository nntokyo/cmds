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
        XCTAssertTrue(terminal.screen.grid.contains(where: \.continues))
        for row in terminal.screen.grid {
            let packed = VTPackedRow(row)
            XCTAssertEqual(packed.row, row)
            // `==` leaves this one out.
            XCTAssertEqual([packed.continues, packed.row.continues], [row.continues, row.continues])
            for made in [row, packed.row] { XCTAssertTrue(made.cells[made.used...].allSatisfy { $0 == .blank }) }
            XCTAssertEqual(row.cells.indices.map(packed.cell), row.cells)
            XCTAssertEqual([packed.wrapped ? 1 : 0, packed.prompt.rawValue], [row.wrapped ? 1 : 0, row.prompt.rawValue])
            var links: Set<Int32> = []
            packed.forEachLink { links.insert($0) }
            XCTAssertEqual(links, Set(row.cells.map(\.link)).subtracting([0]))
        }
        XCTAssertEqual(VTPackedRow(VTRow(columns: columns)).row, VTRow(columns: columns))
    }

    /// A line of plain text, most of any history, takes its letters and little more: 10 bytes, and what its object needs.
    func testPlainTextTakesItsLettersOnly() {
        func size(_ text: String) -> Int {
            var t = VTTerminal(rows: 2, columns: 120, scrollbackLimit: 10)
            t.feed(Array(text.utf8))
            let row = t.screen.grid[0], packed = VTPackedRow(row)
            XCTAssertEqual(packed.row, row)
            XCTAssertEqual(row.cells.indices.map(packed.cell), row.cells)
            return packed.size - VTPackedRow.empty.size
        }
        XCTAssertEqual(VTPackedRow.empty.size, 10 + 16 + MemoryLayout<VTPackedRow>.stride)
        let letters = String(repeating: "x", count: 100)
        XCTAssertEqual(size(letters), 100)
        XCTAssertEqual(size(String(repeating: "日", count: 50)), 400, "four bytes a cell")
        // One colour for all of them, one letter of another: a run each time the look changes.
        let run = size("\u{1B}[31m" + letters) - 100
        XCTAssertEqual(run, 40)
        XCTAssertEqual(size(letters + "\u{1B}[31mx"), 101 + 2 * run)
        XCTAssertEqual(size("\u{1B}[41m   \u{1B}[m"), 3 + run, "blanks with a background")
        XCTAssertEqual(size("\u{1B}[31m日本\u{1B}[m語x"), 7 * 4 + 2 * run, "wide, in two runs")
        // Rows that fill what malloc hands out to the last byte.
        for count in [6, 22, 38, 102] { XCTAssertEqual(size(String(repeating: "x", count: count)), count) }
    }

    /// Rows whose cells all differ from blank ones by a link or a meaning only, and one with an edge.
    func testRowsOfOneRun() throws {
        func first(_ text: String, columns: Int = 40) -> VTRow {
            var t = VTTerminal(rows: 3, columns: columns, scrollbackLimit: 10)
            t.feed(Array(text.utf8))
            return t.screen.grid[0]
        }
        let linked = first("\u{1B}]8;;http://a/\u{7}link\u{1B}]8;;\u{7}"), typed = first("\u{1B}]133;B\u{7}typed")
        let edge = first(String(repeating: "x", count: 39) + "日")
        XCTAssertNotEqual(linked.cells[0].link, 0)
        XCTAssertNotEqual(typed.cells[0].semantic, .output)
        XCTAssertTrue(edge.hasEdge && edge.wrapped)
        for row in [linked, typed, edge] {
            let packed = VTPackedRow(row)
            XCTAssertEqual(packed.row, row)
            XCTAssertEqual(row.cells.indices.map(packed.cell), row.cells)
            XCTAssertEqual(packed.row.hasEdge, row.hasEdge)
        }
        var links: [Int32] = []
        VTPackedRow(linked).forEachLink { links.append($0) }
        XCTAssertEqual(links, [linked.cells[0].link])
    }

    private static func row(of count: Int) -> VTRow {
        VTRow(cells: Array(repeating: VTCell(text: "x", style: VTStyle(), width: 1, link: 0), count: count), used: count,
              wrapped: false, hasEdge: false, continues: false, prompt: .none)
    }

    /// Each attribute by itself ends a run, whichever bytes of a cell hold it.
    func testEveryAttributeEndsARun() {
        var changes: [(inout VTCell) -> Void] = [
            { $0.link = 1 }, { $0.link = 1 << 30 }, { $0.semantic = .input }, { $0.semantic = .prompt },
            { $0.style.bold = true }, { $0.style.faint = true }, { $0.style.italic = true }, { $0.style.underline = .dashed },
            { $0.style.blink = true }, { $0.style.inverse = true }, { $0.style.invisible = true },
            { $0.style.strikethrough = true }, { $0.style.overline = true },
        ]
        for color in [VTColor.indexed(0), .indexed(255), .rgb(0, 0, 1), .rgb(1, 0, 0)] {
            changes += [{ $0.style.foreground = color }, { $0.style.background = color }, { $0.style.underlineColor = color }]
        }
        let plain = VTPackedRow(Self.row(of: 9))
        for (n, change) in changes.enumerated() {
            for column in [0, 4, 8] {
                var row = Self.row(of: 9)
                change(&row.cells[column])
                let packed = VTPackedRow(row)
                XCTAssertEqual(packed.row, row, "\(n) at \(column)")
                XCTAssertEqual(packed.size - plain.size, column == 4 ? 120 : 80, "\(n) at \(column)")
            }
        }
    }

    /// Rows scrolled in, up and down, have the background of the time, whatever the ones before had.
    func testScrolledInRowsHaveTheBackgroundOfTheTime() {
        var red = VTStyle()
        red.background = .indexed(1)
        func grid(_ scroll: String) -> [VTRow] {
            var t = VTTerminal(rows: 5, columns: 4, scrollbackLimit: 10)
            t.feed(Array(("1\r\n2\r\n3\r\n4\r\n5\u{1B}[2;4r\u{1B}[41m" + scroll).utf8))
            XCTAssertEqual(t.screen.scrollback.count, 0)
            XCTAssertEqual([t.screen.grid[0].text, t.screen.grid[4].text], ["1", "5"])
            return t.screen.grid
        }
        let colored = VTRow(columns: 4, style: red), plain = VTRow(columns: 4)
        XCTAssertEqual(Array(grid("\u{1B}[2S\u{1B}[m\u{1B}[4;1H\n")[1...3]), [colored, colored, plain])
        XCTAssertEqual(Array(grid("\u{1B}[2T\u{1B}[m\u{1B}[2;1H\u{1B}M")[1...3]), [plain, colored, colored])
        XCTAssertEqual(grid("\u{1B}[T").map(\.text), ["1", "", "2", "3", "5"])
    }

    /// A copy of the terminal (a snapshot) keeps its rows while the other scrolls.
    func testACopyKeepsItsRows() {
        var t = VTTerminal(rows: 3, columns: 4, scrollbackLimit: 10)
        t.feed(Array("a\r\nb\r\nc".utf8))
        let held = t
        t.feed(Array("\r\n\r\n\r\n".utf8))
        XCTAssertEqual(held.screen.grid.map(\.text), ["a", "b", "c"])
        XCTAssertEqual(held.screen.scrollback.count, 0)
        XCTAssertEqual(t.screen.grid, Array(repeating: VTRow(columns: 4), count: 3))
        XCTAssertEqual(t.screen.scrollback.map(\.text), ["a", "b", "c"])
    }

    /// Text over the halves of two wide characters, between margins: what is left of them gets the background.
    func testHalvesBesideARunBetweenMargins() {
        var t = VTTerminal(rows: 2, columns: 8)
        t.feed(Array("日本語\u{1B}[?69h\u{1B}[2;3s\u{1B}[41m\u{1B}[1;2Hab".utf8))
        let cells = t.screen.grid[0].cells
        XCTAssertEqual(cells.map(\.text), ["", "a", "b", "", "語", "", "", ""])
        XCTAssertEqual(cells.map(\.width), [1, 1, 1, 1, 2, 0, 1, 1])
        XCTAssertEqual(cells.map { $0.style.background == .indexed(1) }, [true, true, true, true, false, false, false, false])
    }

    /// What a reflow asks of a row.
    func testWhetherARowFits() {
        func rows(_ text: String, columns: Int = 10) -> [VTPackedRow] {
            var t = VTTerminal(rows: 3, columns: columns, scrollbackLimit: 10)
            t.feed(Array(text.utf8))
            return t.screen.grid.map { VTPackedRow($0) }
        }
        XCTAssertEqual([3, 2].map(rows("abc")[0].fit), [.whole, .no])
        XCTAssertEqual([4, 3].map(rows("日本")[0].fit), [.whole, .no])
        let line = rows("0123456789abc")
        XCTAssertEqual([line[0].fit(40), line[1].fit(40), line[2].fit(40)], [.no, .no, .blank], "wrapped, its rest, empty")
        XCTAssertEqual(rows("\u{1B}]133;A\u{7}")[0].fit(1), .whole, "empty with a prompt's mark")
        XCTAssertEqual(rows("\u{1B}[31mabc\u{1B}[md")[0].fit(4), .whole, "in runs")
        var red = VTCell.blank
        red.style.foreground = .indexed(1)
        let styled = VTRow(cells: [red], used: 1, wrapped: false, hasEdge: false, continues: false, prompt: .continuation)
        XCTAssertEqual(VTPackedRow(styled).fit(4), .no, "a blank kept for its style")
        XCTAssertEqual(VTPackedRow(styled).row, styled)
    }

    /// libghostty's limits: bytes of its pages, so rows by the width, or lines; and never more bytes than that here.
    func testTheHistorysLimits() {
        var limits = VTScrollbackLimits()
        // Measured with libghostty: 71,488 to 72,078 rows of 80 columns, 28,775 to 29,012 of 200.
        XCTAssertEqual(limits.rows(columns: 80), 72_145)
        XCTAssertEqual(limits.rows(columns: 200), 29_073)
        limits.bytes = 10_000
        XCTAssertEqual(limits.rows(columns: 80), 1154, "two pages at least")
        limits.bytes = 0
        XCTAssertEqual(limits.rows(columns: 80), 0)
        limits.bytes = .max
        XCTAssertEqual(limits.rows(columns: 80), .max)
        limits = VTScrollbackLimits()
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
        limits.bytes = 800_000
        t.screen.scrollbackLimits = limits
        XCTAssertEqual(t.screen.scrollbackLimit, 4452)
        print(5_000) { "\($0)" }
        XCTAssertEqual(t.screen.scrollback.count, 4452)
        t.resize(rows: 4, columns: 40)
        XCTAssertEqual(t.screen.scrollback.count, 4452, "a resize drops nothing")
        XCTAssertEqual(t.screen.scrollbackLimit, 2280, "half as many of twice the width")
        XCTAssertEqual(t.screen.scrollback.last?.text, "4996")
        print(100) { "\($0)" }
        XCTAssertEqual(t.screen.scrollback.count, 4352)
        print(3_000) { "\($0)" }
        XCTAssertEqual(t.screen.scrollback.count, 2280)
        // Every cell of another colour.
        let removed = t.screen.scrollback.pruned
        print(1_500) { n in (0..<30).map { "\u{1B}[38;5;\(($0 + n) % 256)mx" }.joined() }
        XCTAssertLessThanOrEqual(t.screen.scrollback.bytes, 800_000)
        XCTAssertLessThan(t.screen.scrollback.count, 700)
        XCTAssertGreaterThan(t.screen.scrollback.pruned, removed)
        t.resize(rows: 4, columns: 7)
        XCTAssertLessThanOrEqual(t.screen.scrollback.bytes, 810_000)
        XCTAssertEqual(t.screen.scrollback.bytes, t.screen.scrollback.indices.reduce(0) { $0 + t.screen.scrollback.packed($1).size })
    }

    /// How far a row is written, through text, scrolling and what writes elsewhere.
    func testHowFarARowIsWritten() {
        var t = VTTerminal(rows: 2, columns: 50)
        t.feed(Array("0123456789012345\r\nabc".utf8))
        XCTAssertEqual(t.screen.grid.map(\.used), [16, 3])
        t.feed(Array("\r\n".utf8))
        XCTAssertEqual(t.screen.grid.map(\.used), [3, 0], "the row that scrolled off is used anew")
        XCTAssertEqual(t.screen.grid[1], VTRow(columns: 50))
        t.feed(Array("\u{1B}[40Gz\u{1B}[1;1Hx".utf8))
        XCTAssertEqual(t.screen.grid.map(\.used), [3, 40])
        t.feed(Array("\u{1B}[41m\r\n\r\n".utf8))
        XCTAssertEqual(t.screen.grid[1].used, 50, "blanks with a background are not blank")
        t.feed(Array("\u{1B}[m\r\n\r\n日本語é\r\n".utf8))
        XCTAssertEqual(t.screen.grid.map(\.used), [7, 0], "characters one by one and in runs")
    }

    /// A selection and a scrolled viewport stay on their text in history lines that wrap anew.
    func testPointsInTheHistoryMoveWithTheirText() throws {
        var t = VTTerminal(rows: 4, columns: 40, scrollbackLimit: 500)
        t.feed(Array((0..<60).map { "line\($0) " + String(repeating: "word ", count: $0 % 5 * 4) + "end\($0)." }.joined(separator: "\r\n").utf8))
        func find(_ word: String) throws -> VTSelection {
            let row = try XCTUnwrap((0..<t.screen.screenRowCount).first { t.screen.screenRow($0).text.contains(word) })
            let text = t.screen.screenRow(row).text
            let column = text.distance(from: text.startIndex, to: try XCTUnwrap(text.range(of: word)).lowerBound)
            return VTSelection(start: .init(row: row, column: column), end: .init(row: row, column: column + word.count - 1))
        }
        for word in ["end9.", "line14", "end14.", "line33"] {
            t.screen.selection = try find(word)
            t.screen.scrollViewport(.row(try find("line24").start.row))
            for columns in [23, 61, 9, 40] {
                t.resize(rows: 4, columns: columns)
                XCTAssertEqual(t.screen.selectionText(), word, "\(columns)")
                XCTAssertTrue(t.screen.screenRow(t.screen.viewportTop).text.hasPrefix("line24"), "\(columns)")
            }
        }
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
            // The screen may end in other blank rows, and the cell the cursor is in belongs to the last line.
            func lines(_ t: VTTerminal) -> [VTRow] {
                Array((t.screen.scrollback + t.screen.grid).reversed().drop { $0.text.isEmpty }.dropFirst().prefix(20))
            }
            XCTAssertEqual(lines(t), lines(terminal(columns)), "\(columns)")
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
                for byte in text.utf8 { single.printScalar(Unicode.Scalar(byte)) }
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

    /// The same for runs of characters of two columns: at odd and even columns, at the edges, over what was there.
    func testWideRunsAreTheirCharacters() {
        let states = ["", "\u{1B}[3;5H", "\u{1B}[3;4H", "\u{1B}[6;10H", "\u{1B}[6;11H", "\u{1B}[6;11H.", "\u{1B}[?7l\u{1B}[2;8H", "\u{1B}[?7l\u{1B}[2;11H.",
                      "\u{1B}[4h", "abcdef\u{1B}[1;2H\u{1B}[4h", "\u{1B}(0", "\u{1B}(B", "\u{1B}N", "\u{600}", String(repeating: "\u{600}", count: 65), "\u{1100}", "e\u{301}", "\u{1F468}\u{200D}",
                      "\u{1B}[?69h\u{1B}[3;8s\u{1B}[6;5H", "\u{1B}[?69h\u{1B}[3;7s\u{1B}[6;4H", "\u{1B}[?69h\u{1B}[3;8s\u{1B}[6;10H",
                      "\u{1B}[?69h\u{1B}[3;8s\u{1B}[1;1H", "\u{1B}[?69h\u{1B}[5;6s\u{1B}[2;5H", "\u{1B}[31;44m\u{1B}]8;;http://a/\u{7}",
                      "\u{1B}]133;A\u{7}\u{1B}[6;8H", "\u{1B}[2;5r\u{1B}[5;9H"]
        let before = ["", "\u{1B}[H" + String(repeating: "本日", count: 16) + "\u{1B}[1;2H", "\u{1B}[H" + String(repeating: "a", count: 60) + "\u{1B}[2;1H",
                      "\u{1B}[H " + String(repeating: "漢", count: 30) + "\u{1B}[2;1H", "\u{1B}[H1234567890\u{1B}[41m日\u{1B}[m\u{1B}[2;1H"]
        for columns in [1, 2, 3, 10, 11] {
            for state in states.flatMap({ state in before.map { $0 + state } }) {
                for text in ["日", "日本", "日本語、カナ", String(repeating: "日本語ー。Ａ　", count: 7)] {
                    var terminal = VTTerminal(rows: 6, columns: columns, scrollbackLimit: 20)
                    terminal.feed(Array(state.utf8))
                    var run = terminal.screen, single = terminal.screen
                    let bytes = Array(text.utf8)
                    bytes.withUnsafeBufferPointer {
                        XCTAssertEqual(VTWidth.endOfWideRun($0, from: 0), bytes.count)
                        run.printWide($0)
                    }
                    for scalar in text.unicodeScalars { single.printScalar(scalar) }
                    let name = "\(columns) " + (state + "|" + text).debugDescription
                    for next in ["\u{3099}", "\u{FE0F}", "x"] {
                        XCTAssertEqual(run.grid, single.grid, name)
                        XCTAssertEqual(run.grid.map(\.continues), single.grid.map(\.continues), name)
                        XCTAssertEqual(Array(run.scrollback), Array(single.scrollback), name)
                        XCTAssertEqual([run.cursorRow, run.cursorColumn, run.pendingWrap ? 1 : 0],
                                       [single.cursorRow, single.cursorColumn, single.pendingWrap ? 1 : 0], name)
                        for row in run.grid { XCTAssertTrue(row.cells[row.used...].allSatisfy { $0 == .blank }, name) }
                        for scalar in next.unicodeScalars { run.printScalar(scalar); single.printScalar(scalar) }
                        run.repeatLast(1)
                        single.repeatLast(1)
                    }
                }
            }
        }
    }

    /// A run ends before what is narrow, joins, is not UTF-8 or is cut off.
    func testWhereAWideRunEnds() {
        func end(_ bytes: [UInt8]) -> Int { bytes.withUnsafeBufferPointer { VTWidth.endOfWideRun($0, from: 0) } }
        func end(_ text: String) -> Int { end(Array(text.utf8)) }
        XCTAssertEqual(end("日本a"), 6)
        XCTAssertEqual(end("か\u{3099}"), 3, "a voiced mark of its own joins")
        XCTAssertEqual(end("日ｱ"), 3, "half-width")
        XCTAssertEqual(end("日\u{E0100}"), 3, "four bytes, the last three of which are not a character")
        XCTAssertEqual(end([0xC6, 0x97, 0xA5]), 0)
        XCTAssertEqual(end([0xE6, 0x97, 0xA5, 0x96, 0x97, 0xA5]), 3, "strays")
        XCTAssertEqual(end("日한"), 3, "syllables join with jamo")
        XCTAssertEqual(end("é"), 0)
        XCTAssertEqual(end([0xE6, 0x97, 0xA5, 0xE6, 0x9C]), 3, "cut off")
        XCTAssertEqual(end([0xE6, 0x97, 0x41]), 0)
        XCTAssertEqual(end([0xE6, 0x41, 0xA5]), 0)
        XCTAssertEqual(end([0xE0, 0x80, 0x80]), 0)
        XCTAssertEqual(end([0xED, 0xA0, 0x80]), 0)
        // All that may be in one: none shares a cell with the one before it, whichever that is.
        for value in UInt32(0x1000)...0xFFFF {
            guard let scalar = Unicode.Scalar(value), VTWidth.standsAlone(scalar) else { continue }
            XCTAssertEqual(VTWidth.width(of: scalar), 2)
            XCTAssertFalse(VTWidth.extends(scalar, cluster: ["日"]) || VTWidth.extends("日", cluster: [scalar]), "\(value)")
        }
    }

    /// Text comes out the same wherever the reads are cut.
    func testRunsOfText() {
        let parts = ["\u{1B}[3;1H日本語日本語日本語", "\u{1B}[4h日本\u{1B}[4lか\u{3099}が、한글ｱ日\u{FE0F}", "\u{1B}[3;2Hab", "\u{1B}[?7labcdefghijklmnopqrstuvwxyz\u{1B}[?7h", "\r\nabcdefghijklmnopqrstuvwxyz",
                     "\u{1B}[4hins\u{1B}[4l", "\u{1B}(0qqx\u{1B}(Bq\u{1B}Nq", "e\u{301}x\u{301}", "\u{1B}[?69h\u{1B}[3;8sabcdefghijk\u{1B}[?69l", "ab\u{1B}[5b", "\u{1B}]2;日本語\u{7}", "\u{1B}(B日本語\u{E0100}字"]
        var whole = VTTerminal(rows: 6, columns: 11, scrollbackLimit: 20), single = whole
        // After each part: the next ones write over it.
        for part in parts {
            whole.feed(Array(part.utf8))
            for byte in part.utf8 { single.feed([byte]) }
            XCTAssertEqual(whole.screen.grid, single.screen.grid, part.debugDescription)
            XCTAssertEqual(Array(whole.screen.scrollback), Array(single.screen.scrollback), part.debugDescription)
            XCTAssertEqual([whole.screen.cursorRow, whole.screen.cursorColumn], [single.screen.cursorRow, single.screen.cursorColumn],
                           part.debugDescription)
        }
    }

    /// What is known of a row written in one style is true whatever was written over it, and the history keeps the same as
    /// when its cells are compared.
    func testRowsKnownToBePlain() {
        let parts = ["plain text", "\u{1B}[32mgreen", "\u{1B}[m", "\u{1B}[41m", "日本語", "é ÿ", "Жук", "e\u{301}", "\u{1B}[1;9H", "\u{1B}[5G", "\u{1B}[30G", "\r", "\r\n", "\u{1B}[K", "\u{1B}[1K",
                     "\u{1B}[2P", "\u{1B}[3@", "\u{1B}[2X", "\u{1B}[1\"q", "\u{1B}[0\"q", "\u{1B}]8;;http://a/\u{7}", "\u{1B}]8;;\u{7}", "\u{1B}]133;A\u{7}", "\u{1B}]133;C\u{7}", "   ",
                     "\u{1B}[2L", "\u{1B}[M", "\u{1B}[4h", "\u{1B}[4l", "0123456789012345678901234567890123456789", "\t", "\u{8}", "\u{1B}[S", "\u{1B}[T", "\u{1B}[m\u{1B}[H\u{1B}[2J",
                     "\u{1B}#8", "\u{1B}[?69h\u{1B}[5;20s", "\u{1B}[?69l", "\u{1B}[?1049h", "\u{1B}[?1049l", "\u{1B}]133;B\u{7}"]
        var terminal = VTTerminal(rows: 5, columns: 32, scrollbackLimit: 50), seed: UInt64 = 1047, plain = 0, coloured = 0, others = 0
        for step in 0..<6000 {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            terminal.feed(Array(parts[Int(seed >> 33) % parts.count].utf8))
            if step % 500 == 499 { terminal.resize(rows: 5, columns: step % 1000 == 999 ? 32 : 27) }
            for row in terminal.screen.grid {
                let written = row.cells[..<row.used]
                if !row.isPlain {
                    others += 1
                } else if let first = written.first {
                    XCTAssertTrue(written.allSatisfy { $0.sharesAttributes(with: first) && $0.width == 1 && $0.glyph.value <= 0xFF }, "step \(step)")
                    plain += 1
                    if !first.sharesAttributes(with: .blank) { coloured += 1 }
                }
                var unknown = row
                unknown.cells = row.cells
                XCTAssertFalse(unknown.isPlain)
                let packed = VTPackedRow(row), compared = VTPackedRow(unknown)
                XCTAssertEqual(packed.row, row, "step \(step)")
                XCTAssertEqual(packed.size, compared.size, "step \(step)")
            }
        }
        XCTAssertGreaterThan(plain, 200)
        XCTAssertGreaterThan(coloured, 50)
        XCTAssertGreaterThan(others, 1000)
    }
}
