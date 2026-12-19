@testable import CmdsCore
import CoreGraphics
import ImageIO
import XCTest

/// The sprite glyphs against libghostty's own reference images (`font/sprite/testdata`, copied to
/// VTFixtures/sprites): each image is a 16 × 16 grid of the cells of U+2500–25FF with their padding, drawn by
/// `Face.zig`'s `testDrawRanges` at four sizes (even and odd cells and line thicknesses).
final class VTSpriteTests: XCTestCase {
    /// (cell width, ascent, descent, thickness) as `testDrawRanges` is called.
    static let sizes = [(18, 30, 6, 4), (12, 20, 4, 3), (11, 19, 2, 2), (9, 15, 2, 1)]

    /// Drawn with antialiasing (z2d there, Core Graphics here): compared with a tolerance.
    static let antialiased: Set<UInt32> = [0x256D, 0x256E, 0x256F, 0x2570, 0x2571, 0x2572, 0x2573]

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

    func testBoxDrawingAndBlocksMatchLibghostty() throws {
        for (width, ascent, descent, thickness) in Self.sizes {
            let m = Self.metrics(width, ascent, descent, thickness)
            let height = ascent + descent
            XCTAssertEqual([m.cellWidth, m.cellHeight, m.boxThickness], [width, height, thickness])
            let ref = try Self.reference("U+2500...U+25FF-\(width)x\(height)+\(thickness).png")
            let strideX = width + 2 * (width / 4), strideY = height + 2 * (height / 4)
            XCTAssertEqual([ref.width, ref.height], [strideX * 16, strideY * 16])
            for cp in UInt32(0x2500)...0x259F {
                let canvas = try XCTUnwrap(VTSprite.render(cp, metrics: m))
                XCTAssertEqual([canvas.stride, canvas.rows], [strideX, strideY])
                let ox = strideX * Int((cp - 0x2500) % 16), oy = strideY * Int((cp - 0x2500) / 16)
                var maxDiff = 0, total = 0
                for y in 0..<strideY {
                    for x in 0..<strideX {
                        let diff = abs(Int(canvas.pixels[y * strideX + x]) - Int(ref.pixels[(oy + y) * ref.width + ox + x]))
                        maxDiff = max(maxDiff, diff)
                        total += diff
                    }
                }
                let label = String(format: "U+%04X at %dx%d+%d", cp, width, height, thickness)
                if Self.antialiased.contains(cp) {
                    // Measured: at most 32 of 255 on a pixel (the 1-pixel arcs), under 7% of the glyph's ink.
                    let ink = canvas.pixels.reduce(0) { $0 + Int($1) }
                    XCTAssertLessThanOrEqual(maxDiff, 40, label)
                    XCTAssertLessThanOrEqual(Double(total), 0.08 * Double(max(ink, 1)), label)
                } else {
                    XCTAssertEqual(maxDiff, 0, label)
                }
            }
        }
    }

    func testOnlyItsRanges() {
        let m = Self.metrics(9, 15, 2, 1)
        XCTAssertNil(VTSprite.render(0x24FF, metrics: m))
        XCTAssertNil(VTSprite.render(0x25A0, metrics: m))
        XCTAssertTrue(VTSprite.draws(0x2500))
        XCTAssertTrue(VTSprite.draws(0x259F))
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
        // Negative sizes are empty bitmaps.
        let empty = VTSpriteCanvas(width: -3, height: 5, paddingX: -1, paddingY: 0)
        XCTAssertEqual([empty.stride, empty.rows, empty.pixels.count], [0, 5, 0])
    }

    func testTinyCellsDoNotTrap() {
        // A 1 × 1 cell: dashes fall back to a line, everything stays inside the bitmap.
        let m = Self.metrics(1, 1, 0, 1)
        for cp in UInt32(0x2500)...0x259F { XCTAssertNotNil(VTSprite.render(cp, metrics: m)) }
    }
}
