@testable import CmdsCore
import Foundation
import XCTest

/// The find bar's search (#1047 stage 4 step 7), against libghostty's `terminal/search` tests (`screen.zig`,
/// `sliding_window.zig`, `active.zig`) with the same text and expected cells. libghostty's screen points count rows
/// from the top of the history, as `VTSearch.screenRow` does; its page boundaries have no counterpart here, so the
/// tests that cross one use a soft wrap or a line break at the same place in the text.
final class VTSearchTests: XCTestCase {
    private func terminal(_ text: String, rows: Int, columns: Int, scrollback: Int = 10_000) -> VTTerminal {
        var terminal = VTTerminal(rows: rows, columns: columns, scrollbackLimit: scrollback)
        _ = terminal.feed(Array(text.utf8))
        return terminal
    }

    private func feed(_ terminal: inout VTTerminal, _ text: String) {
        _ = terminal.feed(Array(text.utf8))
    }

    /// A hit as (x, y) of its start and end in screen points.
    private func points(_ match: VTSearchMatch?, _ screen: VTScreen, file: StaticString = #filePath,
                        line: UInt = #line) -> [Int] {
        guard let match else {
            XCTFail("no hit", file: file, line: line)
            return []
        }
        let first = VTSearch.firstRow(of: screen)
        return [match.start.column, match.start.row - first, match.end.column, match.end.row - first]
    }

    private func search(_ needle: String, _ screen: VTScreen) -> VTSearch {
        var search = VTSearch(needle: needle)
        search.update(screen)
        return search
    }

    // MARK: sliding_window.zig

    func testSlidingWindowSingleAppend() {
        let screen = terminal("hello. boo! hello. boo!", rows: 24, columns: 80).screen
        let found = search("boo!", screen)
        // Newest first: libghostty's window returns them oldest first, `ScreenSearch.matches` reverses.
        XCTAssertEqual(found.matches.map { points($0, screen) }, [[19, 0, 22, 0], [7, 0, 10, 0]])
        XCTAssertEqual(search("nope!", screen).total, 0, "no match")
        XCTAssertEqual(search("", screen).total, 0, "an empty needle finds nothing")
    }

    func testSlidingWindowCaseInsensitiveASCII() {
        let screen = terminal("hello. boo! hello. boo!", rows: 24, columns: 80).screen
        XCTAssertEqual(search("Boo!", screen).matches.map { points($0, screen) }, [[19, 0, 22, 0], [7, 0, 10, 0]])
        XCTAssertEqual(search("HELLO", screen).total, 2)
    }

    func testSlidingWindowSingleChar() {
        let screen = terminal("hello. boo! hello. boo!", rows: 24, columns: 80).screen
        XCTAssertEqual(search("b", screen).matches.map { points($0, screen) }, [[19, 0, 19, 0], [7, 0, 7, 0]])
    }

    func testSlidingWindowSoftWrapped() {
        // "SlidingWindow single append soft wrapped": 4 columns, boo! wraps after "bo".
        let screen = terminal("A\r\nxxboo!\r\nC", rows: 5, columns: 4).screen
        let found = search("boo!", screen)
        XCTAssertEqual(found.matches.map { points($0, screen) }, [[2, 1, 1, 2]])
    }

    func testSlidingWindowMatchAcrossBoundary() {
        // "two pages match across boundary": the needle starts 4 cells before the end of a row and goes on in the
        // next one (a soft wrap); with a line break in between there is no hit.
        let wrapped = terminal(String(repeating: "x", count: 76) + "hello, world!", rows: 5, columns: 80).screen
        XCTAssertEqual(search("hello, world", wrapped).matches.map { points($0, wrapped) }, [[76, 0, 7, 1]])
        let broken = terminal(String(repeating: "x", count: 76) + "hell\no, world!", rows: 5, columns: 80).screen
        XCTAssertEqual(search("hello, world", broken).total, 0)
    }

    func testSlidingWindowWhitespaceOnly() {
        let screen = terminal("     \r\n   ", rows: 24, columns: 80).screen
        XCTAssertEqual(search("x", screen).total, 0)
        XCTAssertEqual(search(" ", screen).total, 0, "blanks at the end of a line are not text")
    }

