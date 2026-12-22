@testable import CmdsCore
import CoreText
import XCTest

/// Glyphs rasterized into the atlases as libghostty's `SharedGrid.renderGlyph` does.
final class VTGlyphCacheTests: XCTestCase {
    private func menlo(atlasSize: Int = 512) throws -> VTGlyphCache {
        let font = CTFontCreateWithName("Menlo-Regular" as CFString, 26, nil)
        try XCTSkipUnless((CTFontCopyPostScriptName(font) as String) == "Menlo-Regular", "Menlo not installed")
        return VTGlyphCache(resolver: VTFontResolver(primary: font, points: 13),
                            metrics: VTFontMetrics(VTFaceMetrics(font: font)), atlasSize: atlasSize)
    }

    private func pixels(_ glyph: VTGlyph, _ cache: VTGlyphCache) -> [[UInt8]] {
        let atlas = glyph.isColor ? cache.color : cache.grayscale, depth = atlas.format.depth
        return (0..<glyph.region.height).map { row in
            let start = ((glyph.region.y + row) * atlas.size + glyph.region.x) * depth
            return Array(atlas.data[start..<start + glyph.region.width * depth])
        }
    }

    func testALetterSitsOnTheBaseline() throws {
        let cache = try menlo(), m = cache.metrics
        let h = try XCTUnwrap(cache.glyph(for: 0x48)), g = try XCTUnwrap(cache.glyph(for: 0x67))
        XCTAssertFalse(h.isColor)
        // "H" stands on the baseline, "g" goes below it; both stay in the cell.
        XCTAssertEqual(h.offsetY - h.region.height, m.cellBaseline)
        XCTAssertLessThan(g.offsetY - g.region.height, m.cellBaseline)
        for glyph in [h, g] {
            XCTAssertGreaterThanOrEqual(glyph.offsetX, 0)
            XCTAssertLessThanOrEqual(glyph.offsetX + glyph.region.width, m.cellWidth)
            XCTAssertLessThanOrEqual(glyph.offsetY, m.cellHeight)
        }
        // Upright, not mirrored: "L" has its foot in the last row, to the right of the stem.
        let l = try XCTUnwrap(cache.glyph(for: 0x4C)), rows = pixels(l, cache)
        XCTAssertGreaterThan(rows[rows.count - 2].filter { $0 > 128 }.count,
                             rows[rows.count / 2].filter { $0 > 128 }.count)
        XCTAssertLessThan(rows[rows.count / 2].last ?? 255, 32)
        XCTAssertGreaterThan(rows.joined().max() ?? 0, 200)
    }

    func testDrawnOnce() throws {
        let cache = try menlo()
        let first = try XCTUnwrap(cache.glyph(for: 0x41)), modified = cache.grayscale.modified
        XCTAssertEqual(cache.glyph(for: 0x41), first)
        // Room and width change nothing without a constraint.
        XCTAssertEqual(cache.glyph(for: 0x41, cells: 2, room: .max), first)
        XCTAssertEqual(cache.grayscale.modified, modified)
    }

    func testASpaceIsEmpty() throws {
        let cache = try menlo()
        XCTAssertEqual(cache.glyph(for: 0x20)?.isEmpty, true)
        XCTAssertEqual(cache.grayscale.modified, 0)
    }

    func testAnEmojiIsInColourAndFitsTwoCells() throws {
        let cache = try menlo(), m = cache.metrics
        let smile = try XCTUnwrap(cache.glyph(for: 0x1F600, cells: 2))
        XCTAssertTrue(smile.isColor)
        XCTAssertEqual(cache.grayscale.modified, 0)
        XCTAssertGreaterThanOrEqual(smile.offsetX, 0)
        XCTAssertLessThanOrEqual(smile.offsetX + smile.region.width, 2 * m.cellWidth)
        XCTAssertGreaterThan(smile.region.width, m.cellWidth)
        // Yellow in the middle: BGRA with little blue.
        let rows = pixels(smile, cache), row = rows[rows.count * 2 / 5]
        let middle = Array(row[(row.count / 8 * 4)..<(row.count / 8 * 4 + 4)])
        XCTAssertGreaterThan(middle[2], 180)
        XCTAssertLessThan(middle[0], middle[2])
        XCTAssertEqual(middle[3], 255)
    }

