@testable import CmdsCore
import CoreText
import XCTest

/// Cell metrics as libghostty's `font/Metrics.zig` computes them from a face, and the face read as
/// `font/face/coretext.zig` reads it.
final class VTFontMetricsTests: XCTestCase {
    func testCalcRoundsAndCentres() {
        let face = VTFaceMetrics(pxPerEm: 13, cellWidth: 7.8, ascent: 12.3, descent: -3.1, lineGap: 1.0,
                                 underlinePosition: -1.5, underlineThickness: 0.9,
                                 strikethroughPosition: 4.0, strikethroughThickness: 0.9, capHeight: 9.0)
        let m = VTFontMetrics(face)
        // 7.8 → 8 wide; 12.3 + 3.1 + 1.0 = 16.4 → 16 high (rounded, not ceiled).
        XCTAssertEqual(m.cellWidth, 8)
        XCTAssertEqual(m.cellHeight, 16)
        // Half the gap below: 0.5 + 3.1 = 3.6 above the bottom, moved by half the rounding (+0.2) → 4.
        XCTAssertEqual(m.cellBaseline, 4)
        // 12 from the top to the baseline; 13.5 rounds away from zero.
        XCTAssertEqual(m.underlinePosition, 14)
        XCTAssertEqual(m.underlineThickness, 1)
        XCTAssertEqual(m.strikethroughPosition, 8)
        XCTAssertEqual(m.strikethroughThickness, 1)
        XCTAssertEqual(m.overlineThickness, 1)
        XCTAssertEqual(m.boxThickness, 1)
        XCTAssertEqual(m.cursorHeight, 16)
        XCTAssertEqual(m.faceY, 0.4, accuracy: 1e-9)
        XCTAssertEqual(m.faceHeight, 16.4, accuracy: 1e-9)
        XCTAssertEqual(m.iconHeightSingle, (2 * 9 + 16.4) / 3, accuracy: 1e-9)
    }

    func testEstimatesWhenTheFontGivesNone() {
        let m = VTFontMetrics(VTFaceMetrics(pxPerEm: 10, cellWidth: 10, ascent: 10, descent: -2, lineGap: 0))
        // Cap height 7.5, x height 5.625, underline 0.84375 thick (→ 1) one thickness below the baseline.
        XCTAssertEqual(m.cellHeight, 12)
        XCTAssertEqual(m.cellBaseline, 2)
        XCTAssertEqual(m.underlinePosition, 11)
        XCTAssertEqual(m.underlineThickness, 1)
        // Strikethrough centred on lowercase: (5.625 + 0.84375) / 2 above the baseline.
        XCTAssertEqual(m.strikethroughPosition, 7)
        XCTAssertEqual(m.iconHeightSingle, 9, accuracy: 1e-9)
        // Zero or broken values count as missing.
        let zero = VTFaceMetrics(pxPerEm: 10, cellWidth: 10, ascent: 10, descent: -2, lineGap: 0,
                                 underlineThickness: 0, capHeight: 0)
        XCTAssertEqual(VTFontMetrics(zero), m)
    }

    func testMinimums() {
        let m = VTFontMetrics(VTFaceMetrics(pxPerEm: 1, cellWidth: 0.2, ascent: 0.2, descent: 0, lineGap: 0))
        XCTAssertEqual(m.cellWidth, 1)
        XCTAssertEqual(m.cellHeight, 1)
        XCTAssertEqual(m.cursorHeight, 1)
        XCTAssertEqual(m.faceWidth, 1)
        XCTAssertEqual(m.faceHeight, 1)
    }