    // MARK: active.zig

    func testActiveSimpleSearchAndClearScreen() {
        var terminal = terminal("Fizz\r\nBuzz\r\nFizz\r\nBang", rows: 10, columns: 10)
        var found = search("Fizz", terminal.screen)
        XCTAssertEqual(found.matches.map { points($0, terminal.screen) }, [[0, 2, 3, 2], [0, 0, 3, 0]])
        feed(&terminal, "\u{1B}[2J\u{1B}[HBuzz\r\nFizz\r\nBuzz")
        found.update(terminal.screen)
        XCTAssertEqual(found.matches.map { points($0, terminal.screen) }, [[0, 1, 3, 1]])
    }

    // MARK: screen.zig

    func testSimpleSearch() {
        let screen = terminal("Fizz\r\nBuzz\r\nFizz\r\nBang", rows: 2, columns: 10).screen
        let found = search("Fizz", screen)
        XCTAssertEqual(found.matches.map { points($0, screen) }, [[0, 2, 3, 2], [0, 0, 3, 0]])
        XCTAssertNil(found.selectedIndex, "nothing is selected at first")
    }

    func testSimpleSearchWithHistory() {
        let screen = terminal("Fizz\r\n" + String(repeating: "\r\n", count: 300) + "hello.", rows: 2, columns: 10)
            .screen
        let found = search("Fizz", screen)
        XCTAssertEqual(found.matches.map { points($0, screen) }, [[0, 0, 3, 0]])
    }

    func testReloadActiveWithHistoryChange() {
        var terminal = terminal("Fizz\r\n", rows: 2, columns: 10)
        var found = search("Fizz", terminal.screen)
        XCTAssertEqual(found.total, 1)
        feed(&terminal, String(repeating: "\r\n", count: 300) + "2Fizz")
        found.update(terminal.screen)
        let screen = terminal.screen
        let history = screen.scrollback.count
        XCTAssertEqual(found.matches.map { points($0, screen) }, [[1, history + 1, 4, history + 1], [0, 0, 3, 0]])
        // A full reset: the old hits are gone.
        feed(&terminal, "\u{1B}cWeFizzing")
        found.update(terminal.screen)
        XCTAssertEqual(found.matches.map { points($0, terminal.screen) }, [[2, 0, 5, 0]])
    }

    func testActiveChangeContents() {
        var terminal = terminal("Fuzz\r\nBuzz\r\nFizz\r\nBang", rows: 5, columns: 10)
        var found = search("Fizz", terminal.screen)
        XCTAssertEqual(found.total, 1)
        feed(&terminal, "\u{1B}[2J\u{1B}[HBang\r\nFizz\r\nHello!")
        found.update(terminal.screen)
        XCTAssertEqual(found.matches.map { points($0, terminal.screen) }, [[0, 1, 3, 1]])
    }

    func testSelectNext() {
        let screen = terminal("Fizz\r\nBuzz\r\nFizz\r\nBang", rows: 2, columns: 10).screen
        var found = search("Fizz", screen)
        XCTAssertNil(found.selectedMatch)
        XCTAssertTrue(found.select(.next, in: screen))
        XCTAssertEqual(points(found.selectedMatch, screen), [0, 2, 3, 2])
        XCTAssertEqual(found.selectedIndex, 0)
        found.select(.next, in: screen)
        XCTAssertEqual(points(found.selectedMatch, screen), [0, 0, 3, 0])
        found.select(.next, in: screen)
        XCTAssertEqual(points(found.selectedMatch, screen), [0, 2, 3, 2], "wraps around")
    }

    func testSelectAfterResizeResets() {
        var terminal = terminal("Fizz\r\nBuzz", rows: 3, columns: 10)
        var found = search("Fizz", terminal.screen)
        XCTAssertTrue(found.select(.next, in: terminal.screen))
        terminal.resize(rows: 3, columns: 5)
        XCTAssertTrue(found.select(.next, in: terminal.screen))
        XCTAssertEqual(found.selectedIndex, 0, "the search started over; the first next selects the newest")
        XCTAssertTrue(found.rowsAreValid(in: terminal.screen))
    }

