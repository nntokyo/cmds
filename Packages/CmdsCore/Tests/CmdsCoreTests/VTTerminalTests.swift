import XCTest
@testable import CmdsCore

final class VTTerminalTests: XCTestCase {
    private func term(_ rows: Int = 4, _ cols: Int = 10, _ input: String) -> VTTerminal {
        var t = VTTerminal(rows: rows, columns: cols, scrollbackLimit: 100)
        t.feed(Array(input.utf8))
        return t
    }

    func testPrintWrapAndScroll() {
        let t = term(3, 5, "abcdefgh\r\nij\r\nkl\r\nmn")
        XCTAssertEqual(t.screen.text, "ij\nkl\nmn")
        XCTAssertEqual(t.screen.scrollback.map(\.text), ["abcde", "fgh"])
        XCTAssertTrue(t.screen.scrollback.first?.wrapped == true)
    }

    func testPendingWrapAtLastColumn() {
        // Writing the last column does not move to the next row until another character comes.
        let t = term(2, 3, "abc")
        XCTAssertEqual(t.screen.cursorRow, 0)
        XCTAssertEqual(t.screen.cursorColumn, 2)
        let u = term(2, 3, "abc\rX")
        XCTAssertEqual(u.screen.text, "Xbc\n")
    }

    func testCursorMovementAndErase() {
        let t = term(3, 6, "123456\r\nabcdef\u{1B}[1;3H\u{1B}[K\u{1B}[2;2H\u{1B}[1P")
        XCTAssertEqual(t.screen.text, "12\nacdef\n")
    }

    func testEraseDisplayBelow() {
        let t = term(3, 4, "aaaa\r\nbbbb\r\ncccc\u{1B}[2;3H\u{1B}[J")
        XCTAssertEqual(t.screen.text, "aaaa\nbb\n")
    }

    func testScrollRegion() {
        // Region rows 2–3: a new line at row 3 scrolls only those, nothing to the scrollback.
        let t = term(4, 4, "top\r\nr2\r\nr3\r\nbot\u{1B}[2;3r\u{1B}[3;1H\nnew")
        XCTAssertEqual(t.screen.text, "top\nr3\nnew\nbot")
        XCTAssertTrue(t.screen.scrollback.isEmpty)
    }

    func testInsertDeleteLines() {
        let t = term(3, 3, "a\r\nb\r\nc\u{1B}[2;1H\u{1B}[L")
        XCTAssertEqual(t.screen.text, "a\n\nb")
        let u = term(3, 3, "a\r\nb\r\nc\u{1B}[1;1H\u{1B}[M")
        XCTAssertEqual(u.screen.text, "b\nc\n")
    }

    func testAlternateScreenKeepsPrimary() {
        var t = term(2, 5, "shell")
        t.feed(Array("\u{1B}[?1049h\u{1B}[Hvim".utf8))
        XCTAssertEqual(t.screen.text, "vim\n")
        XCTAssertTrue(t.screen.onAlternateScreen)
        t.feed(Array("\u{1B}[?1049l".utf8))
        XCTAssertEqual(t.screen.text, "shell\n")
        XCTAssertEqual(t.screen.cursorColumn, 4)
    }

    func testSGRColoursAndAttributes() {
        let t = term(1, 10, "\u{1B}[1;31;4:3mA\u{1B}[38;2;1;2;3;48;5;200mB\u{1B}[0mC")
        let cells = t.screen.grid[0].cells
        XCTAssertTrue(cells[0].style.bold)
        XCTAssertEqual(cells[0].style.foreground, .indexed(1))
        XCTAssertEqual(cells[0].style.underline, .curly)
        XCTAssertEqual(cells[1].style.foreground, .rgb(1, 2, 3))
        XCTAssertEqual(cells[1].style.background, .indexed(200))
        XCTAssertEqual(cells[2].style, VTStyle())
    }

    func testWideAndCombiningCharacters() {
        let t = term(1, 6, "日本e\u{301}")
        let cells = t.screen.grid[0].cells
        XCTAssertEqual(cells[0].text, "日")
        XCTAssertTrue(cells[1].isWideTail)
        XCTAssertEqual(cells[2].text, "本")
        XCTAssertEqual(cells[4].text, "e\u{301}")
        XCTAssertEqual(t.screen.cursorColumn, 5)
        XCTAssertEqual(t.screen.grid[0].text, "日本e\u{301}")
    }

    func testWideCharacterWrapsInsteadOfSplitting() {
        let t = term(2, 3, "ab日")
        XCTAssertEqual(t.screen.text, "ab\n日")
    }

