import XCTest
@testable import CmdsCore

final class VTSymbolsTests: XCTestCase {
    /// A row of `columns` cells after `text`.
    private func room(_ text: String, _ column: Int, columns: Int = 4) -> Int {
        var terminal = VTTerminal(rows: 1, columns: columns)
        terminal.feed(Data(text.utf8))
        return VTSymbols.room(in: terminal.screen.grid[0].cells, at: column)
    }

    /// libghostty's "Cell constraint widths" (U+F19C an icon, U+E0B0 Powerline).
    func testRoom() {
        let icon = "\u{F19C}", powerline = "\u{E0B0}"
        XCTAssertEqual(room(icon, 0), 2, "nothing after it")
        XCTAssertEqual(room(icon + "z", 0), 1)
        XCTAssertEqual(room(icon + " z", 0), 2)
        XCTAssertEqual(room(icon + "\u{2002}z", 0), 2)
        XCTAssertEqual(room(icon + "\u{A0}z", 0), 1, "a no-break space")
        XCTAssertEqual(room("   " + icon, 3), 1, "the end of the row")
        XCTAssertEqual(room("z" + icon, 1), 2)
        XCTAssertEqual(room(icon + icon, 0), 1)
        XCTAssertEqual(room(icon + icon, 1), 1)
        XCTAssertEqual(room(icon + " " + icon, 0), 2)
        XCTAssertEqual(room(icon + " " + icon, 2), 2)
        XCTAssertEqual(room(icon + powerline, 0), 1)
        XCTAssertEqual(room(powerline + icon, 1), 2)
        XCTAssertEqual(room(powerline, 0), 2)
        XCTAssertEqual(room(powerline + " z", 0), 2)
        XCTAssertEqual(room("a", 0), 1, "text")
        XCTAssertEqual(room("水", 0), 2)
        XCTAssertEqual(room("水", 9), 1, "no such column")
    }

    func testRules() {
        // Every character of libghostty's table, no range over another.
        XCTAssertEqual(VTSymbols.rules.constraints.count, 276)
        XCTAssertEqual(VTSymbols.rules.ranges.map { Int($0.last - $0.first) + 1 }.reduce(0, +), 10410)
        for (a, b) in zip(VTSymbols.rules.ranges, VTSymbols.rules.ranges.dropFirst()) {
            XCTAssertLessThan(a.last, b.first)
        }
        var icon = VTGlyphConstraint()
        icon.size = .fitCover1
        icon.height = .icon
        icon.alignHorizontal = .center1
        icon.alignVertical = .center1
        XCTAssertEqual(VTSymbols.constraint(for: 0x23FB), icon)
        XCTAssertEqual(VTSymbols.constraint(for: 0xE00A), icon)
        var menu = icon
        menu.size = .cover
        menu.maxCells = 1
        (menu.padLeft, menu.padRight, menu.padTop, menu.padBottom) = (0.05, 0.05, 0.05, 0.05)
        XCTAssertEqual(VTSymbols.constraint(for: 0x2630), menu)
        // Written out, with every field that has a side: a rule read into the wrong field shows.
        var left = VTGlyphConstraint()
        left.size = .stretch
        left.maxCells = 1
        left.alignHorizontal = .end
        left.alignVertical = .center1
        (left.padLeft, left.padRight, left.padTop, left.padBottom) = (-0.03, -0.03, -0.005, -0.005)
        left.maxXYRatio = 0.7
        XCTAssertEqual(VTSymbols.constraint(for: 0xE0B2), left)
        var bracket = VTGlyphConstraint()
        bracket.size = .cover
        bracket.maxCells = 1
        bracket.alignHorizontal = .center1
        bracket.alignVertical = .center1
        (bracket.padTop, bracket.padBottom) = (0.15, 0.15)
        (bracket.relativeWidth, bracket.relativeHeight) = (0.7142857142857143, 0.8910614525139665)
        (bracket.relativeX, bracket.relativeY) = (0.1428571428571428, 0.0349162011173184)
        XCTAssertEqual(VTSymbols.constraint(for: 0x276C), bracket)
        // Without a rule: symbols fit their cells, text is as it is.
        XCTAssertEqual(VTSymbols.constraint(for: 0x2190), .symbol)
        XCTAssertEqual(VTSymbols.constraint(for: 0x1F600), .symbol)
        for text: UInt32 in [0, 0x41, 0x30A2, 0xFF66, 0x6C34, 0x110000, .max] {
            XCTAssertEqual(VTSymbols.constraint(for: text), .none)
        }
    }

    func testSymbolBlocks() {
        let blocks: [ClosedRange<UInt32>] = [0x2190...0x21FF, 0x2460...0x24FF, 0x2600...0x27BF, 0xE000...0xF8FF,
                                            0x1F100...0x1F1FF, 0x1F300...0x1F64F, 0x1F680...0x1F6FF,
                                            0xF0000...0xFFFFD, 0x100000...0x10FFFD]
        for block in blocks {
            XCTAssertTrue(VTSymbols.isSymbol(block.lowerBound) && VTSymbols.isSymbol(block.upperBound))
            XCTAssertFalse(VTSymbols.isSymbol(block.lowerBound - 1) || VTSymbols.isSymbol(block.upperBound + 1))
        }
    }

    /// Which rule each character of the whole table gets, against `generate-nerd-font-table.py --expand`, when `CMDS_NERD_FONT_RULES` names its output.
    func testEveryRuleAgainstTheOriginal() throws {
        guard let path = ProcessInfo.processInfo.environment["CMDS_NERD_FONT_RULES"] else { throw XCTSkip("no file") }
        var expected: [UInt32: Substring] = [:]
        let file = try String(contentsOfFile: path, encoding: .utf8)
        for line in file.split(separator: "\n") {
            let space = try XCTUnwrap(line.firstIndex(of: " "))
            expected[try XCTUnwrap(UInt32(line[..<space], radix: 16))] = line[line.index(after: space)...]
        }
        XCTAssertEqual(expected.count, 10410)
        for codepoint in UInt32(0)...0x10FFFF {
            let constraint = VTSymbols.constraint(for: codepoint)
            if let text = expected[codepoint] {
                XCTAssertEqual(constraint, VTSymbols.constraint(text), String(codepoint, radix: 16))
            } else {
                XCTAssertTrue(constraint == .none || constraint == .symbol, String(codepoint, radix: 16))
            }
        }
        // Read back field by field: nothing in a rule is unknown to the reader.
        let fields = Set(expected.values).flatMap { $0.split(separator: " ") }
        for field in fields where !["size=none", "height=cell", "cells=2"].contains(field) {
            let isDefault = ["pl", "pr", "pt", "pb", "rx", "ry"].contains { field.hasPrefix($0 + "=") }
                && Double(field.split(separator: "=")[1]) == 0
            if !isDefault { XCTAssertNotEqual(VTSymbols.constraint(field), VTGlyphConstraint(), String(field)) }
        }
    }
}