    func testSelectInActiveChangesContentsCompletely() {
        var terminal = terminal("Fizz\r\nBuzz\r\nFizz\r\nBang", rows: 5, columns: 10)
        var found = search("Fizz", terminal.screen)
        found.select(.next, in: terminal.screen)
        found.select(.next, in: terminal.screen)
        XCTAssertEqual(points(found.selectedMatch, terminal.screen), [0, 0, 3, 0])
        // Its cells no longer hold it: the newest hit is selected.
        feed(&terminal, "\u{1B}[2J\u{1B}[HFuzz\r\nFizz\r\nHello!")
        found.update(terminal.screen)
        XCTAssertEqual(points(found.selectedMatch, terminal.screen), [0, 1, 3, 1])
        // Redrawn with the same hit in place: it stays selected (now the older of two).
        feed(&terminal, "\u{1B}[2J\u{1B}[HFuzz\r\nFizz\r\nFizz")
        found.update(terminal.screen)
        XCTAssertEqual(points(found.selectedMatch, terminal.screen), [0, 1, 3, 1])
        XCTAssertEqual(found.selectedIndex, 1)
    }

    func testSelectIntoHistory() {
        var terminal = terminal("Fizz\r\n" + String(repeating: "\r\n", count: 300) + "hello.", rows: 2, columns: 10)
        var found = search("Fizz", terminal.screen)
        found.select(.next, in: terminal.screen)
        XCTAssertEqual(points(found.selectedMatch, terminal.screen), [0, 0, 3, 0])
        feed(&terminal, "\u{1B}[2J\u{1B}[Hyo yo")
        found.update(terminal.screen)
        XCTAssertEqual(points(found.selectedMatch, terminal.screen), [0, 0, 3, 0], "history does not move")
        feed(&terminal, "\r\nfizz\r\nfizz\r\nfizz")
        found.update(terminal.screen)
        XCTAssertEqual(points(found.selectedMatch, terminal.screen), [0, 0, 3, 0])
        XCTAssertEqual(found.total, 4)
        XCTAssertEqual(found.selectedIndex, 3, "newer hits come before it")
    }

    func testSelectPrevious() {
        let screen = terminal("Fizz\r\nBuzz\r\nFizz\r\nBang", rows: 2, columns: 10).screen
        var found = search("Fizz", screen)
        found.select(.previous, in: screen)
        XCTAssertEqual(points(found.selectedMatch, screen), [0, 0, 3, 0], "the oldest first")
        found.select(.previous, in: screen)
        XCTAssertEqual(points(found.selectedMatch, screen), [0, 2, 3, 2])
        found.select(.previous, in: screen)
        XCTAssertEqual(points(found.selectedMatch, screen), [0, 0, 3, 0], "wraps around")
    }

    func testSelectPreviousThenNext() {
        let screen = terminal("Fizz\r\nBuzz\r\nFizz\r\nBang", rows: 2, columns: 10).screen
        var found = search("Fizz", screen)
        found.select(.next, in: screen)
        XCTAssertEqual(points(found.selectedMatch, screen)[1], 2)
        found.select(.next, in: screen)
        XCTAssertEqual(points(found.selectedMatch, screen)[1], 0)
        found.select(.previous, in: screen)
        XCTAssertEqual(points(found.selectedMatch, screen)[1], 2)
    }

    func testSelectPreviousWithHistory() {
        let screen = terminal("Fizz\r\n" + String(repeating: "\r\n", count: 300) + "Fizz.", rows: 2, columns: 10)
            .screen
        var found = search("Fizz", screen)
        found.select(.previous, in: screen)
        XCTAssertEqual(points(found.selectedMatch, screen), [0, 0, 3, 0])
        found.select(.previous, in: screen)
        let match = found.selectedMatch!
        XCTAssertEqual(match.start.row - VTSearch.firstRow(of: screen), screen.scrollback.count + 1, "the screen")
        XCTAssertEqual([match.start.column, match.end.column], [0, 3])
    }

