import XCTest
@testable import CmdsCore

final class VTTerminalTests: XCTestCase {
    private func terminal(_ rows: Int = 4, _ columns: Int = 10) -> VTTerminal { VTTerminal(rows: rows, columns: columns) }

    @discardableResult
    private func feed(_ t: inout VTTerminal, _ text: String) -> [VTEvent] { t.feed(Array(text.utf8)) }

    private func reply(_ text: String) -> VTEvent { .reply(Array(text.utf8)) }

    func testTextControlsAndCursor() {
        var t = terminal()
        feed(&t, "ab\r\ncd\u{1B}[1;5Hx\u{1B}[0;0Hy")
        XCTAssertEqual(t.screen.text, "yb  x\ncd\n\n")
        // Explicit 0 counts move one.
        feed(&t, "\u{1B}[3;3H\u{1B}[0A\u{1B}[0D")
        XCTAssertEqual(t.screen.cursorRow, 1)
        XCTAssertEqual(t.screen.cursorColumn, 1)
    }

    func testGraphemeAcrossFeeds() {
        var t = terminal()
        let bytes = Array("e\u{0301}".utf8)
        t.feed(bytes.prefix(1))
        t.feed(bytes.dropFirst())
        XCTAssertEqual(t.screen.grid[0].cells[0].text, "e\u{0301}")
        XCTAssertEqual(t.screen.cursorColumn, 1)
    }

    func testControlEndsGrapheme() {
        var t = terminal()
        feed(&t, "\u{1F1EF}\u{1B}[C\u{1F1F5}")
        XCTAssertEqual(t.screen.grid[0].cells[0].text, "\u{1F1EF}")
        XCTAssertEqual(t.screen.grid[0].cells[3].text, "\u{1F1F5}")
    }

    func testScreens47And1047And1049AreDistinct() {
        // 47: no clear, no cursor save; the alternate screen keeps its text between switches.
        var t = terminal()
        feed(&t, "main\u{1B}[?47halt\u{1B}[?47l")
        XCTAssertEqual(t.screen.grid[0].text, "main")
        feed(&t, "\u{1B}[?47h")
        XCTAssertEqual(t.screen.grid[0].text, "    alt")
        feed(&t, "\u{1B}[?47l")

        // 1047: leaving clears the alternate screen.
        feed(&t, "\u{1B}[?1047hX\u{1B}[?1047l\u{1B}[?47h")
        XCTAssertEqual(t.screen.text, "\n\n\n")
        feed(&t, "\u{1B}[?47l")

        // 1049: cursor saved, alternate cleared, cursor restored on leaving.
        var u = terminal()
        feed(&u, "one\r\ntwo\u{1B}[?1049h")
        XCTAssertTrue(u.screen.onAlternateScreen)
        XCTAssertEqual(u.screen.text, "\n\n\n")
        feed(&u, "\u{1B}[3;3Hfull screen app\u{1B}[?1049l")
        XCTAssertFalse(u.screen.onAlternateScreen)
        XCTAssertEqual(u.screen.text, "one\ntwo\n\n")
        XCTAssertEqual(u.screen.cursorRow, 1)
        XCTAssertEqual(u.screen.cursorColumn, 3)
    }

    func testTheScreensShareTheMarginsAndEachSavesACursor() {
        var t = terminal(10, 10)
        feed(&t, "\u{1B}[2;5r\u{1B}[4;4H\u{1B}7")
        feed(&t, "\u{1B}[?47h")
        XCTAssertEqual(t.screen.scrollTop, 1)
        XCTAssertEqual(t.screen.scrollBottom, 4)
        feed(&t, "\u{1B}[1;1H\u{1B}7\u{1B}[?47l")
        XCTAssertEqual(t.screen.scrollTop, 1)
        XCTAssertEqual(t.screen.scrollBottom, 4)
        feed(&t, "\u{1B}8")
        XCTAssertEqual(t.screen.cursorRow, 3)
        XCTAssertEqual(t.screen.cursorColumn, 3)
    }

    func testAlternateScreenFeedsNoScrollback() {
        var t = terminal(2, 4)
        feed(&t, "\u{1B}[?1049h1\r\n2\r\n3\r\n4")
        XCTAssertTrue(t.screen.scrollback.isEmpty)
        feed(&t, "\u{1B}[?1049l")
        feed(&t, "a\r\nb\r\nc")
        XCTAssertEqual(t.screen.scrollback.map(\.text), ["a"])
    }

