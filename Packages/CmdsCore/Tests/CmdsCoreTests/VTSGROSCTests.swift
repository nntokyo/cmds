import XCTest
@testable import CmdsCore

final class VTSGROSCTests: XCTestCase {
    private func style(_ sgr: String, from start: VTStyle = VTStyle()) -> VTStyle {
        var t = VTTerminal(rows: 2, columns: 10)
        t.feed(Array("\u{1B}[\(sgr)m".utf8))
        return t.screen.style
    }

    @discardableResult
    private func feed(_ t: inout VTTerminal, _ text: String) -> [VTEvent] { t.feed(Array(text.utf8)) }

    private func osc(_ body: String) -> [VTEvent] {
        var t = VTTerminal(rows: 2, columns: 10)
        t.localHostNames.insert("mac.local")
        return feed(&t, "\u{1B}]\(body)\u{07}")
    }

    // MARK: SGR

    func testBasicAttributesAndResets() {
        let s = style("1;3;4;7;9;31;42;53")
        XCTAssertTrue(s.bold && s.italic && s.inverse && s.strikethrough && s.overline)
        XCTAssertEqual(s.underline, .single)
        XCTAssertEqual(s.foreground, .indexed(1))
        XCTAssertEqual(s.background, .indexed(2))
        XCTAssertEqual(style("1;31;0"), VTStyle())
        XCTAssertEqual(style("1;31;"), style("1;31")) // nothing after the last `;` is no parameter
        XCTAssertEqual(style("1;31;;4"), style("4"))
        XCTAssertEqual(style("95;105").foreground, .indexed(13))
        XCTAssertEqual(style("4:3").underline, .curly)
        XCTAssertEqual(style("4:0").underline, .none)
        XCTAssertEqual(style("21").underline, .double)
    }

    func testColours() {
        XCTAssertEqual(style("38;5;208").foreground, .indexed(208))
        XCTAssertEqual(style("48;2;1;2;3").background, .rgb(1, 2, 3))
        XCTAssertEqual(style("38:2::10:20:30").foreground, .rgb(10, 20, 30))
        XCTAssertEqual(style("38:2:10:20:30").foreground, .rgb(10, 20, 30))
        XCTAssertEqual(style("58:5:9").underlineColor, .indexed(9))
        XCTAssertEqual(style("38;5;1;1").foreground, .indexed(1))
        XCTAssertTrue(style("38;5;1;1").bold)
    }

    func testColoursWithMissingArgumentsRunNothingElse() {
        // 38;5 with no index: the 1 that might follow never becomes bold.
        XCTAssertEqual(style("38;5"), VTStyle())
        XCTAssertEqual(style("38;2;10;20"), VTStyle())
        // Out of range with all arguments there: the colour is skipped, the codes after it run.
        let s = style("38;5;300;1")
        XCTAssertEqual(s.foreground, .default)
        XCTAssertTrue(s.bold)
        XCTAssertTrue(style("38;2;256;0;0;1").bold)
        // ':' inside a ';' colour's arguments: nothing after it runs.
        let m = style("38;5:196;1")
        XCTAssertEqual(m.foreground, .default)
        XCTAssertFalse(m.bold)
        // With sub-parameters only that parameter is dropped.
        let t = style("38:2:1:2;1")
        XCTAssertEqual(t.foreground, .default)
        XCTAssertTrue(t.bold)
        XCTAssertEqual(style("38;9;1").foreground, .default)
    }

    func testStyleReachesCells() {
        var t = VTTerminal(rows: 1, columns: 4)
        feed(&t, "\u{1B}[31ma\u{1B}[0mb")
        XCTAssertEqual(t.screen.grid[0].cells[0].style.foreground, .indexed(1))
        XCTAssertEqual(t.screen.grid[0].cells[1].style.foreground, .default)
    }

    // MARK: OSC

    func testTitleIsCapped() {
        XCTAssertEqual(osc("0;hello"), [.title("hello")])
        XCTAssertEqual(osc("2;日本"), [.title("日本")])
        guard case .title(let long)? = osc("2;" + String(repeating: "x", count: 5000)).first else { return XCTFail() }
        XCTAssertEqual(long.count, VTTerminal.maxTitleLength)
    }

    func testWorkingDirectoryOnlyForThisMac() {
        XCTAssertEqual(osc("7;file:///Users/a/b%20c"), [.workingDirectory("/Users/a/b c")])
        XCTAssertEqual(osc("7;file://localhost/tmp"), [.workingDirectory("/tmp")])
        XCTAssertEqual(osc("7;file://mac.local/tmp"), [.workingDirectory("/tmp")])
        XCTAssertEqual(osc("7;file://other-host/tmp"), [])
        XCTAssertEqual(osc("7;/tmp"), [])
    }

