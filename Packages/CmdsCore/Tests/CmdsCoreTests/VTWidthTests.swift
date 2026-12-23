import XCTest
@testable import CmdsCore

final class VTWidthTests: XCTestCase {
    private func scalars(_ s: String) -> [Unicode.Scalar] { Array(s.unicodeScalars) }

    /// Prints `text` scalar by scalar, as the terminal does.
    private func printAll(_ screen: inout VTScreen, _ text: String) {
        for scalar in text.unicodeScalars { screen.printScalar(scalar) }
    }

    func testTheTable() {
        let starts = VTWidthTables.runs.map { $0 >> 10 }
        XCTAssertEqual(starts.first, 0)
        XCTAssertEqual(starts, Array(Set(starts)).sorted())
        // Looked up in the first two planes, searched for in the others.
        for value in [0x41, 0x1160, 0x1F468, 0x1FFFF, 0x20000, 0x3FFFD, 0xE0100, 0x10FFFD] as [UInt32] {
            let run = VTWidthTables.runs.last { $0 >> 10 <= value }.map { $0 & 3 }
            XCTAssertEqual(VTWidth.properties(Unicode.Scalar(value)!).width, run.map(Int.init), "\(value)")
        }
    }

    func testScalarWidths() {
        XCTAssertEqual(VTWidth.width(of: "a" as Unicode.Scalar), 1)
        XCTAssertEqual(VTWidth.width(of: "日" as Unicode.Scalar), 2)
        XCTAssertEqual(VTWidth.width(of: "ｱ" as Unicode.Scalar), 1) // halfwidth katakana
        XCTAssertEqual(VTWidth.width(of: "Ａ" as Unicode.Scalar), 2) // fullwidth A
        XCTAssertEqual(VTWidth.width(of: "한" as Unicode.Scalar), 2)
        XCTAssertEqual(VTWidth.width(of: "🙂" as Unicode.Scalar), 2)
        XCTAssertEqual(VTWidth.width(of: "\u{0301}" as Unicode.Scalar), 0)
        XCTAssertEqual(VTWidth.width(of: "\u{200D}" as Unicode.Scalar), 0)
        XCTAssertEqual(VTWidth.width(of: "\u{00AD}" as Unicode.Scalar), 1) // soft hyphen is shown
        XCTAssertEqual(VTWidth.width(of: "\u{2764}" as Unicode.Scalar), 1) // ❤ is text by default
        XCTAssertEqual(VTWidth.width(of: "\u{1160}" as Unicode.Scalar), 0) // Hangul medial vowel
    }

    func testVariationSelectorsOnlyAfterTheirBases() {
        // As libghostty: a selector counts only after a base of an emoji variation sequence.
        XCTAssertEqual(VTWidth.width(of: scalars("\u{2764}\u{FE0F}")), 2)  // ❤️
        XCTAssertEqual(VTWidth.width(of: scalars("\u{231A}\u{FE0E}")), 1)  // ⌚︎ (a base, wide by default)
        XCTAssertEqual(VTWidth.width(of: scalars("\u{1F642}\u{FE0E}")), 2) // 🙂 is no base: VS15 changes nothing
        XCTAssertEqual(VTWidth.width(of: scalars("a\u{FE0F}")), 1)         // not an emoji: no change
        XCTAssertEqual(VTWidth.width(of: scalars("日\u{FE0E}")), 2)
    }