    func testMultiParameterModesAndMouseOffOnlyByItsOwnNumber() {
        var t = terminal()
        feed(&t, "\u{1B}[?1;2004;1002;1006h")
        XCTAssertTrue(t.applicationCursorKeys)
        XCTAssertTrue(t.bracketedPaste)
        XCTAssertEqual(t.mouseTracking, 1002)
        XCTAssertEqual(t.mouseEncoding, 1006)
        // Switching off another mouse mode leaves 1002 on.
        feed(&t, "\u{1B}[?1000l\u{1B}[?1015l")
        XCTAssertEqual(t.mouseTracking, 1002)
        XCTAssertEqual(t.mouseEncoding, 1006)
        feed(&t, "\u{1B}[?1002;1006l")
        XCTAssertNil(t.mouseTracking)
        XCTAssertNil(t.mouseEncoding)
        // ANSI modes take several parameters too.
        feed(&t, "\u{1B}[4;20h")
        XCTAssertTrue(t.screen.insertMode)
        XCTAssertTrue(t.newLineMode)
    }

    /// ⌃L: a shell at its prompt clears the screen, and what was on it stays in the history; output alone does not.
    func testClearingAtAPromptKeepsTheScreen() {
        for (prompt, history) in [("\u{1B}]133;A\u{7}$ ", ["one", "two", "$"]), ("$ ", [])] {
            var t = terminal(5, 10)
            feed(&t, "one\r\ntwo\r\n" + prompt + "\u{1B}[H\u{1B}[2J$ ")
            XCTAssertEqual(t.screen.scrollback.map(\.text), history)
            XCTAssertEqual(t.screen.text, "$\n\n\n\n")
            XCTAssertEqual([t.screen.cursorRow, t.screen.cursorColumn], [0, 2])
        }
        // ED 22 always does, and the alternate screen has no history.
        var t = terminal(5, 10)
        feed(&t, "one\r\ntwo\u{1B}[22J")
        XCTAssertEqual(t.screen.scrollback.map(\.text), ["one", "two"])
        feed(&t, "\u{1B}[?1049hfull\u{1B}[22J")
        XCTAssertEqual(t.screen.scrollback.count, 2)
        XCTAssertEqual(t.screen.text, "\n\n\n\n")
    }

    func testRepliesAndOriginRelativeReports() {
        var t = terminal(10, 10)
        XCTAssertEqual(feed(&t, "\u{1B}[c"), [reply("\u{1B}[?62;22c")])
        XCTAssertEqual(feed(&t, "\u{1B}[0c"), [reply("\u{1B}[?62;22c")])
        XCTAssertEqual(feed(&t, "\u{1B}[1c"), [reply("\u{1B}[?62;22c")])
        XCTAssertEqual(feed(&t, "\u{1B}[>c"), [reply("\u{1B}[>1;10;0c")])
        XCTAssertEqual(feed(&t, "\u{1B}[5n"), [reply("\u{1B}[0n")])
        XCTAssertEqual(feed(&t, "\u{1B}[3;4r\u{1B}[?6h\u{1B}[2;5H\u{1B}[6n"), [reply("\u{1B}[2;5R")])
        XCTAssertEqual(feed(&t, "\u{1B}[?6n"), [reply("\u{1B}[?2;5;1R")])
        XCTAssertEqual(feed(&t, "\u{1B}[?6l\u{1B}[6n"), [reply("\u{1B}[1;1R")])
        XCTAssertEqual(feed(&t, "\u{1B}[?2004$p\u{1B}[?9999$p"), [reply("\u{1B}[?2004;2$y"), reply("\u{1B}[?9999;0$y")])
        XCTAssertEqual(feed(&t, "\u{07}"), [.bell])
    }