    /// The cell libghostty made for fonts every Mac has (VTFixtures/cell-sizes.json, read from a DEBUG build by
    /// scripts/vt/read-libghostty-cell-sizes.py).
    func testCellSizeMatchesLibghostty() throws {
        struct Case: Decodable { var family: String; var points: Double; var scale: Double; var cell: [Int] }
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("VTFixtures/cell-sizes.json")
        let cases = try JSONDecoder().decode([Case].self, from: Data(contentsOf: url))
        var compared = 0
        for c in cases {
            let descriptor = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: c.family] as CFDictionary)
            let font = CTFontCreateWithFontDescriptor(descriptor, 12, nil)
            guard (CTFontCopyFamilyName(font) as String) == c.family else { continue } // not installed here
            let m = VTFontMetrics(family: c.family, points: c.points, scale: c.scale)
            XCTAssertEqual([m.cellWidth, m.cellHeight], c.cell, "\(c.family) \(c.points) pt at \(c.scale)x")
            compared += 1
        }
        XCTAssertEqual(compared, cases.count, "every case's font is on every Mac")
    }

    func testValuesThatAreNotFinite() {
        // A broken face gives the minimums or the estimates instead of trapping.
        let nan = VTFontMetrics(VTFaceMetrics(pxPerEm: .nan, cellWidth: .nan, ascent: .infinity, descent: -4, lineGap: .nan,
                                              underlinePosition: .nan, underlineThickness: .infinity,
                                              strikethroughPosition: -.infinity, strikethroughThickness: .nan))
        XCTAssertEqual(nan.cellWidth, 1)
        XCTAssertEqual(nan.cellHeight, 4)
        XCTAssertEqual(nan.underlineThickness, 1)
        XCTAssertTrue(nan.faceY.isFinite)
        let huge = VTFontMetrics(VTFaceMetrics(pxPerEm: 1e20, cellWidth: 1e20, ascent: 1e20, descent: 0, lineGap: 0))
        XCTAssertEqual(huge.cellWidth, 1_048_576)
    }

    func testOS2Versions() {
        func table(version: UInt16, size: Int, typo: Bool = false) -> [UInt8] {
            var data = [UInt8](repeating: 0, count: size)
            data[0] = UInt8(version >> 8); data[1] = UInt8(version & 0xFF)
            if typo { data[63] = 1 << 7 }
            if size >= 90 { data[86] = 0x01; data[87] = 0x00; data[88] = 0x02; data[89] = 0x00 } // x 256, cap 512
            return data
        }
        XCTAssertNil(VTFaceMetrics.OS2(table(version: 0, size: 77)), "shorter than version 0's table")
        XCTAssertNotNil(VTFaceMetrics.OS2(table(version: 0, size: 78)))
        XCTAssertNil(VTFaceMetrics.OS2(table(version: 1, size: 85)))
        XCTAssertNil(VTFaceMetrics.OS2(table(version: 2, size: 95)))
        XCTAssertNil(VTFaceMetrics.OS2(table(version: 5, size: 99)))
        XCTAssertNil(VTFaceMetrics.OS2(table(version: 6, size: 120)), "a version libghostty does not know")
        // Cap and x height only from version 2.
        XCTAssertNil(VTFaceMetrics.OS2(table(version: 1, size: 96))?.capHeight)
        let v4 = VTFaceMetrics.OS2(table(version: 4, size: 96, typo: true))
        XCTAssertEqual(v4?.xHeight, 256)
        XCTAssertEqual(v4?.capHeight, 512)
        XCTAssertEqual(v4?.useTypoMetrics, true)
    }

    func testMenlo() throws {
        // Menlo ships with macOS; a monospaced face: the cell is its advance, rounded.
        let font = CTFontCreateWithName("Menlo-Regular" as CFString, 26, nil)
        try XCTSkipUnless((CTFontCopyPostScriptName(font) as String) == "Menlo-Regular", "Menlo not installed")
        let face = VTFaceMetrics(font: font)
        var characters: [UniChar] = [UniChar(UInt8(ascii: "M"))]
        var glyph: [CGGlyph] = [0]
        XCTAssertTrue(CTFontGetGlyphsForCharacters(font, &characters, &glyph, 1))
        let advance = CTFontGetAdvancesForGlyphs(font, .horizontal, glyph, nil, 1)
        XCTAssertEqual(face.cellWidth, advance, accuracy: 1e-9)
        XCTAssertEqual(face.pxPerEm, 26)
        XCTAssertGreaterThan(face.ascent, 0)
        XCTAssertLessThan(face.descent, 0)
        XCTAssertNotNil(face.underlineThickness)
        let m = VTFontMetrics(face)
        XCTAssertEqual(m.cellWidth, Int(advance.rounded()))
        XCTAssertEqual(m, VTFontMetrics(family: "Menlo", points: 13, scale: 2))
        XCTAssertTrue(m.underlinePosition > m.cellHeight - m.cellBaseline, "below the baseline")
        XCTAssertTrue(m.strikethroughPosition < m.cellHeight - m.cellBaseline, "above the baseline")
    }
}