    func testClusterRules() {
        // Marks and selectors extend.
        XCTAssertTrue(VTWidth.extends("\u{0301}", cluster: scalars("e")))
        XCTAssertTrue(VTWidth.extends("\u{FE0F}", cluster: scalars("\u{2764}")))
        // Flags pair up; a third indicator starts a new flag.
        XCTAssertTrue(VTWidth.extends("\u{1F1F5}", cluster: scalars("\u{1F1EF}")))
        XCTAssertFalse(VTWidth.extends("\u{1F1EF}", cluster: scalars("\u{1F1EF}\u{1F1F5}")))
        // Skin tones only on modifier bases.
        XCTAssertTrue(VTWidth.extends("\u{1F3FD}", cluster: scalars("\u{1F44B}")))  // 👋🏽
        XCTAssertFalse(VTWidth.extends("\u{1F3FD}", cluster: scalars("a")))
        XCTAssertFalse(VTWidth.extends("\u{1F3FD}", cluster: scalars("\u{1F600}"))) // 😀 is not a base
        // ZWJ joins pictographs only.
        XCTAssertTrue(VTWidth.extends("\u{1F467}", cluster: scalars("\u{1F468}\u{200D}")))
        XCTAssertFalse(VTWidth.extends("b", cluster: scalars("a\u{200D}")))
        XCTAssertFalse(VTWidth.extends("\u{1F467}", cluster: scalars("1\u{200D}"))) // digits are not pictographs
        // Plain text does not extend.
        XCTAssertFalse(VTWidth.extends("b", cluster: scalars("a")))
    }

    func testClustersOnTheScreen() {
        var screen = VTScreen(rows: 2, columns: 10)
        printAll(&screen, "e\u{0301}\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{1F1EF}\u{1F1F5}\u{1F44B}\u{1F3FD}x")
        let cells = screen.grid[0].cells
        XCTAssertEqual(cells[0].text, "e\u{0301}")
        XCTAssertEqual(cells[1].text, "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}")
        XCTAssertTrue(cells[2].isWideTail)
        XCTAssertEqual(cells[3].text, "\u{1F1EF}\u{1F1F5}")
        XCTAssertEqual(cells[5].text, "\u{1F44B}\u{1F3FD}")
        XCTAssertEqual(cells[7].text, "x")
        XCTAssertEqual(screen.cursorColumn, 8)
    }

    func testClusterKeptAcrossReads() {
        // The terminal feeds the screen scalar by scalar; neither a read boundary nor what comes between changes that.
        var screen = VTScreen(rows: 2, columns: 10)
        screen.printScalar("e")
        screen.printScalar("\u{0301}")
        XCTAssertEqual(screen.grid[0].cells[0].text, "e\u{0301}")
        screen.printScalar("\u{1F1EF}")
        screen.printScalar("\u{1F1F5}")
        XCTAssertEqual(screen.grid[0].cells[1].text, "\u{1F1EF}\u{1F1F5}")
    }

    func testVS16WidensInPlaceAndMovesTheCursor() {
        var screen = VTScreen(rows: 2, columns: 10)
        printAll(&screen, "\u{2764}")
        XCTAssertEqual(screen.cursorColumn, 1)
        printAll(&screen, "\u{FE0F}x")
        XCTAssertEqual(screen.grid[0].cells[0].width, 2)
        XCTAssertTrue(screen.grid[0].cells[1].isWideTail)
        XCTAssertEqual(screen.grid[0].cells[2].text, "x")
    }

    func testVS16AtTheLastColumnWrapsTheGrapheme() {
        var screen = VTScreen(rows: 3, columns: 4)
        printAll(&screen, "abc\u{2764}")
        XCTAssertTrue(screen.pendingWrap)
        printAll(&screen, "\u{FE0F}")
        XCTAssertEqual(screen.grid[0].text, "abc")
        XCTAssertEqual(screen.grid[1].cells[0].text, "\u{2764}\u{FE0F}")
        XCTAssertTrue(screen.grid[1].cells[1].isWideTail)
        XCTAssertEqual(screen.cursorRow, 1)
        XCTAssertEqual(screen.cursorColumn, 2)
        // Without autowrap there is no room for it, and the selector is dropped.
        var narrow = VTScreen(rows: 1, columns: 4)
        narrow.setAutowrap(false)
        printAll(&narrow, "abc\u{2764}\u{FE0F}")
        XCTAssertEqual(narrow.grid[0].cells[3].text, "\u{2764}")
        XCTAssertEqual(narrow.grid[0].cells[3].width, 1)
    }

