import XCTest
@testable import CmdsCore

/// The corpus replayed into `VTTerminal` (#1047): the screen must not depend on where reads cut the bytes, and must
/// match libghostty's screen for every case that has one.
final class VTCorpusTests: XCTestCase {
    private func screen(_ terminal: VTTerminal) -> VTCorpus.Screen { VTCorpus.Screen(terminal, historyRows: 1000) }

    func testEveryCaseLoads() throws {
        let cases = try VTCorpus.cases()
        XCTAssertGreaterThanOrEqual(cases.count, 3)
        for c in cases {
            XCTAssertFalse(c.output.isEmpty, c.name)
            XCTAssertLessThanOrEqual(c.output.count, VTCorpus.maxCaseBytes, c.name)
        }
    }

    func testChunkingDoesNotChangeTheScreen() throws {
        for c in try VTCorpus.cases() {
            let whole = screen(VTCorpus.replay(c))
            for seed in UInt64(0)..<40 {
                let cuts = VTCorpus.randomCuts(length: c.output.count, count: 1 + Int(seed % 16), seed: seed)
                let chunked = screen(VTCorpus.replay(c, cuts: cuts))
                XCTAssertEqual(chunked, whole, "\(c.name): cuts \(cuts) (seed \(seed)) change the screen")
            }
            let byteByByte = screen(VTCorpus.replay(c, cuts: Array(0..<c.output.count)))
            XCTAssertEqual(byteByByte, whole, "\(c.name): one byte per read changes the screen")
        }
    }

    func testCasesMatchLibghostty() throws {
        let cases = try VTCorpus.cases().filter { $0.expected != nil }
        try XCTSkipIf(cases.isEmpty, "no case has libghostty's screen yet")
        var report: [String] = []
        for c in cases {
            let terminal = VTCorpus.replay(c)
            let differences = VTCorpus.compare(expected: c.expected!, actual: screen(terminal),
                                               columns: terminal.screen.columns)
            if !differences.isEmpty {
                report.append("\(c.name): \(differences.count) rows differ\n  "
                              + differences.prefix(20).map(\.description).joined(separator: "\n  "))
            }
        }
        XCTAssertTrue(report.isEmpty, "\n" + report.joined(separator: "\n"))
    }

    // MARK: What the cases show (until libghostty's screens are recorded)

    func testStylesCase() throws {
        let t = VTCorpus.replay(try VTCorpus.load("styles-wrap"))
        let rows = t.screen.styledRows()
        XCTAssertEqual(rows[0].text, "bold red 208")
        XCTAssertEqual(rows[0].runs.first, StyleRun(column: 0, length: 4, style: TerminalStyle(attributes: .bold)))
        XCTAssertEqual(rows[1].runs.first?.style.foreground, .rgb(10, 20, 30))
        // The blue background reaches the right edge (EL with a background), so the text keeps trailing spaces.
        XCTAssertEqual(rows[2].text, " blue background    ")
        XCTAssertEqual(rows[2].runs, [StyleRun(column: 0, length: 20, style: TerminalStyle(background: .palette(4)))])
        // Exactly 20 columns (7 wide characters, two wide emoji, two spaces): the space and "é" go on the next row.
        XCTAssertEqual(rows[3].text, "日本語と絵文字 👍🏽 🇯🇵")
        XCTAssertEqual(rows[4].text, " e\u{0301}")
        XCTAssertEqual(rows[5].text, "a long line that wra")
        XCTAssertTrue(t.screen.grid[5].wrapped)
        XCTAssertEqual(rows[8].text, "n pane")
        XCTAssertEqual(rows[9].text, "link strike")
        XCTAssertEqual(rows[9].runs, [StyleRun(column: 5, length: 6, style: TerminalStyle(attributes: .strikethrough))])
        XCTAssertNotEqual(t.screen.grid[9].cells[0].link, 0)
        XCTAssertEqual(t.links.count, 1)
    }

    func testAlternateScreenCase() throws {
        let t = VTCorpus.replay(try VTCorpus.load("alternate-screen"))
        XCTAssertFalse(t.screen.onAlternateScreen)
        XCTAssertEqual(t.screen.text.split(separator: "\n").map(String.init), ["first line", "after"])
    }

