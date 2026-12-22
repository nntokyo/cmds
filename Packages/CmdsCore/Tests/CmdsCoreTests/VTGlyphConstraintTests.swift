@testable import CmdsCore
import XCTest

/// `font/Glyph.zig`'s "Constraints" test, with its numbers (JetBrains Mono at size 12 and 96 dpi).
final class VTGlyphConstraintTests: XCTestCase {
    private typealias Box = VTGlyphConstraint.Box

    private let metrics: VTFontMetrics = {
        var m = VTFontMetrics(VTFaceMetrics(pxPerEm: 16, cellWidth: 9.6, ascent: 16, descent: -5, lineGap: 0))
        m.cellWidth = 10
        m.cellHeight = 22
        m.cellBaseline = 5
        m.iconHeight = 21.12
        m.iconHeightSingle = 44.48 / 3
        m.faceWidth = 9.6
        m.faceHeight = 21.12
        m.faceY = 0.2
        return m
    }()

    private func check(_ c: VTGlyphConstraint, _ glyph: Box, cells: Int, _ expected: Box, line: UInt = #line) {
        let got = c.constrain(glyph, metrics: metrics, cells: cells)
        XCTAssertEqual(got.width, expected.width, accuracy: 1e-6, line: line)
        XCTAssertEqual(got.height, expected.height, accuracy: 1e-6, line: line)
        XCTAssertEqual(got.x, expected.x, accuracy: 1e-6, line: line)
        XCTAssertEqual(got.y, expected.y, accuracy: 1e-6, line: line)
    }

    func testNoneChangesNothing() {
        let x = Box(width: 6.784, height: 15.28, x: 1.408, y: 4.84)
        check(.none, x, cells: 1, x)
        check(.none, x, cells: 2, x)
    }

    func testSymbolScalesDownToItsCell() {
        let square = Box(width: 10.272, height: 10.272, x: 2.864, y: 5.304)
        check(.symbol, square, cells: 1, Box(width: 9.6, height: 9.6, x: 0, y: 5.64))
        check(.symbol, square, cells: 2, square)
    }

    func testEmojiCoversTwoCells() {
        check(.emoji, Box(width: 20, height: 20, x: 0.46, y: 1), cells: 2,
              Box(width: 18.72, height: 18.72, x: 0.44, y: 1.4))
    }

    func testStretchFillsTheCells() {
        var c = VTGlyphConstraint()
        c.size = .stretch
        c.alignHorizontal = .start
        c.alignVertical = .center1
        let flame = Box(width: 16.796875, height: 16.46875, x: -0.796875, y: 1.7109375)
        check(c, flame, cells: 1, Box(width: 10, height: 22, x: 0, y: 0))
        check(c, flame, cells: 2, Box(width: 20, height: 22, x: 0, y: 0))
        c.maxXYRatio = 0.5
        XCTAssertEqual(c.constrain(flame, metrics: metrics, cells: 2).width, 11, accuracy: 1e-6)
    }

    /// U+EA61 with its entry of `nerd_font_tables.zig`: scaled and placed as part of its group's larger box.
    func testAnIconInItsGroup() {
        var c = VTGlyphConstraint()
        c.size = .fitCover1
        c.height = .icon
        c.alignHorizontal = .center1
        c.alignVertical = .center1
        c.relativeWidth = 0.7513020833333334
        c.relativeHeight = 0.9291573452647278
        c.relativeX = 0.0846354166666667
        c.relativeY = 0.0708426547352722
        let bulb = Box(width: 9.015625, height: 13.015625, x: 3.015625, y: 3.76525)
        check(c, bulb, cells: 1, Box(width: 7.2125, height: 10.4125, x: 0.8125, y: 5.950695224719102))
        check(c, bulb, cells: 2, Box(width: 9.015625, height: 13.015625, x: 1.015625, y: 4.7483690308988775))
    }

    func testAnIconKeepsItsSizeWithRoomForTwoCells() {
        var c = VTGlyphConstraint()
        c.size = .fitCover1
        c.height = .icon
        c.alignHorizontal = .center1
        c.alignVertical = .center1
        let icon = Box(width: 5, height: 5, x: 1, y: 6)
        let one = c.constrain(icon, metrics: metrics, cells: 1), two = c.constrain(icon, metrics: metrics, cells: 2)
        XCTAssertEqual(one.width, 9.6, accuracy: 1e-6)
        XCTAssertEqual(two.width, one.width, accuracy: 1e-6)
    }
}
