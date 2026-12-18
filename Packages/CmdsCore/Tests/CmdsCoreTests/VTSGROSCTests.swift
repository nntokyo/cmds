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
        XCTAssertEqual(style("1;31;"), VTStyle()) // a trailing empty parameter is 0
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
        // Out of range drops the rest too (it cannot be told apart from arguments).
        let s = style("38;5;300;1")
        XCTAssertEqual(s.foreground, .default)
        XCTAssertFalse(s.bold)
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
        // The same URI reuses its id.
        feed(&t, "\u{1B}]8;id=x;https://example.com\u{1B}\\d\u{1B}]8;;\u{1B}\\")
        XCTAssertEqual(t.screen.grid[0].cells[3].link, id)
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
}
