@testable import CmdsCore
import Foundation
import XCTest

/// Screen rows in VT form (#1047 stage 4): the bytes `ghostty_surface_read_text_vt` writes for the same cells, from
/// Ghostty's `terminal/formatter.zig` (`emit = .vt`, `unwrap = true`, `trim = false`, no palette). Expected strings
/// are written from the Zig code (several are its own tests' expectations).
final class VTScreenTextVTTests: XCTestCase {
    private let esc = "\u{1B}"

    private func terminal(_ input: String, rows: Int = 4, columns: Int = 10, scrollback: Int = 100) -> VTTerminal {
        var terminal = VTTerminal(rows: rows, columns: columns, scrollbackLimit: scrollback)
        _ = terminal.feed(Array(input.utf8))
        return terminal
    }

    /// `input`'s screen rows `range` (all of them when nil) in VT form.
    private func vt(_ input: String, rows: Int = 4, columns: Int = 10, _ range: ClosedRange<Int>? = nil) -> String? {
        let terminal = terminal(input, rows: rows, columns: columns)
        let total = terminal.screen.scrollback.count + terminal.screen.rows
        return terminal.screenTextVT(range ?? 0...(total - 1))
    }

    /// `text` with `ESC` written as `^`, so the expectations read like the Zig tests.
    private func e(_ text: String) -> String { text.replacingOccurrences(of: "^", with: esc) }

    func testPlainText() {
        XCTAssertEqual(vt("hello", 0...0), "hello")
        XCTAssertEqual(vt("hello, world", columns: 20, 0...0), "hello, world")
    }

    func testBoldAndColours() {
        XCTAssertEqual(vt("^[1mhello^[0m".escaped, 0...0), e("^[0m^[1mhello^[0m"))
        XCTAssertEqual(vt("^[31mred^[0m".escaped, 0...0), e("^[0m^[38;5;1mred^[0m"))
        XCTAssertEqual(vt("^[1;31;42mhi^[0m".escaped, 0...0), e("^[0m^[1m^[38;5;1m^[48;5;2mhi^[0m"))
        // The same style set again writes nothing.
        XCTAssertEqual(vt("^[1mhel^[1mlo^[0m".escaped, 0...0), e("^[0m^[1mhello^[0m"))
        // Attributes in the formatter's order, whatever order they were set in.
        XCTAssertEqual(vt("^[53;9;8;7;5;3;2;1mz".escaped, 0...0),
                       e("^[0m^[1m^[2m^[3m^[5m^[7m^[8m^[9m^[53mz^[0m"))
        // Underline styles and the underline colour.
        XCTAssertEqual(vt("^[4ma^[21mb^[4:3;58;5;9mc^[4:4md^[4:5;58:2::1:2:3me^[0m".escaped, 0...0),
                       e("^[0m^[4ma^[0m^[4:2mb^[0m^[4:3m^[58;5;9mc^[0m^[4:4m^[58;5;9md^[0m^[4:5m^[58;2;1;2;3me^[0m"))
    }

    func testStyleChangeMidRowAndBack() {
        XCTAssertEqual(vt("^[1mhello ^[3mworld^[0m!".escaped, columns: 20, 0...0),
                       e("^[0m^[1mhello ^[0m^[1m^[3mworld^[0m!"))
        XCTAssertEqual(vt("^[1mbold^[0mnormal".escaped, columns: 20, 0...0), e("^[0m^[1mbold^[0mnormal"))
    }

    func testPaletteAndRGBColours() {
        XCTAssertEqual(vt("^[38;5;196ma^[38;2;1;2;3mb^[48:2::10:20:30mc^[91;100md^[0m".escaped, 0...0),
                       e("^[0m^[38;5;196ma^[0m^[38;2;1;2;3mb^[0m^[38;2;1;2;3m^[48;2;10;20;30mc^[0m^[38;5;9m^[48;5;8md^[0m"))
    }

    func testBlanksBetweenWords() {
        // Blank cells are stepped over; printed spaces are text.
        XCTAssertEqual(vt("ab^[5Gcd".escaped, 0...0), e("ab^[2Ccd"))
        XCTAssertEqual(vt("ab  cd", 0...0), "ab  cd")
        // The step is taken in the pen of the text before it; the pen changes after.
        XCTAssertEqual(vt("^[41mred^[0m^[10Gx".escaped, 0...0), e("^[0m^[48;5;1mred^[6C^[0mx"))
        XCTAssertEqual(vt("^[1mA^[5GB^[0m".escaped, 0...0), e("^[0m^[1mA^[3CB^[0m"))
    }