    func testSelectPreviousWrapsWhenAllMatchesAreInHistory() {
        let screen = terminal("Fizz\r\n" + String(repeating: "\r\n", count: 300), rows: 2, columns: 10).screen
        var found = search("Fizz", screen)
        found.select(.next, in: screen)
        found.select(.previous, in: screen)
        XCTAssertNotNil(found.selectedMatch)
        XCTAssertEqual(found.selectedIndex, 0)
    }

    func testSelectAfterAllMatchesDisappear() {
        var terminal = terminal("Fizz", rows: 2, columns: 10)
        var found = search("Fizz", terminal.screen)
        found.select(.next, in: terminal.screen)
        XCTAssertNotNil(found.selectedMatch)
        feed(&terminal, "\u{1B}[1;1H    ")
        XCTAssertFalse(found.select(.previous, in: terminal.screen))
        XCTAssertNil(found.selectedMatch)
        XCTAssertEqual(found.total, 0)
    }

    func testSelectAfterHistoryEvictionDropsTheSelection() {
        // "select after partial history erase drops a pruned selection", with the scrollback limit doing the erase.
        var terminal = terminal("error\r\n" + String(repeating: "\r\n", count: 5), rows: 2, columns: 10,
                                scrollback: 10)
        var found = search("error", terminal.screen)
        XCTAssertTrue(found.select(.next, in: terminal.screen))
        feed(&terminal, String(repeating: "\r\n", count: 20))
        XCTAssertFalse(found.select(.next, in: terminal.screen))
        XCTAssertNil(found.selectedMatch)
        XCTAssertEqual(found.total, 0)
    }

    func testNoScrollbackHasNoHistory() {
        // The alternate screen has no history: what scrolled off it is gone.
        let screen = terminal("\u{1B}[?1049hFizz\r\n\r\n\r\nhello.", rows: 2, columns: 10).screen
        XCTAssertEqual(search("Fizz", screen).total, 0)
        XCTAssertEqual(search("hello", screen).total, 1)
    }

    func testSelectAfterClearingScrollback() {
        var terminal = terminal(String(repeating: "error\r\n", count: 50) + "\r\n\r\nerror.", rows: 2, columns: 10)
        var found = search("error", terminal.screen)
        XCTAssertEqual(found.total, 51)
        found.select(.next, in: terminal.screen)
        feed(&terminal, "\u{1B}[3J")
        XCTAssertTrue(found.select(.next, in: terminal.screen))
        XCTAssertTrue(found.select(.previous, in: terminal.screen))
        XCTAssertEqual(found.total, 1, "only the screen's hit is left")
        XCTAssertEqual(points(found.selectedMatch, terminal.screen), [0, 1, 4, 1])
    }

    // MARK: Beyond libghostty's tests

    func testWideCharactersAreCoveredWhole() {
        let screen = terminal("ab漢字cd", rows: 2, columns: 20).screen
        XCTAssertEqual(search("漢", screen).matches.map { points($0, screen) }, [[2, 0, 3, 0]])
        XCTAssertEqual(search("b漢字", screen).matches.map { points($0, screen) }, [[1, 0, 5, 0]])
        XCTAssertEqual(search("字c", screen).matches.map { points($0, screen) }, [[4, 0, 6, 0]])
        // A wide character that did not fit wraps; the blank it left at the edge is not part of the line.
        let wrapped = terminal("abc漢", rows: 3, columns: 4).screen
        XCTAssertEqual(search("c漢", wrapped).matches.map { points($0, wrapped) }, [[2, 0, 1, 1]])
        XCTAssertEqual(search("c 漢", wrapped).total, 0)
    }

    func testNonASCIIComparedExactly() {
        let screen = terminal("Émile émile ÉMILE straße", rows: 2, columns: 40).screen
        XCTAssertEqual(search("émile", screen).total, 1, "only ASCII letters ignore case")
        XCTAssertEqual(search("MILE", screen).total, 3)
        XCTAssertEqual(search("STRASSE", screen).total, 0)
    }