    func testKeyboardFlagsPerScreenAndBounded() {
        var t = terminal()
        feed(&t, "\u{1B}[>1u")
        XCTAssertEqual(t.keyboardFlags, 1)
        feed(&t, "\u{1B}[?1049h")
        XCTAssertEqual(t.keyboardFlags, 0)
        feed(&t, "\u{1B}[>5u\u{1B}[=2;2u")
        XCTAssertEqual(t.keyboardFlags, 7)
        XCTAssertEqual(feed(&t, "\u{1B}[?u"), [reply("\u{1B}[?7u")])
        feed(&t, "\u{1B}[?1049l")
        XCTAssertEqual(t.keyboardFlags, 1)
        feed(&t, "\u{1B}[<u")
        XCTAssertEqual(t.keyboardFlags, 0)
        feed(&t, "\u{1B}[<99u") // popping an empty stack is harmless
        for i in 0..<100 { feed(&t, "\u{1B}[>\(i % 30)u") }
        feed(&t, "\u{1B}[<\(VTTerminal.maxKeyboardStack - 1)u")
        XCTAssertEqual(t.keyboardFlags, (100 - VTTerminal.maxKeyboardStack) % 30)
    }

    func testResets() {
        var t = terminal()
        feed(&t, "abc\u{1B}[?1;2004h\u{1B}[>3u\u{1B}[?1049h\u{1B}c")
        XCTAssertFalse(t.screen.onAlternateScreen)
        XCTAssertFalse(t.applicationCursorKeys)
        XCTAssertFalse(t.bracketedPaste)
        XCTAssertEqual(t.keyboardFlags, 0)
        XCTAssertEqual(t.screen.text, "\n\n\n")
        // DECSTR keeps the text and the cursor.
        feed(&t, "xy\u{1B}[?7l\u{1B}[4h\u{1B}[!p")
        XCTAssertTrue(t.screen.autowrap)
        XCTAssertFalse(t.screen.insertMode)
        XCTAssertEqual(t.screen.grid[0].text, "xy")
        XCTAssertEqual(t.screen.cursorColumn, 2)
    }

    func testRandomBytesKeepTheTerminalWhole() {
        var rng = SeededGenerator(seed: 1047)
        var t = VTTerminal(rows: 6, columns: 8, scrollbackLimit: 30)
        let pieces = ["\u{1B}[", "\u{1B}[?", "\u{1B}", ";", "1049", "47", "1047", "h", "l", "r", "H", "J", "K", "@", "P",
                      "L", "M", "S", "T", "b", "u", ">", "<", "=", "7", "8", "c", "n", "\r\n", "\t", "\u{08}", "日",
                      "\u{0301}", "\u{FE0F}", "\u{2764}", "a", "0", "9", "65535", "$p", " q", "!p"]
        for _ in 0..<3_000 {
            var chunk = ""
            for _ in 0..<Int(rng.next() % 24) { chunk += pieces[Int(rng.next() % UInt64(pieces.count))] }
            t.feed(Array(chunk.utf8))
            let s = t.screen
            XCTAssertEqual(s.grid.count, 6)
            XCTAssertTrue(s.grid.allSatisfy { $0.cells.count == 8 })
            XCTAssertTrue((0..<6).contains(s.cursorRow) && (0..<8).contains(s.cursorColumn))
            XCTAssertLessThanOrEqual(s.scrollback.count, 30)
            XCTAssertTrue(s.scrollTop < s.scrollBottom && s.scrollBottom < 6)
        }
    }

    // MARK: Review cases

    func testSwitchingBackKeepsTheCursorInTheRegion() {
        var t = terminal(24, 80)
        XCTAssertEqual(feed(&t, "\u{1B}[5;15r\u{1B}[?6h\u{1B}[?47h\u{1B}[1;1H\u{1B}[?47l\u{1B}[6n"), [reply("\u{1B}[1;1R")])
        feed(&t, "\u{1B}[10G")
        XCTAssertEqual(t.screen.cursorRow, 4)
    }

    func testZeroTopMarginIsTheFirstRow() {
        var t = terminal(24, 80)
        feed(&t, "\u{1B}[0;10r")
        XCTAssertEqual(t.screen.scrollTop, 0)
        XCTAssertEqual(t.screen.scrollBottom, 9)
    }

    func test1049SavesAndRestoresEvenOnTheSameScreen() {
        var t = terminal(24, 80)
        XCTAssertEqual(feed(&t, "\u{1B}[5;5H\u{1B}7\u{1B}[10;10H\u{1B}[?1049l\u{1B}[6n"), [reply("\u{1B}[5;5R")])
    }

    func testANSIModeReports() {
        var t = terminal()
        XCTAssertEqual(feed(&t, "\u{1B}[4h\u{1B}[4$p\u{1B}[20$p\u{1B}[99$p"),
                       [reply("\u{1B}[4;1$y"), reply("\u{1B}[20;2$y"), reply("\u{1B}[99;0$y")])
    }