    func testCellsWithOnlyABackground() {
        XCTAssertEqual(vt("CPU:^[41m^[K^[0m".escaped, 0...0), e("CPU:^[0m^[48;5;1m^[6X^[6C^[0m"))
        // Runs of different backgrounds are erased one by one; the text after them steps over nothing.
        XCTAssertEqual(vt("^[41m^[2X^[2C^[44m^[2X^[0m^[6Gz".escaped, 0...0),
                       e("^[0m^[48;5;1m^[2X^[2C^[0m^[48;5;4m^[2X^[2C^[1C^[0mz"))
        // A row of nothing but background is kept; text in the same background needs no new pen.
        XCTAssertEqual(vt("^[44m^[2J^[Hab^[0m".escaped, rows: 2, columns: 5),
                       e("^[0m^[48;5;4mab^[3X^[3C^[0m\r\n^[0m^[48;5;4m^[5X^[5C^[0m"))
        // RGB backgrounds.
        XCTAssertEqual(vt("x^[48;2;1;2;3m^[3X^[0m".escaped, 0...0), e("x^[0m^[48;2;1;2;3m^[3X^[3C^[0m"))
    }

    func testWideCharacters() {
        XCTAssertEqual(vt("a漢b", 0...0), "a漢b")
        XCTAssertEqual(vt("^[1m漢^[0m字".escaped, 0...0), e("^[0m^[1m漢^[0m字"))
        XCTAssertEqual(vt("漢^[5G字".escaped, 0...0), e("漢^[2C字"))
        // A wide character that does not fit wraps: its spacer is skipped, the blanks before it carry over to the
        // next row and are written as spaces without the pen before them.
        XCTAssertEqual(vt("^[41mabc^[0m^[10G中".escaped, 0...1), e("^[0m^[48;5;1mabc^[0m      中"))
        // A selection that ends on the spacer takes in the wide character (PageListFormatter's rightWrap).
        XCTAssertEqual(vt("^[41mabc^[0m^[10G中".escaped, 0...0), e("^[0m^[48;5;1mabc^[0m      中"))
    }

    /// A spacer head's background writes nothing, so a row with nothing else is blank (review of #1086).
    func testSpacerHeadAloneIsABlankRow() {
        var first = VTRow(columns: 4)
        first.wrapped = true
        first.hasEdge = true
        first.cells[3].style.background = .indexed(1)
        var second = VTRow(columns: 4)
        second.cells[0] = VTCell(text: "漢", style: VTStyle(), width: 2, link: 0)
        second.cells[1] = VTCell(text: "", style: VTStyle(), width: 0, link: 0)
        var before = VTRow(columns: 4)
        before.cells[0].text = "x"
        // The blank row is only counted; blanks are reset only on a row that continues none (formatter.zig keeps
        // `blank_cells` across a skipped row), so the three after "x" come out as spaces before the wide character.
        XCTAssertEqual(VTScreen.vtText([before, first, second][...]), "x\r\n\r\n   漢")
    }

    func testSoftWrappedRowsJoined() {
        XCTAssertEqual(vt("abcdefghijKLM", 0...1), "abcdefghijKLM")
        XCTAssertEqual(vt("^[1mabcdefghijKL^[0mM".escaped, 0...1), e("^[0m^[1mabcdefghijKL^[0mM"))
        XCTAssertEqual(vt("abcdefghijKLM\r\nend", 0...2), "abcdefghijKLM\r\nend")
        // The wrapped row alone: no line break after it.
        XCTAssertEqual(vt("abcdefghijKLM", 0...0), "abcdefghij")
    }

    func testBlankRowsBetweenAndAtTheEnd() {
        XCTAssertEqual(vt("one\r\n\r\ntwo"), "one\r\n\r\ntwo\r\n")
        XCTAssertEqual(vt("one\r\ntwo", rows: 6), "one\r\ntwo\r\n\r\n\r\n\r\n")
        XCTAssertEqual(vt(""), "\r\n\r\n\r\n", "a blank screen keeps its rows")
        XCTAssertEqual(vt("one\r\n\r\ntwo", 0...1), "one\r\n")
        // The pen is closed before line breaks and after the text.
        XCTAssertEqual(vt("^[41mone\r\n\r\ntwo".escaped),
                       e("^[0m^[48;5;1mone^[0m\r\n\r\n^[0m^[48;5;1mtwo^[0m\r\n"))
    }

    func testHistoryAndScreenRanges() {
        let input = "1\r\n^[1m2^[0m\r\n3\r\n4\r\n5".escaped
        let terminal = terminal(input, rows: 3)
        XCTAssertEqual(terminal.screen.scrollback.count, 2)
        XCTAssertEqual(terminal.screenTextVT(1...3), e("^[0m^[1m2^[0m\r\n3\r\n4"))
        XCTAssertEqual(terminal.screenTextVT(0...4), e("1\r\n^[0m^[1m2^[0m\r\n3\r\n4\r\n5"))
        XCTAssertEqual(terminal.screenTextVT(4...4), "5")
        XCTAssertNil(terminal.screenTextVT(0...5), "past the screen")
        XCTAssertNil(terminal.screenTextVT(-1...0), "before the history")
        // The alternate screen has no history.
        let alternate = self.terminal("1\r\n2\r\n3\r\n4^[?1049h^[HX".escaped, rows: 3)
        XCTAssertEqual(alternate.screenTextVT(0...2), "X\r\n\r\n")
        XCTAssertNil(alternate.screenTextVT(0...3))
    }