    func testOverlappingHitsAndLineBreaks() {
        let screen = terminal("aaaa\r\nab\r\n\r\ncd", rows: 6, columns: 10).screen
        XCTAssertEqual(search("aa", screen).total, 3, "every start position counts")
        XCTAssertEqual(search("a\nab", screen).matches.map { points($0, screen) }, [[3, 0, 1, 1]])
        XCTAssertEqual(search("ab\n\ncd", screen).total, 1, "a blank row is an empty line")
    }

    func testBlankLinesOwnTheirLineBreaks() {
        // formatter.zig's point map: the break after a line with text belongs to its last cell, the break of a
        // blank line to that line's first cell.
        let screen = terminal("foo\r\n\r\nbar", rows: 4, columns: 10).screen
        XCTAssertEqual(search("\nbar", screen).matches.map { points($0, screen) }, [[0, 1, 2, 2]])
        XCTAssertEqual(search("o\n", screen).matches.map { points($0, screen) }, [[2, 0, 2, 0]])
        let blanks = terminal("\r\n\r\n\r\nx", rows: 4, columns: 10).screen
        let breaks = search("\n", blanks).matches
        XCTAssertEqual(breaks.map { points($0, blanks) }, [[0, 3, 0, 3], [0, 2, 0, 2], [0, 1, 0, 1], [0, 0, 0, 0]])
    }

    func testSoftWrappedLastRowHasNoLineBreak() {
        // sliding_window.zig writes no break after a soft-wrapped last row.
        let screen = terminal("abcdefgh", rows: 2, columns: 4).screen
        let first = VTSearch.firstRow(of: screen)
        XCTAssertEqual(VTSearch.find(Array("abcd".utf8), in: screen, rows: first..<first + 1).count, 1)
        XCTAssertEqual(VTSearch.find(Array("abcd\n".utf8), in: screen, rows: first..<first + 1).count, 0)
    }

    func testHitAcrossBlankWrappedRowsIsFoundFromItsLastRow() {
        // "a" and 19 spaces wrap over five rows of 4 columns; the blanks end the line, so "a\nb" spans six rows
        // with a three-byte needle.
        let screen = terminal("a" + String(repeating: " ", count: 19) + "\r\nb", rows: 8, columns: 4).screen
        let found = search("a\nb", screen)
        XCTAssertEqual(found.matches.map { points($0, screen) }, [[0, 0, 0, 5]])
        XCTAssertEqual(found.maxRowSpan, 5)
#if os(macOS)
        let first = VTSearch.firstRow(of: screen)
        XCTAssertEqual(VTSession.highlights(of: found, first: first, screenRows: 4..<6).count, 1,
                       "rows below the hit's first row still see it")
#endif
    }

    func testRevisionChangesOnlyWithTheHits() {
        var terminal = terminal("foo\r\n", rows: 4, columns: 10)
        var found = VTSearch(needle: "foo")
        found.update(terminal.screen)
        let revision = found.revision
        feed(&terminal, "bar")
        found.update(terminal.screen)
        XCTAssertEqual(found.revision, revision, "output without hits keeps the revision")
        feed(&terminal, " foo")
        found.update(terminal.screen)
        XCTAssertNotEqual(found.revision, revision)
    }

    func testNeedleLongerThanARow() {
        let text = "the quick brown fox jumps over the lazy dog"
        let screen = terminal("> " + text + "!", rows: 10, columns: 8).screen
        let found = search(text.uppercased(), screen)
        XCTAssertEqual(found.matches.map { points($0, screen) }, [[2, 0, 4, 5]])
        XCTAssertEqual(search(text + "?", screen).total, 0)
    }

    func testBlanksInsideAndAcrossAWrap() {
        // Blanks between text are spaces; a space at the end of a wrapped row is kept when the line goes on.
        let screen = terminal("ab\u{1B}[3Ccd\r\nabcdefg hij", rows: 4, columns: 8).screen
        XCTAssertEqual(search("ab   cd", screen).matches.map { points($0, screen) }, [[0, 0, 6, 0]])
        XCTAssertEqual(search("g h", screen).matches.map { points($0, screen) }, [[6, 1, 0, 2]])
        XCTAssertEqual(search("cd ", screen).total, 0, "blanks at the end of a line are dropped")
    }