    func testNotificationsAndProgress() {
        XCTAssertEqual(osc("9;Build done"), [.notification(title: "", body: "Build done")])
        XCTAssertEqual(osc("9;42"), [.notification(title: "", body: "42")])
        XCTAssertEqual(osc("9;4;1;50"), [.progress(state: 1, percent: 50)])
        XCTAssertEqual(osc("9;4;1;150"), [.progress(state: 1, percent: 100)])
        XCTAssertEqual(osc("9;4;3"), [.progress(state: 3, percent: nil)])
        XCTAssertEqual(osc("9;4;0;30"), [.progress(state: 0, percent: nil)])
        XCTAssertEqual(osc("9;4;9"), [])
        XCTAssertEqual(osc("9;1;100"), []) // other ConEmu commands
        XCTAssertEqual(osc("777;notify;Title;Body;with;semicolons"),
                       [.notification(title: "Title", body: "Body;with;semicolons")])
        XCTAssertEqual(osc("777;other;x"), [])
        guard case .notification(_, let body)? = osc("9;" + String(repeating: "y", count: 9000)).first else { return XCTFail() }
        XCTAssertEqual(body.count, VTTerminal.maxNotificationBody)
    }

    func testPromptMarksAreFieldExact() {
        XCTAssertEqual(osc("133;A"), [.promptMark("A", exitCode: nil)])
        XCTAssertEqual(osc("133;D;2"), [.promptMark("D", exitCode: 2)])
        XCTAssertEqual(osc("133;D;aid=1"), [.promptMark("D", exitCode: nil)])
        XCTAssertEqual(osc("133;A;cl=m"), [.promptMark("A", exitCode: nil)])
        XCTAssertEqual(osc("133;AB"), [])
        XCTAssertEqual(osc("133;Z"), [])
    }

    func testClipboardWritesAndReads() {
        XCTAssertEqual(osc("52;c;aGVsbG8="), [.clipboardWrite(target: "c", text: "hello")])
        XCTAssertEqual(osc("52;;aGk="), [.clipboardWrite(target: "s0", text: "hi")])
        // A read is reported to the host, never answered by the terminal.
        XCTAssertEqual(osc("52;c;?"), [.clipboardRead(target: "c")])
        XCTAssertEqual(osc("52;c;!!!"), [])
        XCTAssertEqual(osc("52"), [])
    }

    func testLinksOnCellsAndBounded() {
        var t = VTTerminal(rows: 2, columns: 10)
        feed(&t, "\u{1B}]8;;https://example.com\u{1B}\\ab\u{1B}]8;;\u{1B}\\c")
        let id = t.screen.grid[0].cells[0].link
        XCTAssertNotEqual(id, 0)
        XCTAssertEqual(t.links[id], "https://example.com")
        XCTAssertEqual(t.screen.grid[0].cells[1].link, id)
        XCTAssertEqual(t.screen.grid[0].cells[2].link, 0)
        // Separate OSC 8s are separate links, even with the same URI; the same explicit id and URI share one.
        feed(&t, "\u{1B}]8;id=x;https://example.com\u{1B}\\d\u{1B}]8;;\u{1B}\\")
        let named = t.screen.grid[0].cells[3].link
        XCTAssertNotEqual(named, id)
        feed(&t, "\u{1B}]8;id=x;https://example.com\u{1B}\\e\u{1B}]8;;\u{1B}\\")
        XCTAssertEqual(t.screen.grid[0].cells[4].link, named)
        // Many links: the table stays bounded, unused links are dropped, used ones kept.
        for i in 0..<(VTTerminal.maxLinks * 3) {
            feed(&t, "\u{1B}]8;;https://e/\(i)\u{1B}\\\u{1B}]8;;\u{1B}\\")
        }
        XCTAssertLessThanOrEqual(t.links.count, VTTerminal.maxLinks)
        XCTAssertEqual(t.links[id], "https://example.com")
        // Too long or with controls: not linked.
        feed(&t, "\u{1B}]8;;" + String(repeating: "u", count: VTTerminal.maxLinkLength + 1) + "\u{1B}\\x")
        XCTAssertEqual(t.screen.link, 0)
    }