    /// The bitmap put back in the cell is what `VTSprite` drew, trimmed or not.
    func testSpritesKeepTheirPlace() throws {
        let cache = try menlo()
        for (codepoint, cells) in [(0x2500, 1), (0x2502, 1), (0x253C, 1), (0x2588, 1), (0x2580, 1), (0x2571, 1),
                                   (0xE0B0, 1), (0x2801, 2)] as [(UInt32, Int)] {
            let canvas = try XCTUnwrap(VTSprite.render(codepoint, metrics: cache.metrics, cells: cells))
            let glyph = try XCTUnwrap(cache.glyph(for: codepoint, cells: cells))
            var back = [UInt8](repeating: 0, count: canvas.pixels.count)
            for (row, values) in pixels(glyph, cache).enumerated() {
                let y = canvas.height + canvas.paddingY - glyph.offsetY + row
                for (column, value) in values.enumerated() {
                    back[y * canvas.stride + glyph.offsetX + canvas.paddingX + column] = value
                }
            }
            XCTAssertEqual(back, canvas.pixels, String(codepoint, radix: 16))
        }
    }

    /// The box drawing is drawn here whatever presentation is asked for.
    func testASpriteWhateverThePresentation() throws {
        let cache = try menlo()
        let line = try XCTUnwrap(cache.glyph(for: 0x2500))
        XCTAssertEqual(cache.glyph(for: 0x2500, presentation: .emoji), line)
        XCTAssertEqual(cache.glyph(for: 0x2500, presentation: .text), line)
    }

    func testASymbolTooWideIsScaledIntoItsCell() throws {
        let font = CTFontCreateWithName("Menlo-Regular" as CFString, 26, nil)
        let wide = CTFontCreateWithName("STIXTwoMath-Regular" as CFString, 26, nil)
        try XCTSkipUnless((CTFontCopyPostScriptName(font) as String) == "Menlo-Regular"
            && (CTFontCopyPostScriptName(wide) as String) == "STIXTwoMath-Regular", "fonts not installed")
        // U+2B24 BLACK LARGE CIRCLE from this font, where it is wider than a cell, whatever else is installed.
        let resolver = VTFontResolver(primary: font, points: 13)
        resolver.discover = { _, _, _ in [CTFontCopyFontDescriptor(wide)] }
        let cache = VTGlyphCache(resolver: resolver, metrics: VTFontMetrics(VTFaceMetrics(font: font)))
        let m = cache.metrics
        let free = try XCTUnwrap(cache.glyph(for: 0x2B24))
        let fitted = try XCTUnwrap(cache.glyph(for: 0x2B24, constraint: .symbol))
        let two = try XCTUnwrap(cache.glyph(for: 0x2B24, constraint: .symbol, room: 2))
        XCTAssertGreaterThan(free.region.width, m.cellWidth)
        XCTAssertLessThanOrEqual(fitted.region.width, m.cellWidth + 1)
        XCTAssertGreaterThan(two.region.width, fitted.region.width)
    }

    func testAFullAtlasGrowsAndKeepsItsGlyphs() throws {
        let cache = try menlo(atlasSize: 32)
        let a = try XCTUnwrap(cache.glyph(for: 0x41)), before = pixels(a, cache)
        for codepoint in UInt32(0x42)...0x7E { XCTAssertNotNil(cache.glyph(for: codepoint)) }
        XCTAssertGreaterThan(cache.grayscale.size, 32)
        XCTAssertGreaterThan(cache.grayscale.resized, 0)
        XCTAssertEqual(pixels(a, cache), before)
    }

    func testMissingCharactersAndFaces() throws {
        let cache = try menlo()
        XCTAssertNil(cache.glyph(for: 0xD800))
        XCTAssertNil(cache.glyph(1, face: 99))
    }
}
