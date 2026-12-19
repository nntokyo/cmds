@testable import CmdsCore
import CoreGraphics
import ImageIO
import XCTest

/// The sprite glyphs against libghostty's own reference images (`font/sprite/testdata`, copied to
/// VTFixtures/sprites): each image is a 16 × 16 grid of the cells of a block (U+2500–25FF, U+2800–28FF,
/// U+E000–E0FF, U+F500–F6FF, U+1CC00–1CEFF, U+1FB00–1FBFF) with their padding, drawn by
/// `Face.zig`'s `testDrawRanges` at four sizes (even and odd cells and line thicknesses).
final class VTSpriteTests: XCTestCase {
    /// (cell width, ascent, descent, thickness) as `testDrawRanges` is called.
    static let sizes = [(18, 30, 6, 4), (12, 20, 4, 3), (11, 19, 2, 2), (9, 15, 2, 1)]

    /// Drawn with antialiasing (z2d there, Core Graphics here): compared with a tolerance.
    static let antialiased = Set<UInt32>([0x256D, 0x256E, 0x256F, 0x2570, 0x2571, 0x2572, 0x2573,
                                          0x25E2, 0x25E3, 0x25E4, 0x25E5, 0x25F8, 0x25F9, 0x25FA, 0x25FF])
        .union(VTSpritePowerline.codepoints).union(UInt32(0xF5D6)...0xF60D).union(VTSpriteLegacy.antialiased)
        .union(VTSpriteLegacySupplement.antialiased)
    static let antialiasedMaxDiff = 24
    /// The corner and cell diagonals and circles of U+1FB00–1FBFF.
    static let legacyThinLines = Set(UInt32(0x1FBA0)...0x1FBAE).union(UInt32(0x1FBD0)...0x1FBE3)
        .union(UInt32(0x1FBE8)...0x1FBEF)

    static func metrics(_ width: Int, _ ascent: Int, _ descent: Int, _ thickness: Int) -> VTFontMetrics {
        VTFontMetrics(VTFaceMetrics(pxPerEm: 16, cellWidth: Double(width), ascent: Double(ascent),
                                    descent: -Double(descent), lineGap: 0, underlineThickness: Double(thickness),
                                    strikethroughThickness: Double(thickness)))
    }

    /// The reference image's pixels, row-major.
    static func reference(_ name: String) throws -> (width: Int, height: Int, pixels: [UInt8]) {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("VTFixtures/sprites/\(name)")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(image.bitsPerPixel, 8, "8-bit grayscale")
        let data = try XCTUnwrap(image.dataProvider?.data) as Data
        var pixels = [UInt8](repeating: 0, count: image.width * image.height)
        for y in 0..<image.height {
            for x in 0..<image.width { pixels[y * image.width + x] = data[y * image.bytesPerRow + x] }
        }
        return (image.width, image.height, pixels)
    }

    func testSpritesMatchLibghostty() throws {
        for (width, ascent, descent, thickness) in Self.sizes {
            let m = Self.metrics(width, ascent, descent, thickness)
            let height = ascent + descent
            XCTAssertEqual([m.cellWidth, m.cellHeight, m.boxThickness], [width, height, thickness])
            for base in [UInt32(0x2500), 0x2800, 0xE000, 0xF500, 0xF600, 0x1CC00, 0x1CD00, 0x1CE00, 0x1FB00] {
                try compare(base: base, m, width, height, thickness)
            }
        }
    }