    func testUpdatesAfterNewOutputMatchAFullSearch() {
        // Output in pieces (lines, overwrites, wraps, scrolling into a small scrollback): after each piece the
        // incremental update finds what a new search finds.
        var terminal = VTTerminal(rows: 4, columns: 12, scrollbackLimit: 15)
        var found = VTSearch(needle: "needle")
        var seed: UInt64 = 1047
        let pieces = ["needle\r\n", "nee", "dle ", "\r\n", "xxxxxxxxxxneedle\r\n", "\u{1B}[2A\u{1B}[2Kneedle",
                      "\r\n\r\n", "NEEDLE needle\r\n", "\u{1B}[H\u{1B}[2J", "...needle...\r\n", "\u{1B}[3J",
                      "need\r\nle\r\n"]
        for step in 0..<300 {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            feed(&terminal, pieces[Int(seed >> 33) % pieces.count])
            found.update(terminal.screen)
            let fresh = search("needle", terminal.screen)
            XCTAssertEqual(found.matches, fresh.matches, "step \(step)")
            if step % 7 == 0 { found.select(.next, in: terminal.screen) }
            if let index = found.selectedIndex { XCTAssertEqual(found.selectedMatch, found.matches[index]) }
        }
    }

    func testUpdateFollowsScrollingAndEviction() {
        var terminal = terminal("one hit\r\n", rows: 3, columns: 10, scrollback: 5)
        var found = search("hit", terminal.screen)
        found.select(.next, in: terminal.screen)
        let selected = found.selectedMatch
        feed(&terminal, "two hit\r\nthree hit\r\n")
        found.update(terminal.screen)
        XCTAssertEqual(found.total, 3)
        XCTAssertEqual(found.selectedMatch, selected, "the selection stays on its text as it scrolls")
        XCTAssertEqual(found.selectedIndex, 2)
        // Push "one hit" off the 5-row scrollback.
        feed(&terminal, String(repeating: "x\r\n", count: 5))
        XCTAssertEqual(terminal.screen.scrollback.pruned, 1)
        found.update(terminal.screen)
        XCTAssertEqual(found.total, 2)
        XCTAssertNil(found.selectedIndex, "the selected hit fell off the scrollback")
        XCTAssertEqual(found.matches.map { VTSearch.screenRow($0.start.row, in: terminal.screen) }, [1, 0])
    }

    func testSameNeedleIgnoresASCIICase() {
        XCTAssertTrue(VTSearch(needle: "Fizz").hasSameNeedle(as: "fIZZ"))
        XCTAssertFalse(VTSearch(needle: "Émile").hasSameNeedle(as: "émile"))
    }

    func testTenThousandRowHistoryIsSearchedInBoundedTime() {
        var terminal = VTTerminal(rows: 40, columns: 120, scrollbackLimit: 10_000)
        var text = ""
        for line in 0..<10_040 {
            text += "line \(line): the quick brown fox jumps over the lazy dog \(line % 97 == 0 ? "NEEDLE" : "")\r\n"
        }
        feed(&terminal, text)
        XCTAssertEqual(terminal.screen.scrollback.count, 10_000)
        var found = VTSearch(needle: "needle")
        var start = Date()
        found.update(terminal.screen)
        let full = Date().timeIntervalSince(start)
        // Rows 1..10_040 hold lines 0..10_039; the oldest rows fell off the scrollback.
        XCTAssertEqual(found.total, (0..<10_040).filter { $0 % 97 == 0 && $0 >= 1 }.count)
        XCTAssertLessThan(full, 10, "a full search of 10,000 rows (debug build)")
        // New output only searches the screen again.
        feed(&terminal, "one more NEEDLE\r\n")
        start = Date()
        found.update(terminal.screen)
        let incremental = Date().timeIntervalSince(start)
        XCTAssertEqual(found.selectedIndex, nil)
        XCTAssertLessThan(incremental, max(0.25, full / 4), "an update searches only what changed")
        print("VTSearch 10k rows: full \(full)s, update \(incremental)s")
    }
}