    func testKeyboardFlagsMaskedAndBadModesIgnored() {
        var t = terminal()
        XCTAssertEqual(feed(&t, "\u{1B}[=1u\u{1B}[=0;4u\u{1B}[?u"), [reply("\u{1B}[?1u")])
        XCTAssertEqual(feed(&t, "\u{1B}[>65535u\u{1B}[?u"), [reply("\u{1B}[?31u")])
    }

    func testParameterisedSaveRestoreShapeAndScrollDownIgnored() {
        var t = terminal(24, 80)
        XCTAssertEqual(feed(&t, "\u{1B}[5;5H\u{1B}7\u{1B}[10;10H\u{1B}[1;40s\u{1B}8\u{1B}[6n"), [reply("\u{1B}[5;5R")])
        XCTAssertEqual(feed(&t, "\u{1B}[10;10H\u{1B}[1u\u{1B}[6n"), [reply("\u{1B}[5;5R")])
        feed(&t, "\u{1B}[2 q\u{1B}[99 q")
        XCTAssertEqual(t.cursorShape, 2)
        feed(&t, "\u{1B}[1;1Hx\u{1B}[1;1;1;1;1T")
        XCTAssertEqual(t.screen.grid[0].text, "x")
    }

    func testCursorBlinking() {
        var terminal = VTTerminal(rows: 2, columns: 10)
        func feed(_ text: String) -> Bool {
            terminal.feed(Data(text.utf8))
            return terminal.cursorBlinking
        }
        XCTAssertTrue(terminal.cursorBlinking)
        XCTAssertEqual((0...6).map { feed("\u{1B}[\($0) q") }, [true, true, false, true, false, true, false])
        XCTAssertTrue(feed("\u{1B}[?12h"))
        XCTAssertFalse(feed("\u{1B}[?12l"))
        XCTAssertEqual(terminal.feed(Data("\u{1B}[?12$p".utf8)), [.reply(Array("\u{1B}[?12;2$y".utf8))])
        XCTAssertTrue(feed("\u{1B}[0 q"))
        // A default of the host's: mode 12 does not change it, DECSCUSR does, a reset returns to it.
        terminal.cursorBlinkDefault = false
        XCTAssertFalse(terminal.cursorBlinking)
        XCTAssertFalse(feed("\u{1B}[?12h"))
        XCTAssertTrue(feed("\u{1B}[5 q"))
        XCTAssertFalse(feed("\u{1B}c"))
        terminal.cursorBlinkDefault = nil
        XCTAssertTrue(terminal.cursorBlinking)
    }

    /// libghostty: the shape is each screen's, blinking is not; a soft reset clears both, not reverse video.
    func testCursorShapeAcrossScreensAndResets() {
        var terminal = VTTerminal(rows: 2, columns: 10)
        func shape(_ text: String) -> Int {
            terminal.feed(Data(text.utf8))
            return terminal.cursorShape
        }
        XCTAssertEqual(shape("\u{1B}[5 q\u{1B}[?1049h"), 5, "taken along")
        XCTAssertEqual(shape("\u{1B}[2 q\u{1B}[?1049h"), 2)
        XCTAssertEqual(shape("\u{1B}[?1049l"), 5)
        XCTAssertFalse(terminal.cursorBlinking)
        XCTAssertEqual(shape("\u{1B}[?1049l"), 5)
        XCTAssertEqual(shape("\u{1B}[?47h\u{1B}[3 q\u{1B}[?47l"), 3)
        XCTAssertEqual(shape("\u{1B}[?1047h\u{1B}[4 q\u{1B}[?1047l"), 4)
        XCTAssertEqual(shape("\u{1B}[?5h\u{1B}[!p"), 0)
        XCTAssertTrue(terminal.cursorBlinking)
        XCTAssertEqual(terminal.feed(Data("\u{1B}[?5$p".utf8)), [.reply(Array("\u{1B}[?5;1$y".utf8))])
        XCTAssertEqual(shape("\u{1B}[3 q\u{1B}c"), 0)
        XCTAssertFalse(terminal.reverseColors)
    }

    func testResizingEndsSynchronizedOutput() {
        var terminal = VTTerminal(rows: 2, columns: 10)
        terminal.feed(Data("\u{1B}[?2026h".utf8))
        terminal.resize(rows: 2, columns: 10)
        XCTAssertFalse(terminal.synchronizedOutput)
    }
}