    /// Every cell of the reference image for `base`...`base + 0xFF`: the sprite where one is drawn, empty where
    /// the font draws the character.
    private func compare(base: UInt32, _ m: VTFontMetrics, _ width: Int, _ height: Int, _ thickness: Int) throws {
        let name = String(format: "U+%X...U+%X-%dx%d+%d.png", base, base + 0xFF, width, height, thickness)
        let ref = try Self.reference(name)
        let strideX = width + 2 * (width / 4), strideY = height + 2 * (height / 4)
        XCTAssertEqual([ref.width, ref.height], [strideX * 16, strideY * 16])
        for cp in base...(base + 0xFF) {
            let canvas = VTSprite.render(cp, metrics: m)
            if let canvas { XCTAssertEqual([canvas.stride, canvas.rows], [strideX, strideY]) }
            let ox = strideX * Int((cp - base) % 16), oy = strideY * Int((cp - base) / 16)
            var maxDiff = 0, total = 0, ink = 0
            for y in 0..<strideY {
                for x in 0..<strideX {
                    let own = Int(canvas?.pixels[y * strideX + x] ?? 0)
                    let diff = abs(own - Int(ref.pixels[(oy + y) * ref.width + ox + x]))
                    maxDiff = max(maxDiff, diff)
                    total += diff
                    ink += own
                }
            }
            let label = String(format: "U+%04X at %dx%d+%d", cp, width, height, thickness)
            if VTSpritePowerline.codepoints.contains(cp) || (0xF5EE...0xF60D).contains(cp) {
                // Long shallow edges across the whole cell and the branch nodes' circles, where the two
                // rasterisers' coverage differs most: measured at most 38 of 255 on a pixel, 8.4% of the ink.
                XCTAssertLessThanOrEqual(maxDiff, 40, label)
                XCTAssertLessThanOrEqual(Double(total), 0.1 * Double(max(ink, 1)), label)
            } else if Self.legacyThinLines.contains(cp) {
                // Light lines and circles of the legacy computing symbols, a pixel or two wide, where z2d's 4 × 4
                // samples a pixel and Core Graphics its exact area: measured at most 33 of 255 on a pixel, 11.0% of
                // the ink (U+1FBA3 at 9x17).
                XCTAssertLessThanOrEqual(maxDiff, 36, label)
                XCTAssertLessThanOrEqual(Double(total), 0.12 * Double(max(ink, 1)), label)
            } else if VTSpriteLegacySupplement.antialiased.contains(cp) {
                // The supplement's circle and ellipse pieces and white circle halves: curved lines as wide as the
                // box line thickness, where the rasterisers differ as for the lines above: measured at most 35 of 255
                // on a pixel (U+1CC35 at 18x36+4), 8.6% of the ink (U+1CC3B at 9x17+1).
                XCTAssertLessThanOrEqual(maxDiff, 36, label)
                XCTAssertLessThanOrEqual(Double(total), 0.1 * Double(max(ink, 1)), label)
            } else if Self.antialiased.contains(cp) {
                // Measured: at most 19 of 255 on a pixel, under 7% of the glyph's ink (the legacy computing symbols'
                // mosaics, triangles and fills: at most 17, 5.2%).
                XCTAssertLessThanOrEqual(maxDiff, Self.antialiasedMaxDiff, label)
                XCTAssertLessThanOrEqual(Double(total), 0.08 * Double(max(ink, 1)), label)
            } else {
                XCTAssertEqual(maxDiff, 0, label)
            }
        }
    }

    func testOnlyItsRanges() {
        let m = Self.metrics(9, 15, 2, 1)
        XCTAssertNil(VTSprite.render(0x24FF, metrics: m))
        XCTAssertNil(VTSprite.render(0x25A0, metrics: m))
        XCTAssertNil(VTSprite.render(0x25E1, metrics: m))
        XCTAssertNotNil(VTSprite.render(0x25FF, metrics: m))
        XCTAssertNotNil(VTSprite.render(0x28FF, metrics: m))
        XCTAssertNil(VTSprite.render(0x2900, metrics: m))
        XCTAssertTrue(VTSprite.draws(0x2500))
        XCTAssertTrue(VTSprite.draws(0x259F))
    }

    func testWideCells() throws {
        // Over two cells the canvas is twice as wide; a box line keeps to the first cell, braille spreads.
        let m = Self.metrics(9, 15, 2, 1)
        let line = try XCTUnwrap(VTSprite.render(0x2500, metrics: m, cells: 2))
        XCTAssertEqual([line.width, line.paddingX], [18, 4])
        XCTAssertEqual(line.value(8, 8), 255)
        XCTAssertEqual(line.value(9, 8), 0)
        let dots = try XCTUnwrap(VTSprite.render(0x28FF, metrics: m, cells: 2))
        let one = try XCTUnwrap(VTSprite.render(0x28FF, metrics: m))
        func rightmost(_ c: VTSpriteCanvas) -> Int {
            (0..<c.stride).last { x in (0..<c.rows).contains { c.pixels[$0 * c.stride + x] > 0 } } ?? 0
        }
        XCTAssertGreaterThan(rightmost(dots) - dots.paddingX, rightmost(one) - one.paddingX)
    }

