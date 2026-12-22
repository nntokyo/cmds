@testable import CmdsCore
import XCTest

/// `font/Atlas.zig`'s tests, and the packing checked on many sizes.
final class VTGlyphAtlasTests: XCTestCase {
    func testExactFit() {
        var atlas = VTGlyphAtlas(size: 34, format: .grayscale) // 1 px border on each side
        XCTAssertNotNil(atlas.reserve(width: 32, height: 32))
        XCTAssertEqual(atlas.modified, 0)
        XCTAssertNil(atlas.reserve(width: 1, height: 1))
    }

    func testDoesNotFitOverTheBorder() {
        var atlas = VTGlyphAtlas(size: 32, format: .grayscale)
        XCTAssertNil(atlas.reserve(width: 32, height: 32))
    }

    func testFitsMultiple() {
        var atlas = VTGlyphAtlas(size: 32, format: .grayscale)
        XCTAssertNotNil(atlas.reserve(width: 15, height: 30))
        XCTAssertNotNil(atlas.reserve(width: 15, height: 30))
        XCTAssertNil(atlas.reserve(width: 1, height: 1))
    }

    func testWritingData() throws {
        var atlas = VTGlyphAtlas(size: 32, format: .grayscale)
        let region = try XCTUnwrap(atlas.reserve(width: 2, height: 2))
        atlas.set(region, from: [1, 2, 3, 4], sourceWidth: 2)
        XCTAssertEqual(atlas.modified, 1)
        XCTAssertEqual([33, 34, 65, 66].map { atlas.data[$0] }, [1, 2, 3, 4])
    }

    func testWritingFromALargerSource() throws {
        var atlas = VTGlyphAtlas(size: 32, format: .grayscale)
        let region = try XCTUnwrap(atlas.reserve(width: 2, height: 2))
        atlas.set(region, from: [8, 8, 8, 8, 8,
                                 8, 8, 1, 2, 8,
                                 8, 8, 3, 4, 8,
                                 8, 8, 8, 8, 8], sourceWidth: 5, sourceX: 2, sourceY: 1)
        XCTAssertEqual([33, 34, 65, 66].map { atlas.data[$0] }, [1, 2, 3, 4])
        XCTAssertFalse(atlas.data.contains(8))
    }

    func testASourceTooSmallWritesNothing() throws {
        var atlas = VTGlyphAtlas(size: 32, format: .grayscale)
        let region = try XCTUnwrap(atlas.reserve(width: 2, height: 2))
        atlas.set(region, from: [1, 2, 3], sourceWidth: 2)
        atlas.set(region, from: [1, 2, 3, 4], sourceWidth: 1)
        atlas.set(region, from: [1, 2, 3, 4], sourceWidth: 2, sourceY: .max)
        atlas.set(region, from: [1, 2, 3, 4], sourceWidth: 2, sourceX: .max)
        atlas.set(.init(x: .max, y: 1, width: 2, height: 2), from: [1, 2, 3, 4], sourceWidth: 2)
        XCTAssertEqual(atlas.modified, 0)
        XCTAssertFalse(atlas.data.contains { $0 != 0 })
    }

    func testGrow() throws {
        for format in [VTGlyphAtlas.Format.grayscale, .bgra] {
            var atlas = VTGlyphAtlas(size: 4, format: format)
            let depth = format.depth
            let region = try XCTUnwrap(atlas.reserve(width: 2, height: 2))
            XCTAssertNil(atlas.reserve(width: 1, height: 1))
            let bytes = (0..<4 * depth).map { UInt8($0 + 1) }
            atlas.set(region, from: bytes, sourceWidth: 2)
            atlas.grow(to: 5)
            XCTAssertEqual(atlas.resized, 1)
            XCTAssertEqual(atlas.modified, 2)
            // Where they were, at the new row length; the border still empty.
            let first = (5 + 1) * depth, second = (2 * 5 + 1) * depth
            XCTAssertEqual(Array(atlas.data[first..<first + 2 * depth]), Array(bytes[0..<2 * depth]))
            XCTAssertEqual(Array(atlas.data[second..<second + 2 * depth]), Array(bytes[(2 * depth)...]))
            XCTAssertEqual(atlas.data[first + 2 * depth], 0)
            // The new blocks around the edges.
            XCTAssertNotNil(atlas.reserve(width: 1, height: 3))
            XCTAssertNotNil(atlas.reserve(width: 2, height: 1))
            XCTAssertNil(atlas.reserve(width: 1, height: 1))
        }
    }

    func testHugeSizesAreRefusedAndTheSizeIsLimited() {
        var atlas = VTGlyphAtlas(size: 32, format: .grayscale)
        XCTAssertNil(atlas.reserve(width: .max, height: 1))
        XCTAssertNil(atlas.reserve(width: 1, height: .max))
        atlas.grow(to: .max)
        XCTAssertEqual(atlas.size, VTGlyphAtlas.maximumSize)
        XCTAssertEqual(VTGlyphAtlas(size: .max, format: .grayscale).size, VTGlyphAtlas.maximumSize)
    }

    func testClearMakesRoomAgain() throws {
        var atlas = VTGlyphAtlas(size: 10, format: .grayscale)
        let region = try XCTUnwrap(atlas.reserve(width: 8, height: 8))
        atlas.set(region, from: [UInt8](repeating: 9, count: 64), sourceWidth: 8)
        XCTAssertNil(atlas.reserve(width: 8, height: 8))
        atlas.clear()
        XCTAssertFalse(atlas.data.contains(9))
        XCTAssertNotNil(atlas.reserve(width: 8, height: 8))
    }

    func testAnEmptySizeTakesNoRoom() {
        var atlas = VTGlyphAtlas(size: 4, format: .grayscale)
        XCTAssertEqual(atlas.reserve(width: 0, height: 0), .init(x: 0, y: 0, width: 0, height: 0))
        XCTAssertEqual(atlas.reserve(width: 0, height: 5), .init(x: 0, y: 0, width: 0, height: 5))
        XCTAssertNotNil(atlas.reserve(width: 2, height: 2))
    }

    /// Many glyph-like sizes, growing when full: no two regions share a pixel and none touches the border.
    func testRegionsNeverOverlap() throws {
        var atlas = VTGlyphAtlas(size: 64, format: .grayscale)
        var seed: UInt64 = 42
        func random(_ range: ClosedRange<Int>) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return range.lowerBound + Int(seed >> 33) % range.count
        }
        var regions: [VTGlyphAtlas.Region] = []
        for _ in 0..<800 {
            let width = random(1...24), height = random(1...30)
            var region = atlas.reserve(width: width, height: height)
            while region == nil {
                atlas.grow(to: atlas.size * 2)
                region = atlas.reserve(width: width, height: height)
            }
            regions.append(try XCTUnwrap(region))
        }
        var used = [Bool](repeating: false, count: atlas.size * atlas.size)
        for r in regions {
            XCTAssertGreaterThanOrEqual(min(r.x, r.y), 1)
            XCTAssertLessThanOrEqual(max(r.x + r.width, r.y + r.height), atlas.size - 1)
            for y in r.y..<r.y + r.height {
                for x in r.x..<r.x + r.width {
                    if used[y * atlas.size + x] { return XCTFail("shared pixel at \(x), \(y)") }
                    used[y * atlas.size + x] = true
                }
            }
        }
    }
}
