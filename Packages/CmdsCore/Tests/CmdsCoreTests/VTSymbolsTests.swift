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
        // Without a rule: symbols fit their cells, text is as it is.
        XCTAssertEqual(VTSymbols.constraint(for: 0x2190), .symbol)
        XCTAssertEqual(VTSymbols.constraint(for: 0x1F600), .symbol)
        for text: UInt32 in [0, 0x41, 0x30A2, 0xFF66, 0x6C34, 0x110000, .max] {
            XCTAssertEqual(VTSymbols.constraint(for: text), .none)
        }
    }

    /// The whole table against `generate-nerd-font-table.py --expand`, when `CMDS_NERD_FONT_RULES` names its output.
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