    func testResizeCase() throws {
        let c = try VTCorpus.load("resize-reflow")
        XCTAssertEqual(c.meta.resizes.count, 1)
        let t = VTCorpus.replay(c)
        XCTAssertEqual(t.screen.columns, 17)
        XCTAssertEqual(t.screen.rows, 8)
        let all = (t.screen.historyStyledRows(maxRows: 100) + t.screen.styledRows()).map(\.text)
        XCTAssertTrue(all.contains("five after the re"), "\(all)")
        XCTAssertTrue(all.contains("two"), "\(all)")
    }

    // MARK: Parts

    func testRecordingFormat() throws {
        func record(_ direction: Character, _ payload: [UInt8]) -> [UInt8] {
            var header = [UInt8](repeating: 0, count: 24)
            for i in 0..<8 { header[i] = UInt8(truncatingIfNeeded: payload.count >> (8 * i)) }
            header[20] = UInt8(ascii: direction.unicodeScalars.first!)
            return header + payload
        }
        let data = record("s", []) + record("o", Array("ab".utf8)) + record("i", Array("typed".utf8))
            + record("o", Array("c".utf8)) + record("e", [])
        XCTAssertEqual(try VTCorpus.outputRecords(Data(data)), Array("abc".utf8))
        XCTAssertThrowsError(try VTCorpus.outputRecords(Data(data.dropLast(30))))
        XCTAssertThrowsError(try VTCorpus.outputRecords(Data(record("o", Array("abc".utf8)).dropLast(1))))
    }

    func testStyledRowsOfTheScreen() {
        var t = VTTerminal(rows: 2, columns: 10)
        t.feed(Array("\u{1B}[1;31mab\u{1B}[0m日\u{1B}[7mc\u{1B}[0m  \u{1B}[42m \u{1B}[0m".utf8))
        let row = t.screen.styledRows()[0]
        // Wide characters count 2 columns; the styled blank at the end keeps the spaces before it.
        XCTAssertEqual(row.text, "ab日c   ")
        XCTAssertEqual(row.runs, [
            StyleRun(column: 0, length: 2, style: TerminalStyle(attributes: .bold, foreground: .palette(1))),
            StyleRun(column: 4, length: 1, style: TerminalStyle(attributes: .inverse)),
            StyleRun(column: 7, length: 1, style: TerminalStyle(background: .palette(2))),
        ])
        XCTAssertEqual(t.screen.styledRows()[1].text, "")
    }

    func testCompareReportsTheFirstDifferenceOfEachRow() {
        typealias Row = VTCorpus.Screen.Row
        let red = TerminalStyle(foreground: .palette(1))
        let expected = VTCorpus.Screen(rows: [Row(text: "abc", runs: []), Row(text: "日x", runs: []),
                                              Row(text: "same", runs: [StyleRun(column: 0, length: 2, style: red)])],
                                       history: [], cursor: [0, 3])
        let actual = VTCorpus.Screen(rows: [Row(text: "abd  ", runs: []), Row(text: "日 x", runs: []),
                                            Row(text: "same", runs: [StyleRun(column: 0, length: 1, style: red)])],
                                     history: [], cursor: [0, 3])
        let differences = VTCorpus.compare(expected: expected, actual: actual, columns: 6)
        XCTAssertEqual(differences.map(\.kind), [.text, .text, .style])
        XCTAssertEqual(differences.map(\.column), [2, 2, 1])
        // Trailing spaces and blanks are the same cell.
        XCTAssertTrue(VTCorpus.compare(expected: expected, actual: expected, columns: 6).isEmpty)
        var moved = expected
        moved.cursor = [1, 0]
        XCTAssertEqual(VTCorpus.compare(expected: expected, actual: moved, columns: 6).map(\.kind), [.cursor])
    }

    func testRandomCutsRepeatForASeed() {
        XCTAssertEqual(VTCorpus.randomCuts(length: 100, count: 5, seed: 7), VTCorpus.randomCuts(length: 100, count: 5, seed: 7))
        XCTAssertTrue(VTCorpus.randomCuts(length: 100, count: 50, seed: 3).allSatisfy { (1..<100).contains($0) })
        XCTAssertEqual(VTCorpus.randomCuts(length: 1, count: 5, seed: 3), [])
    }