    func testEmojiSequences() {
        let t = term(1, 10, "👍🏽🇯🇵👨‍👩‍👧")
        let texts = t.screen.grid[0].cells.filter { !$0.isWideTail && !$0.text.isEmpty }.map(\.text)
        XCTAssertEqual(texts, ["👍🏽", "🇯🇵", "👨‍👩‍👧"])
    }

    func testEvents() {
        var t = VTTerminal(rows: 2, columns: 10)
        let events = t.feed(Array("\u{1B}]0;hello\u{07}\u{07}\u{1B}]7;file://host/tmp/a%20b\u{1B}\\\u{1B}]133;D;2\u{07}\u{1B}]9;4;1;40\u{07}\u{1B}]777;notify;T;B\u{07}\u{1B}[6n".utf8))
        XCTAssertEqual(events, [.title("hello"), .bell, .workingDirectory("/tmp/a b"), .promptMark("D", exitCode: 2),
                                .progress(state: 1, percent: 40), .notification(title: "T", body: "B"),
                                .reply(Array("\u{1B}[1;1R".utf8))])
    }

    func testModes() {
        var t = VTTerminal(rows: 2, columns: 10)
        t.feed(Array("\u{1B}[?1h\u{1B}[?2004h\u{1B}[?1002h\u{1B}[?1006h\u{1B}[>1u".utf8))
        XCTAssertTrue(t.applicationCursorKeys)
        XCTAssertTrue(t.bracketedPaste)
        XCTAssertEqual(t.mouseTracking, 1002)
        XCTAssertTrue(t.sgrMouse)
        XCTAssertEqual(t.kittyKeyboard, [1])
        t.feed(Array("\u{1B}c".utf8))
        XCTAssertFalse(t.bracketedPaste)
        XCTAssertEqual(t.kittyKeyboard, [])
    }

    func testHyperlink() {
        let t = term(1, 10, "\u{1B}]8;;https://example.com\u{1B}\\ab\u{1B}]8;;\u{1B}\\c")
        let cells = t.screen.grid[0].cells
        XCTAssertEqual(cells[0].link, 1)
        XCTAssertEqual(cells[1].link, 1)
        XCTAssertEqual(cells[2].link, 0)
        XCTAssertEqual(t.screen.links, ["https://example.com"])
    }

    func testResizeReflowsWrappedLines() {
        var t = VTTerminal(rows: 3, columns: 4, scrollbackLimit: 100)
        t.feed(Array("abcdefgh\r\nxy".utf8))
        XCTAssertEqual(t.screen.text, "abcd\nefgh\nxy")
        t.resize(rows: 3, columns: 8)
        XCTAssertEqual(t.screen.text, "abcdefgh\nxy\n")
        XCTAssertEqual(t.screen.cursorRow, 1)
        XCTAssertEqual(t.screen.cursorColumn, 2)
        t.resize(rows: 3, columns: 3)
        XCTAssertEqual((t.screen.scrollback.map(\.text) + t.screen.grid.map(\.text)).filter { !$0.isEmpty },
                       ["abc", "def", "gh", "xy"])
        XCTAssertEqual(t.screen.grid[t.screen.cursorRow].text, "xy")
    }

    func testShrinkRowsPushesTopIntoScrollback() {
        var t = VTTerminal(rows: 4, columns: 5, scrollbackLimit: 100)
        t.feed(Array("1\r\n2\r\n3\r\n4".utf8))
        t.resize(rows: 2, columns: 5)
        XCTAssertEqual(t.screen.text, "3\n4")
        XCTAssertEqual(t.screen.scrollback.map(\.text), ["1", "2"])
        t.resize(rows: 4, columns: 5)
        XCTAssertEqual(t.screen.text, "1\n2\n3\n4")
    }

    func testScrollbackLimit() {
        var t = VTTerminal(rows: 2, columns: 5, scrollbackLimit: 3)
        for i in 0..<10 { t.feed(Array("\(i)\r\n".utf8)) }
        XCTAssertEqual(t.screen.scrollback.count, 3)
        XCTAssertEqual(t.screen.scrollback.map(\.text), ["6", "7", "8"])
    }

    func testRandomInputNeverCrashes() {
        var t = VTTerminal(rows: 5, columns: 7, scrollbackLimit: 20)
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            let bytes = (0..<200).map { _ in UInt8.random(in: 0...255, using: &rng) }
            t.feed(bytes)
            if Bool.random() { t.resize(rows: Int.random(in: 1...8), columns: Int.random(in: 1...12)) }
        }
        XCTAssertEqual(t.screen.grid.count, t.screen.rows)
        XCTAssertTrue(t.screen.grid.allSatisfy { $0.cells.count == t.screen.columns })
    }
}