    func testVS15NarrowsInPlace() {
        var screen = VTScreen(rows: 1, columns: 10)
        printAll(&screen, "\u{231A}\u{FE0E}x")
        XCTAssertEqual(screen.grid[0].cells[0].width, 1)
        XCTAssertEqual(screen.grid[0].cells[1].text, "x")
        XCTAssertFalse(screen.grid[0].cells.contains { $0.isWideTail })
    }

    func testMarksPerCellAreBounded() {
        var screen = VTScreen(rows: 1, columns: 4)
        printAll(&screen, "a" + String(repeating: "\u{0301}", count: 500))
        XCTAssertEqual(screen.grid[0].cells[0].text.unicodeScalars.count, VTWidth.maxScalars)
        XCTAssertEqual(screen.cursorColumn, 1)
    }

    func testRandomScalarsKeepTheGridWhole() {
        var rng = SeededGenerator(seed: 1047)
        var screen = VTScreen(rows: 5, columns: 7, scrollbackLimit: 10)
        let pool: [Unicode.Scalar] = ["a", "日", "\u{0301}", "\u{200D}", "\u{FE0F}", "\u{FE0E}", "\u{2764}", "\u{1F642}",
                                      "\u{1F1EF}", "\u{1F1F5}", "\u{1F44B}", "\u{1F3FD}", "\u{1F468}", "\u{1160}"]
        for step in 0..<30_000 {
            switch rng.next() % 12 {
            case 0: screen.newLine()
            case 1: screen.moveTo(row: Int(rng.next() % 5), column: Int(rng.next() % 7))
            case 2: screen.setAutowrap(rng.next() % 3 != 0)
            case 3: screen.deleteCharacters(1)
            default: screen.printScalar(pool[Int(rng.next() % UInt64(pool.count))])
            }
            XCTAssertTrue(screen.grid.allSatisfy { $0.cells.count == 7 }, "step \(step)")
            XCTAssertTrue((0..<7).contains(screen.cursorColumn) && (0..<5).contains(screen.cursorRow), "step \(step)")
            for row in screen.grid {
                for (c, cell) in row.cells.enumerated() {
                    XCTAssertLessThanOrEqual(cell.text.unicodeScalars.count, VTWidth.maxScalars)
                    if cell.isWideTail { XCTAssertTrue(c > 0 && row.cells[c - 1].width == 2, "step \(step)") }
                    if cell.width == 2 { XCTAssertTrue(c + 1 < 7 && row.cells[c + 1].isWideTail, "step \(step)") }
                }
            }
        }
    }

    /// The cell a wide character has no room in looks like the text around it, and is no part of the line.
    func testTheBlankAtTheEdge() {
        for wide in ["日", "\u{2764}\u{FE0F}"] {
            var t = VTTerminal(rows: 3, columns: 4)
            t.feed(Array("\u{1B}[7;4;41mabc\(wide)".utf8))
            XCTAssertEqual(t.screen.grid[0].cells[3].style, t.screen.grid[0].cells[2].style)
            t.resize(rows: 3, columns: 10)
            XCTAssertEqual(t.screen.grid[0].text, "abc\(wide)")
        }
    }

    /// Joining the same cell over and over, as a few bytes of REP can ask for, reads its text once.
    func testManyJoinsAreQuick() {
        var t = VTTerminal(rows: 50, columns: 200)
        let start = Date()
        t.feed(Array(("\u{1100}" + String(repeating: "\u{1B}[65535b", count: 100)).utf8))
        XCTAssertLessThan(Date().timeIntervalSince(start), 20, "a second or two in a debug build; minutes before")
        XCTAssertEqual(t.screen.grid[0].cells[0].text.unicodeScalars.count, VTWidth.maxScalars)
        XCTAssertEqual(t.screen.cursorColumn, 2)
    }

    // MARK: Review cases