    // MARK: Review findings (agy, PR 7a)

    func testRunsPastTheEdgeOrBrokenDoNotTrap() {
        typealias Row = VTCorpus.Screen.Row
        let red = TerminalStyle(foreground: .palette(1))
        for run in [StyleRun(column: 85, length: 2, style: red), StyleRun(column: 5, length: -1, style: red),
                    StyleRun(column: -5, length: 2, style: red), StyleRun(column: Int.max, length: 1, style: red),
                    StyleRun(column: 3, length: Int.max, style: red)] {
            let cells = VTCorpus.cells(Row(text: "abc", runs: [run]), columns: 80)
            XCTAssertLessThanOrEqual(cells.count, VTScreen.maxColumns)
        }
        XCTAssertEqual(VTCorpus.cells(Row(text: "ab", runs: []), columns: -3).count, 2)
    }

    func testTextAndRunsPastTheEdgeAreCompared() {
        typealias Row = VTCorpus.Screen.Row
        let e = VTCorpus.Screen(rows: [Row(text: String(repeating: "a", count: 80), runs: [])], history: [], cursor: [0, 0])
        let a = VTCorpus.Screen(rows: [Row(text: String(repeating: "a", count: 85), runs: [])], history: [], cursor: [0, 0])
        XCTAssertEqual(VTCorpus.compare(expected: e, actual: a, columns: 80).map(\.column), [80])
    }

    func testHistoryOfDifferentLengthsDiffers() {
        typealias Row = VTCorpus.Screen.Row
        let row = Row(text: "old", runs: [])
        let e = VTCorpus.Screen(rows: [], history: [row, row], cursor: [0, 0])
        let a = VTCorpus.Screen(rows: [], history: [row], cursor: [0, 0])
        XCTAssertEqual(VTCorpus.compare(expected: e, actual: a, columns: 10).map(\.row), [-2])
        XCTAssertEqual(VTCorpus.compare(expected: a, actual: e, columns: 10).map(\.kind), [.missingRow])
    }

    func testOwnWidthsShowAWidthDisagreement() {
        // libghostty's row (text only) against a row whose engine gave "x" two cells: "A" lands one column later.
        typealias Row = VTCorpus.Screen.Row
        let e = VTCorpus.Screen(rows: [Row(text: "xA", runs: [])], history: [], cursor: [0, 0])
        let a = VTCorpus.Screen(rows: [Row(text: "xA", runs: [], widths: [2, 1])], history: [], cursor: [0, 0])
        let differences = VTCorpus.compare(expected: e, actual: a, columns: 5)
        XCTAssertEqual(differences.first?.kind, .text)
        XCTAssertEqual(differences.first?.column, 1)
        // The own engine's rows carry their widths.
        var t = VTTerminal(rows: 1, columns: 6)
        t.feed(Array("日a".utf8))
        XCTAssertEqual(VTCorpus.Screen(t, historyRows: 0).rows[0].widths, [2, 1])
    }

    func testRecordingsWithUnknownDirectionsAreRefused() {
        XCTAssertThrowsError(try VTCorpus.outputRecords(Data(count: 24)))
        var bigEndian = [UInt8](repeating: 0, count: 24)
        bigEndian[23] = UInt8(ascii: "o")
        XCTAssertThrowsError(try VTCorpus.outputRecords(Data(bigEndian)))
    }

    func testResizeOffsetsOutsideTheOutputDoNotTrap() throws {
        var c = try VTCorpus.load("styles-wrap")
        let json = #"{"columns": 20, "rows": 12, "resizes": [{"offset": 0, "columns": 10, "rows": 4}]}"#
        c = VTCorpus.Case(name: c.name, output: c.output, meta: try JSONDecoder().decode(VTCorpus.Meta.self, from: Data(json.utf8)),
                          expected: nil)
        XCTAssertEqual(VTCorpus.replay(c).screen.columns, 10)
        XCTAssertEqual(VTCorpus.randomCuts(length: 100, count: -1, seed: 1), [])
    }

    func testPrintedSpacesAreTrimmedLikeBlanks() {
        var t = VTTerminal(rows: 1, columns: 10)
        t.feed(Array("a   ".utf8))
        XCTAssertEqual(t.screen.styledRows()[0].text, "a")
    }
}