    func testResetKeepsHostNames() {
        var t = VTTerminal(rows: 2, columns: 10)
        t.localHostNames.insert("mac.local")
        feed(&t, "\u{1B}c")
        XCTAssertEqual(feed(&t, "\u{1B}]7;file://mac.local/x\u{07}"), [.workingDirectory("/x")])
    }

    // MARK: Review cases

    func testOSCCommandIsStrictDigitsWithSemicolon() {
        XCTAssertEqual(osc("+2;spoof"), [])
        XCTAssertEqual(osc("-0;spoof"), [])
        var t = VTTerminal(rows: 2, columns: 10)
        XCTAssertEqual(feed(&t, "\u{1B}]9\u{07}\u{1B}]2\u{07}"), [])
    }

    func testClipboardIsFieldExact() {
        XCTAssertEqual(osc("52;c\u{9C}\u{9B}6n;?"), [])
        XCTAssertEqual(osc("52;c\u{7F};?"), [])
        XCTAssertEqual(osc("52;c;??"), [])
        XCTAssertEqual(osc("52;c;?;SGVsbG8="), [])
        XCTAssertEqual(osc("52;c;SGVs;bG8="), [])
        XCTAssertEqual(osc("52;c;SGVsbG8"), [.clipboardWrite(target: "c", text: "Hello")])
        XCTAssertEqual(osc("52;c;"), [.clipboardWrite(target: "c", text: "")])
        XCTAssertEqual(osc("52;c" + String(repeating: "\u{0301}", count: 100) + ";?"), [])
    }

    func testWorkingDirectoryRefusesControlsAndLongPaths() {
        XCTAssertEqual(osc("7;file://localhost/tmp/safe%00/evil"), [])
        XCTAssertEqual(osc("7;file://localhost/tmp/a%0Ab"), [])
        XCTAssertEqual(osc("7;file://localhost/" + String(repeating: "a", count: 5000)), [])
        XCTAssertEqual(osc("7;FILE://LOCALHOST/tmp"), [.workingDirectory("/tmp")])
        var t = VTTerminal(rows: 2, columns: 10)
        feed(&t, "\u{1B}]7;file:///tmp\u{07}")
        XCTAssertEqual(t.workingDirectory, "/tmp")
        feed(&t, "\u{1B}]7;\u{07}")
        XCTAssertNil(t.workingDirectory)
    }

    func testLongFieldListsAreCheap() {
        let many = String(repeating: ";", count: 1_000_000)
        XCTAssertEqual(osc("133;A" + many), [.promptMark("A", exitCode: nil)])
        XCTAssertEqual(osc("9;4" + many), [])
    }

    func testProgressIsFieldExact() {
        XCTAssertEqual(osc("9;4;+1;-5"), [])
        XCTAssertEqual(osc("9;4;1;abc"), [])
        XCTAssertEqual(osc("9;4;1;50;x"), [])
        XCTAssertEqual(osc("9;4;3;50"), [.progress(state: 3, percent: nil)])
        XCTAssertEqual(osc("9;4;1;99999999999999999999"), [.progress(state: 1, percent: 100)])
        XCTAssertEqual(osc("9;4"), [])
        XCTAssertEqual(osc("9;5"), [])
        XCTAssertEqual(osc("9;100; done"), [.notification(title: "", body: "100; done")])
        XCTAssertEqual(osc("9;4\u{0301};hi"), [.notification(title: "", body: "4\u{0301};hi")])
    }

    func testNotificationsNeedTheirFieldsAndLoseControls() {
        XCTAssertEqual(osc("777;notify;Hi"), [])
        XCTAssertEqual(osc("777;notify;;"), [])
        XCTAssertEqual(osc("2;Hi\u{9C}\u{7F}"), [.title("Hi")])
    }

    func testLinkURIsArePrintableASCII() {
        var t = VTTerminal(rows: 2, columns: 10)
        feed(&t, "\u{1B}]8;;https://example.com/\u{202E}exe\u{07}x")
        XCTAssertEqual(t.screen.grid[0].cells[0].link, 0)
    }

    func testFullTableOfUsedLinksIsNotRescannedEveryTime() {
        var t = VTTerminal(rows: 40, columns: 30, scrollbackLimit: 200)
        for i in 0..<VTTerminal.maxLinks { feed(&t, "\u{1B}]8;;https://a/\(i)\u{07}x\u{1B}]8;;\u{07}") }
        let start = Date()
        for i in 0..<5_000 { feed(&t, "\u{1B}]8;;https://b/\(i)\u{07}") }
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        XCTAssertLessThanOrEqual(t.links.count, VTTerminal.maxLinks)
    }
}