    func testEmojiSequencesAreWide() {
        XCTAssertEqual(VTWidth.width(of: scalars("\u{270C}\u{1F3FD}")), 1)                    // ✌🏽 without VS16
        XCTAssertEqual(VTWidth.width(of: scalars("\u{2764}\u{200D}\u{1F525}")), 2)           // ❤‍🔥 without VS16
        XCTAssertEqual(VTWidth.width(of: scalars("\u{1F1FA}\u{1F1F8}")), 2)                   // 🇺🇸
        XCTAssertEqual(VTWidth.width(of: scalars("1\u{FE0F}\u{20E3}")), 2)                    // keycap
        XCTAssertEqual(VTWidth.width(of: scalars("1\u{FE0F}")), 2)                             // "1" is a base
        // Selectors count only right after a base, wherever it is in the cluster (⚕ is one).
        XCTAssertEqual(VTWidth.width(of: scalars("\u{1F469}\u{200D}\u{2695}\u{FE0E}")), 1)
        XCTAssertEqual(VTWidth.width(of: scalars("\u{2764}\u{FE0F}\u{FE0E}")), 2)
        XCTAssertEqual(VTWidth.width(of: "\u{07}" as Unicode.Scalar), 0)
        XCTAssertEqual(VTWidth.width(of: "\u{85}" as Unicode.Scalar), 0)
    }

    func testZWJRules() {
        // Marks still extend after a ZWJ; modifiers do not.
        XCTAssertTrue(VTWidth.extends("\u{093E}", cluster: scalars("\u{0915}\u{094D}\u{200D}")))
        XCTAssertTrue(VTWidth.extends("\u{FE0F}", cluster: scalars("\u{2764}\u{200D}")))
        XCTAssertFalse(VTWidth.extends("\u{1F3FB}", cluster: scalars("\u{1F600}\u{200D}")))
        XCTAssertFalse(VTWidth.extends("\u{1F469}", cluster: scalars("\u{1F3FB}\u{200D}")))
    }

    func testWideningInInsertModeShiftsOnlyForTheCharacter() {
        var screen = VTScreen(rows: 1, columns: 6)
        printAll(&screen, "ABC")
        screen.setInsert(true)
        screen.moveTo(row: 0, column: 0)
        printAll(&screen, "\u{2764}\u{FE0F}")
        XCTAssertEqual(screen.grid[0].text, "\u{2764}\u{FE0F}BC")
        XCTAssertEqual(screen.cursorColumn, 2)
    }

    func testOneColumnScreenHasNoHalves() {
        var screen = VTScreen(rows: 2, columns: 1)
        printAll(&screen, "中")
        XCTAssertEqual(screen.grid[0].cells[0].width, 1)
        printAll(&screen, "\u{2764}\u{FE0F}")
        XCTAssertTrue(screen.grid.allSatisfy { $0.cells.allSatisfy { $0.width == 1 } })
    }

    func testACharacterIsContinuedAfterACursorMove() {
        var screen = VTScreen(rows: 1, columns: 6)
        printAll(&screen, "\u{1F1FA}")
        screen.cursorForward(1)
        screen.cursorBackward(1)
        printAll(&screen, "\u{1F1F8}")
        XCTAssertEqual(screen.grid[0].cells[0].text, "\u{1F1FA}\u{1F1F8}")
    }

    func testRepeatLeavesOutWhatJoined() {
        var screen = VTScreen(rows: 1, columns: 6)
        screen.setAutowrap(false)
        screen.moveTo(row: 0, column: 5)
        printAll(&screen, "\u{2764}\u{FE0F}")
        screen.moveTo(row: 0, column: 0)
        screen.repeatLast(1)
        XCTAssertEqual(screen.grid[0].cells[0].text, "\u{2764}")
        XCTAssertEqual(screen.grid[0].cells[0].width, 1)
    }

    func testSelectorsAfterOtherCharactersAreDropped() {
        // libghostty keeps no selector it ignores: the cell holds the base alone (corpus case program-emoji).
        var screen = VTScreen(rows: 1, columns: 10)
        printAll(&screen, "\u{1F600}\u{FE0E}]a\u{FE0F}")
        XCTAssertEqual(screen.grid[0].cells[0].text, "\u{1F600}")
        XCTAssertEqual(screen.grid[0].cells[0].width, 2)
        XCTAssertEqual(screen.grid[0].cells[2].text, "]")
        XCTAssertEqual(screen.grid[0].cells[3].text, "a")
    }
}