#if os(macOS)
/// The session's search API: run off the caller's thread, reported through `onSearchUpdate`.
final class VTSessionSearchTests: XCTestCase {
    func testSearchNavigateAndEnd() throws {
        let output = "Fizz\r\nBuzz\r\nFizz\r\nBang"
        let script = "printf '%s' \"$1\"; sleep 3"
        let pty = try VTPTY(executable: "/bin/sh", arguments: ["sh", "-c", script, "sh", output],
                            environment: ["PATH=/usr/bin:/bin"], workingDirectory: nil,
                            size: VTPTYSize(rows: 2, columns: 10))
        let session = VTSession(pty: pty, rows: 2, columns: 10, delegateQueue: DispatchQueue(label: "test.search"))
        let lock = NSLock()
        var updates: [[Int?]] = []
        session.onSearchUpdate = { total, selected in lock.withLock { updates.append([total, selected]) } }
        session.start()
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline, !session.scrollbackText(maxLines: 10).contains("Bang") { usleep(20_000) }

        func waitFor(_ expected: [Int?]) {
            let deadline = Date().addingTimeInterval(10)
            while Date() < deadline, lock.withLock({ updates.last }) != expected { usleep(10_000) }
            XCTAssertEqual(lock.withLock { updates.last }, expected)
        }
        session.search("fizz")
        waitFor([2, nil])
        session.navigateSearch(next: true)
        waitFor([2, 0])
        XCTAssertEqual(session.searchHighlights(screenRows: 0..<4).map(\.selected), [true, false])
        XCTAssertEqual(session.searchHighlights(screenRows: 2..<3).map(\.match.start),
                       [VTSearchPoint(row: 2, column: 0)])
        // The grid shows "Fizz" and "Bang": the newest hit, selected, on its top row.
        XCTAssertEqual(session.visibleSearchHighlights(),
                       [VTSearchRowHighlight(row: 0, columns: 0..<4, selected: true)])
        var redraws = 0
        session.onSearchHighlightsChange = { lock.withLock { redraws += 1 } }
        session.navigateSearch(next: true)
        waitFor([2, 1])
        // The older hit is in the history: the viewport scrolls so it is the top row (TerminalSearch.select).
        XCTAssertEqual(session.scrollbar().offset, 0)
        XCTAssertFalse(session.viewportIsActive)
        XCTAssertEqual(session.visibleText(), "Fizz\nBuzz")
        XCTAssertEqual(session.visibleSearchHighlights(),
                       [VTSearchRowHighlight(row: 0, columns: 0..<4, selected: true)])
        let deadline2 = Date().addingTimeInterval(5)
        while Date() < deadline2, lock.withLock({ redraws }) == 0 { usleep(10_000) }
        XCTAssertGreaterThan(lock.withLock { redraws }, 0, "a new selected hit asks for a redraw")
        lock.withLock { updates.removeAll() }
        session.search("FIZZ")
        waitFor([2, 1])
        session.navigateSearch(next: false)
        waitFor([2, 0])
        XCTAssertEqual(session.searchState?.needle, "fizz", "a needle differing in case keeps the search")
        XCTAssertTrue(session.viewportIsActive, "a hit on the grid's top row scrolls back to the output")
        // One hit: selecting it again reports the same figures again (libghostty's search thread does).
        session.search("bang")
        waitFor([1, nil])
        session.navigateSearch(next: true)
        waitFor([1, 0])
        let before = lock.withLock { updates.count }
        session.navigateSearch(next: true)
        let deadline3 = Date().addingTimeInterval(5)
        while Date() < deadline3, lock.withLock({ updates.count }) == before { usleep(10_000) }
        XCTAssertEqual(lock.withLock { Array(updates.dropFirst(before)) }, [[1, 0]], "every select is reported")
        session.search("fizz")
        waitFor([2, nil])
        session.endSearch()
        waitFor([nil, nil])
        XCTAssertNil(session.searchState)
        XCTAssertEqual(session.searchHighlights(screenRows: 0..<4), [])
        session.close()
    }
}
#endif
