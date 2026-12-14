import XCTest
@testable import CmdsCore

/// Program output in the chat view: escape sequences become styles or go away (#667).
final class ChatStyledTextTests: XCTestCase {
    private let esc = "\u{1B}"

    func testPlainTextIsUnchanged() {
        let text = "a\tb\n  c"
        XCTAssertFalse(ChatStyledText.needsParsing(text))
        XCTAssertEqual(ChatStyledText.lines(text).map(\.text), ["a\tb", "  c"])
        XCTAssertEqual(ChatStyledText.plain(text), text)
    }

    func testColoursAndAttributes() {
        let rows = ChatStyledText.lines("\(esc)[1;31mFAIL\(esc)[0m ok \(esc)[38;5;208mx\(esc)[38;2;1;2;3my\(esc)[m")
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].text, "FAIL ok xy")
        XCTAssertEqual(rows[0].runs, [
            StyleRun(column: 0, length: 4, style: TerminalStyle(attributes: .bold, foreground: .palette(1))),
            StyleRun(column: 8, length: 1, style: TerminalStyle(foreground: .palette(208))),
            StyleRun(column: 9, length: 1, style: TerminalStyle(foreground: .rgb(1, 2, 3))),
        ])
    }

    func testStyleCarriesOverLines() {
        let rows = ChatStyledText.lines("\(esc)[32mone\ntwo\(esc)[0m\nthree")
        XCTAssertEqual(rows.map(\.text), ["one", "two", "three"])
        XCTAssertEqual(rows[1].runs, [StyleRun(column: 0, length: 3, style: TerminalStyle(foreground: .palette(2)))])
        XCTAssertEqual(rows[2].runs, [])
    }

    func testOtherSequencesAndCarriageReturns() {
        XCTAssertEqual(ChatStyledText.plain("\(esc)]0;title\u{07}a\(esc)[2Kb\(esc)]8;;https://x\(esc)\\c\(esc)]8;;\(esc)\\"), "abc")
        XCTAssertEqual(ChatStyledText.plain("line\r\nnext"), "line\nnext")
        // A progress bar redrawn: what stays is the last text, in the colour set before it.
        let rows = ChatStyledText.lines("\(esc)[33m 10%\r 50%\r100%\(esc)[0m done")
        XCTAssertEqual(rows[0].text, "100% done")
        XCTAssertEqual(rows[0].runs, [StyleRun(column: 0, length: 4, style: TerminalStyle(foreground: .palette(3)))])
    }

    func testTabsAndWideCharacters() {
        let rows = ChatStyledText.lines("\(esc)[31m日本\(esc)[0m\tz")
        XCTAssertEqual(rows[0].text, "日本    z")
        XCTAssertEqual(rows[0].runs, [StyleRun(column: 0, length: 4, style: TerminalStyle(foreground: .palette(1)))])
    }

    /// Review findings (#667): a title sequence before a redraw, carriage returns outside program output, long lines,
    /// tab stops after a link.
    func testTitlesCarriageReturnsLongLinesAndLinks() {
        let rows = ChatStyledText.lines("\(esc)]0;title\u{07}\(esc)[31m 10%\r50%")
        XCTAssertEqual(rows[0].text, "50%")
        XCTAssertEqual(rows[0].runs, [StyleRun(column: 0, length: 3, style: TerminalStyle(foreground: .palette(1)))])
        let reset = ChatStyledText.lines("\(esc)[31mred\(esc)]0;t\u{07}\(esc)[0m\rX\nafter")
        XCTAssertEqual(reset.map(\.text), ["X", "after"])
        XCTAssertEqual(reset[0].runs + reset[1].runs, [])
        // Prompts and titles keep every segment of an old Mac (CR) text.
        XCTAssertEqual(ChatStyledText.plain("line1\rline2\rline3"), "line1\nline2\nline3")
        let long = String(repeating: "x", count: ChatStyledText.maxLineLength + 10)
        let cut = ChatStyledText.lines("\(esc)[1m" + long)[0].text
        XCTAssertTrue(cut.hasSuffix("…") && cut.count <= ChatStyledText.maxLineLength + 1, "\(cut.count)")
        let link = ChatStyledText.lines("\(esc)]8;;https://example.com/abcdefgh\(esc)\\ab\(esc)]8;;\(esc)\\\tc")
        XCTAssertEqual(link[0].text, "ab      c")
    }

    /// A style that starts between a letter and its combining mark keeps the rest of the line in place (segments, not
    /// cell columns).
    func testCombiningMarkSplitBySGR() {
        let lines = ChatStyledText.segments("e\(esc)[31m\u{301}x\(esc)[0m y")
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines[0].map(\.text), ["e", "\u{301}x", " y"])
        XCTAssertEqual(lines[0].map(\.style), [.plain, TerminalStyle(foreground: .palette(1)), .plain])
    }

    /// Markdown keeps its tabs and long lines; only escape sequences and stray controls go.
    func testWithoutEscapes() {
        let long = String(repeating: "x", count: 5000)
        XCTAssertEqual(ChatStyledText.withoutEscapes("a\tb \(esc)[31mred\(esc)[0m\u{7}\(esc)]0;title\u{7} " + long),
                       "a\tb red " + long)
        XCTAssertEqual(ChatStyledText.withoutEscapes("plain\ttext"), "plain\ttext")
    }
}
