@testable import CmdsCore
import XCTest

/// Decorations and cursors as `font/sprite/draw/special.zig` draws them, on a 9 × 17 cell with 1-pixel lines
/// (`Metrics.calc`: baseline 2 up, underline at row 16, strikethrough at row 10).
final class VTSpriteSpecialTests: XCTestCase {
    let m = VTSpriteTests.metrics(9, 15, 2, 1)

    /// The cell rows (−padding…) that have ink, and the columns of one row.
    private func rows(_ c: VTSpriteCanvas) -> [Int] {
        (0..<c.rows).filter { y in (0..<c.stride).contains { c.pixels[y * c.stride + $0] > 0 } }.map { $0 - c.paddingY }
    }

    private func columns(_ c: VTSpriteCanvas, row: Int) -> [Int] {
        (0..<c.stride).filter { c.pixels[(row + c.paddingY) * c.stride + $0] > 0 }.map { $0 - c.paddingX }
    }

    func testMetricsUsed() {
        XCTAssertEqual([m.underlinePosition, m.underlineThickness, m.strikethroughPosition, m.cursorHeight],
                       [16, 1, 10, 17])
    }

    func testLines() {
        XCTAssertEqual(rows(VTSprite.render(.underline, metrics: m)), [16])
        XCTAssertEqual(columns(VTSprite.render(.underline, metrics: m), row: 16), Array(0..<9))
        XCTAssertEqual(rows(VTSprite.render(.underlineDouble, metrics: m)), [15, 17])
        XCTAssertEqual(rows(VTSprite.render(.strikethrough, metrics: m)), [10])
        XCTAssertEqual(rows(VTSprite.render(.overline, metrics: m)), [0])
        // Dashes of width/3 + 1 = 4, every other one from the left: 0–3 and 8–11 (into the padding).
        XCTAssertEqual(columns(VTSprite.render(.underlineDashed, metrics: m), row: 16), [0, 1, 2, 3, 8, 9, 10])
        // Over two cells the line is twice as long.
        XCTAssertEqual(columns(VTSprite.render(.underline, metrics: m, cells: 2), row: 16), Array(0..<18))
    }

    func testCursors() {
        let block = VTSprite.render(.cursorRect, metrics: m)
        XCTAssertEqual(rows(block), Array(0..<17))
        XCTAssertEqual(columns(block, row: 5), Array(0..<9))
        let hollow = VTSprite.render(.cursorHollowRect, metrics: m)
        XCTAssertEqual(columns(hollow, row: 0), Array(0..<9))
        XCTAssertEqual(columns(hollow, row: 5), [0, 8])
        // The bar straddles the cell's left edge: one pixel at x = −1.
        let bar = VTSprite.render(.cursorBar, metrics: m)
        XCTAssertEqual(columns(bar, row: 5), [-1])
        XCTAssertEqual(rows(bar), Array(0..<17))
        XCTAssertEqual(rows(VTSprite.render(.cursorUnderline, metrics: m)), [16])
    }

    func testDotsAndWave() {
        // Radius 1/√2: min(ceil(9/2.83), floor(9/2.12), floor(9/2.41)) = 3 dots, centred on row 16.5.
        let dots = VTSprite.render(.underlineDotted, metrics: m)
        let row = columns(dots, row: 16)
        XCTAssertFalse(row.isEmpty)
        XCTAssertTrue(rows(dots).allSatisfy { (15...17).contains($0) })
        // Three separate dots, centred at x = 1.5, 4.5 and 7.5: their mostly covered pixels.
        let solid = (0..<dots.stride).filter { dots.pixels[(16 + dots.paddingY) * dots.stride + $0] >= 128 }
        XCTAssertEqual(solid.map { $0 - dots.paddingX }, [1, 4, 7])
        // The wave is kept inside the bottom padding (17 + 4 rows) and spans the width.
        let wave = VTSprite.render(.underlineCurly, metrics: m)
        XCTAssertTrue(rows(wave).allSatisfy { $0 < 21 })
        XCTAssertGreaterThanOrEqual(rows(wave).count, 3)
    }

    func testEverySpriteFitsTinyCells() {
        let tiny = VTSpriteTests.metrics(1, 1, 0, 1)
        for sprite in VTSpecialSprite.allCases { _ = VTSprite.render(sprite, metrics: tiny) }
    }

    // MARK: In the atlas

    private func cache(_ change: (inout VTFontMetrics) -> Void = { _ in }) throws -> VTGlyphCache {
        var metrics = VTFontMetrics(families: VTFontFamilies("Menlo"), points: 13, scale: 2)
        metrics.cellWidth = 16
        metrics.cellHeight = 32
        metrics.cursorHeight = 32
        metrics.underlinePosition = 27
        metrics.cursorThickness = 2
        change(&metrics)
        let resolver = VTFontResolver(families: VTFontFamilies("Menlo"), points: 13, scale: 2)
        return VTGlyphCache(resolver: resolver, metrics: metrics)
    }

    /// libghostty's "full height cursor sprites respect cursor height metric".
    func testCursorsOfAnotherHeightAreCentredInTheCell() throws {
        for (height, top) in [(24, 28), (32, 32), (40, 36)] {
            let cache = try cache { $0.cursorHeight = height }
            for cursor in [VTSpecialSprite.cursorRect, .cursorHollowRect, .cursorBar] {
                let glyph = try XCTUnwrap(cache.glyph(for: cursor))
                XCTAssertEqual(glyph.region.height, height, "\(cursor)")
                XCTAssertEqual(glyph.offsetY, top, "\(cursor)")
            }
            XCTAssertEqual(cache.glyph(for: VTSpecialSprite.underline)?.offsetY, 32 - 27)
        }
    }

    func testDrawnOnceInTheGrayscaleAtlas() throws {
        let cache = try cache()
        let first = VTSpecialSprite.allCases.map { cache.glyph(for: $0) }
        XCTAssertTrue(first.allSatisfy { $0?.isEmpty == false && $0?.isColor == false })
        let modified = cache.grayscale.modified
        XCTAssertEqual(VTSpecialSprite.allCases.map { cache.glyph(for: $0) }, first)
        XCTAssertEqual(cache.grayscale.modified, modified)
        XCTAssertEqual(cache.glyph(for: VTSpecialSprite.cursorRect, cells: 2)?.region.width, 32)
        XCTAssertEqual(cache.glyph(for: VTSpecialSprite.cursorBar)?.offsetX, -1)
        // A line is drawn cell by cell.
        XCTAssertEqual(cache.glyph(for: VTSpecialSprite.underlineCurly, cells: 2),
                       cache.glyph(for: VTSpecialSprite.underlineCurly))
    }

    func testUnderlineStyles() {
        XCTAssertNil(VTSpecialSprite(.none))
        XCTAssertEqual([.single, .double, .curly, .dotted, .dashed].map { VTSpecialSprite($0) },
                       [.underline, .underlineDouble, .underlineCurly, .underlineDotted, .underlineDashed])
    }
}