    func testOutOfRangeSizes() {
        // Lines far thicker than the cell fill only the bitmap, quickly.
        var m = Self.metrics(10, 16, 4, 1)
        m.boxThickness = 1_000_000
        let start = Date()
        XCTAssertNotNil(VTSprite.render(0x254B, metrics: m))
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
        // No stroke for a width of 0.
        var canvas = VTSpriteCanvas(width: 4, height: 4, paddingX: 1, paddingY: 1)
        canvas.line(from: .zero, to: CGPoint(x: 4, y: 4), width: 0)
        XCTAssertEqual(canvas.pixels.max(), 0)
        // Absurd widths stay within the canvas's limit, with a quarter of it as padding.
        let wide = VTSprite.render(0x2801, metrics: Self.metrics(3000, 16, 4, 1), cells: .max)
        XCTAssertEqual([wide?.width, wide?.paddingX], [4096, 1024])
        // Negative sizes are empty bitmaps.
        let empty = VTSpriteCanvas(width: -3, height: 5, paddingX: -1, paddingY: 0)
        XCTAssertEqual([empty.stride, empty.rows, empty.pixels.count], [0, 5, 0])
    }

    func testTinyCellsDoNotTrap() {
        // A 1 × 1 cell: dashes fall back to a line, everything stays inside the bitmap.
        let m = Self.metrics(1, 1, 0, 1)
        for cp in Array(UInt32(0x2500)...0x259F) + Array(UInt32(0x2800)...0x28FF) + VTSpriteGeometric.codepoints
            + VTSpriteLegacy.codepoints.sorted() + VTSpriteLegacySupplement.codepoints.sorted() {
            XCTAssertNotNil(VTSprite.render(cp, metrics: m))
        }
    }

    func testLegacyOutOfRangeMetrics() {
        // No thickness (libghostty would divide by it), absurd thicknesses and sizes: no trap, and quickly.
        let start = Date()
        var thin = Self.metrics(9, 15, 2, 1)
        thin.boxThickness = 0
        var thick = Self.metrics(9, 15, 2, 1)
        thick.boxThickness = 1_000_000
        var flat = Self.metrics(1, 1, 0, 1)
        flat.cellWidth = 1_000_000
        flat.cellHeight = 0
        var tall = Self.metrics(1, 1, 0, 1)
        tall.cellHeight = 1_000_000
        tall.cellWidth = 1
        var negative = Self.metrics(9, 15, 2, 1)
        negative.cellWidth = -5
        negative.boxThickness = -1
        for m in [thin, thick, flat, tall, negative] {
            for cp in VTSpriteLegacy.codepoints.sorted() + VTSpriteLegacySupplement.codepoints.sorted() {
                _ = VTSprite.render(cp, metrics: m)
            }
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 20)
        XCTAssertTrue(VTSprite.draws(0x1FB93), "unallocated, drawn empty as libghostty does")
        XCTAssertFalse(VTSprite.draws(0x1FBB0))
        XCTAssertFalse(VTSprite.draws(0x1FBF0))
        XCTAssertFalse(VTSprite.draws(0x1CC1F), "left to the font, as libghostty does")
        XCTAssertFalse(VTSprite.draws(0x1CE50))
        XCTAssertFalse(VTSprite.draws(0x1CEB0))
        XCTAssertTrue(VTSprite.draws(0x1CDE5))
    }
}

/// z2d's path helpers as ported for the powerline outlines.
final class VTSpritePathTests: XCTestCase {
    func testOffsetSquare() {
        // A clockwise square (y down) moved 1 inward, with a closing point equal to the first.
        let square = [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 10, y: 10), CGPoint(x: 0, y: 10),
                      CGPoint(x: 0, y: 0)]
        let inset = VTSpritePath.offset(square, by: -1, closed: true)
        XCTAssertEqual(inset.count, 4)
        XCTAssertTrue(inset.allSatisfy { $0.x.isFinite && $0.y.isFinite })
        XCTAssertEqual(Set(inset.map { "\(Int($0.x.rounded())),\(Int($0.y.rounded()))" }), ["1,1", "9,1", "9,9", "1,9"])
    }

    func testOffsetTinyCorner() {
        // A right angle of 1e-7: still a corner, not parallel segments.
        let corner = VTSpritePath.offset([CGPoint(x: 0, y: 0), CGPoint(x: 1e-7, y: 0), CGPoint(x: 1e-7, y: 1e-7)],
                                         by: -1, closed: false)
        XCTAssertEqual(corner.count, 3)
        XCTAssertEqual(corner[1].y, 1, accuracy: 1e-6)
    }

    func testFlattenQuadratic() {
        let path = CGMutablePath()
        path.move(to: .zero)
        path.addQuadCurve(to: CGPoint(x: 10, y: 0), control: CGPoint(x: 5, y: 10))
        let points = VTSpritePath.flatten(path)
        XCTAssertGreaterThan(points.count, 3)
        XCTAssertEqual(points.map(\.y).max() ?? 0, 5, accuracy: 0.1, "the curve's top, half way to its control")
    }
}