    func testHyperlinks() {
        XCTAssertEqual(vt("^]8;;https://example.com^\\link^]8;;^\\ x".escaped, 0...0),
                       e("^]8;;https://example.com^\\link^]8;;^\\ x"))
        XCTAssertEqual(vt("^]8;id=a;https://example.com^\\one^]8;;^\\".escaped, 0...0),
                       e("^]8;id=a;https://example.com^\\one^]8;;^\\"))
        XCTAssertEqual(vt("^]8;;https://example.com^\\ab\r\ncd^]8;;^\\".escaped, 0...1),
                       e("^]8;;https://example.com^\\ab\r\ncd^]8;;^\\"))
        XCTAssertEqual(vt("^]8;;https://example.com^\\ab^[5Gcd^]8;;^\\".escaped, 0...0),
                       e("^]8;;https://example.com^\\ab^[2Ccd^]8;;^\\"))
        XCTAssertEqual(vt("^]8;;https://a.example^\\ab^]8;;https://b.example^\\cd^]8;;^\\".escaped, 0...0),
                       e("^]8;;https://a.example^\\ab^]8;;https://b.example^\\cd^]8;;^\\"))
        XCTAssertEqual(vt("^]8;;https://example.com^\\ab^]8;;^\\\r\ncd".escaped, 0...1),
                       e("^]8;;https://example.com^\\ab\r\n^]8;;^\\cd"))
        // Blanks carried over a wrap are spaces, outside the link.
        XCTAssertEqual(vt("^]8;;https://example.com^\\abc^[10G中^]8;;^\\".escaped, 0...1),
                       e("^]8;;https://example.com^\\abc^]8;;^\\      ^]8;;https://example.com^\\中^]8;;^\\"))
    }

    #if os(macOS)
    func testSessionReadsBothForms() throws {
        let output = "^[1mone^[0m\r\n\r\ntwo".escaped
        let script = "printf '%s' \"$1\"; sleep 2"
        let pty = try VTPTY(executable: "/bin/sh", arguments: ["sh", "-c", script, "sh", output],
                            environment: ["PATH=/usr/bin:/bin"], workingDirectory: nil,
                            size: VTPTYSize(rows: 4, columns: 10))
        let session = VTSession(pty: pty, rows: 4, columns: 10, delegateQueue: DispatchQueue(label: "test.vt-text"))
        session.start()
        defer { session.close() }
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline, !session.visibleText().contains("two") { usleep(20_000) }
        // `ansi: false` is `screenText(_:)` as it was.
        XCTAssertEqual(session.screenText(0...3, ansi: false), session.screenText(0...3))
        XCTAssertEqual(session.screenText(0...3, ansi: true), e("^[0m^[1mone^[0m\r\n\r\ntwo\r\n"))
        XCTAssertNil(session.screenText(0...4, ansi: true))
    }
    #endif

    /// Each row's VT text read back with `TerminalStyledText.parse` gives the row's `styledRows()` text and runs.
    func testRoundTripThroughTheParser() {
        let screens = [
            "^[1mhello ^[3mworld^[0m!".escaped,
            "CPU:^[41m^[K^[0m\r\n^[38;5;196ma^[38;2;1;2;3mb^[48:2::10:20:30mc^[0m d".escaped,
            "^[41mred^[0m^[10Gx\r\n^[7m漢^[0m^[5G^[4:3m字^[0m\r\n^[44m^[2X^[45m^[2X^[0m^[6Gz".escaped,
            "^]8;;https://example.com^\\ab^]8;;^\\  ^[9mcd^[0m\r\n^[5;53mblink^[0m ^[8mhidden^[0m".escaped,
        ]
        for input in screens {
            let terminal = terminal(input, columns: 12)
            let history = terminal.screen.scrollback.count
            for (row, expected) in terminal.screen.styledRows().enumerated() {
                guard let text = terminal.screenTextVT((history + row)...(history + row)) else {
                    return XCTFail("row \(row) of \(input.debugDescription) unread")
                }
                let parsed = TerminalStyledText.parse(text)
                XCTAssertEqual(parsed.text, expected.text, "row \(row) of \(input.debugDescription): \(text.debugDescription)")
                XCTAssertEqual(parsed.runs, expected.runs, "row \(row) of \(input.debugDescription): \(text.debugDescription)")
            }
        }
    }
}

private extension String {
    /// `^` written for `ESC`.
    var escaped: String { replacingOccurrences(of: "^", with: "\u{1B}") }
}
