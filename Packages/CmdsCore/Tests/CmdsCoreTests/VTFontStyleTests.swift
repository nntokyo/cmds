@testable import CmdsCore
import CoreText
import XCTest

/// Bold and italic faces as `SharedGridSet.collection` finds them and `Collection.completeStyles` makes them.
final class VTFontStyleTests: XCTestCase {
    private func resolver(_ family: String) throws -> VTFontResolver {
        VTFontResolver(families: VTFontFamilies(family), points: 13, scale: 2)
    }

    private func name(_ r: VTFontResolver, _ codepoint: UInt32, _ style: VTFontStyle) throws -> String {
        let found = try XCTUnwrap(r.resolve(codepoint, style: style))
        return CTFontCopyPostScriptName(r.faces[found.faceIndex].font) as String
    }

    func testAFamilyWithEveryStyle() throws {
        let r = try resolver("Menlo")
        XCTAssertEqual(try name(r, 0x41, .regular), "Menlo-Regular")
        XCTAssertEqual(r.faces.count, 2, "with the emoji face; other styles are looked for when needed")
        XCTAssertEqual(try name(r, 0x41, .bold), "Menlo-Bold")
        XCTAssertEqual(try name(r, 0x41, .italic), "Menlo-Italic")
        XCTAssertEqual(try name(r, 0x41, .boldItalic), "Menlo-BoldItalic")
        XCTAssertEqual(r.faces.count, 5)
        XCTAssertTrue(r.faces.allSatisfy { $0.syntheticBold == nil })
        XCTAssertEqual(r.faces.map(\.isFallback), [false, true, false, false, false])
        XCTAssertTrue(r.faces.allSatisfy { CTFontGetSize($0.font) == 26 })
    }

    func testAFamilyWithoutOthersGetsThemMade() throws {
        let r = try resolver("Monaco")
        let regular = r.faces[0].font
        for style in [VTFontStyle.bold, .italic, .boldItalic] {
            let found = try XCTUnwrap(r.resolve(0x41, style: style))
            let face = r.faces[found.faceIndex]
            XCTAssertEqual(CTFontCopyFamilyName(face.font) as String, "Monaco")
            XCTAssertEqual(CTFontGetSize(face.font), CTFontGetSize(regular))
            XCTAssertEqual(face.syntheticBold, style == .italic ? nil : 1, "13 pt / 14, at least a pixel")
            XCTAssertEqual(CTFontGetMatrix(face.font).c, style == .bold ? 0 : 0.267949, accuracy: 1e-6)
        }
    }

    func testBoldItalicIsMadeFromARealBold() throws {
        // PT Mono has a bold face but no italic one.
        let r = try resolver("PT Mono")
        try XCTSkipUnless(try name(r, 0x41, .bold) == "PTMono-Bold", "PT Mono Bold not installed")
        let found = try XCTUnwrap(r.resolve(0x41, style: .boldItalic)), face = r.faces[found.faceIndex]
        XCTAssertEqual(CTFontCopyPostScriptName(face.font) as String, "PTMono-Bold")
        XCTAssertNil(face.syntheticBold)
        XCTAssertEqual(CTFontGetMatrix(face.font).c, 0.267949, accuracy: 1e-6)
    }

    func testTheStrokeWidensWithTheSize() throws {
        let r = VTFontResolver(families: VTFontFamilies("Monaco"), points: 28, scale: 1)
        let found = try XCTUnwrap(r.resolve(0x41, style: .bold))
        XCTAssertEqual(try XCTUnwrap(r.faces[found.faceIndex].syntheticBold), 2, accuracy: 1e-9)
    }

    /// A character the family lacks comes from the same regular fallback in every style.
    func testFallbackIsTheRegularOne() throws {
        let r = try resolver("Menlo")
        _ = r.resolve(0x41, style: .bold)
        let smile = try XCTUnwrap(r.resolve(0x1F600)).faceIndex, kanji = try XCTUnwrap(r.resolve(0x6C34)).faceIndex
        XCTAssertTrue(r.faces[smile].isFallback && r.faces[kanji].isFallback)
        for style in VTFontStyle.allCases {
            XCTAssertEqual(r.resolve(0x1F600, style: style)?.faceIndex, smile)
            XCTAssertEqual(r.resolve(0x6C34, style: style)?.faceIndex, kanji)
        }
    }

    /// A character only the style's face has is not drawn with it in the regular style.
    func testAStyledFaceIsNotUsedForRegularText() throws {
        // Monaco with Menlo's bold: a character Menlo Bold has and Monaco and the emoji font lack.
        let monaco = CTFontCreateWithName("Monaco" as CFString, 26, nil)
        let bold = CTFontCreateWithName("Menlo-Bold" as CFString, 26, nil)
        let r = VTFontResolver(primary: monaco, points: 13, family: "Menlo")
        r.discover = { _, _, _ in [] }
        let only = try XCTUnwrap((UInt32(0x2100)...0x2BFF).first { codepoint in
            VTFontResolver.glyph(bold, codepoint) != nil
                && r.faces.allSatisfy { VTFontResolver.glyph($0.font, codepoint) == nil }
        })
        XCTAssertEqual(try name(r, only, .bold), "Menlo-Bold")
        XCTAssertNil(r.resolve(only))
    }

    /// Several families are asked in their order, each style has its own, and those not installed are passed over.
    func testFamilies() throws {
        var families = VTFontFamilies()
        families.regular = ["No Such Family 1047", "Monaco", "Hiragino Sans"]
        families.bold = ["No Such Family 1047", "Courier New"]
        families.italic = ["No Such Family 1047"]
        let r = VTFontResolver(families: families, points: 13, scale: 2)
        XCTAssertEqual(try name(r, 0x41, .regular), "Monaco")
        let kanji = try XCTUnwrap(r.resolve(0x6C34)), face = r.faces[kanji.faceIndex]
        XCTAssertEqual(CTFontCopyFamilyName(face.font) as String, "Hiragino Sans")
        XCTAssertFalse(face.isFallback)
        XCTAssertEqual(CTFontGetSize(face.font), 26, "as large as asked")
        XCTAssertEqual(try name(r, 0x41, .bold), "CourierNewPS-BoldMT")
        // None for italic: made from the regular one; bold italic from the real bold.
        let italic = try XCTUnwrap(r.resolve(0x41, style: .italic)), both = try XCTUnwrap(r.resolve(0x41, style: .boldItalic))
        XCTAssertEqual(CTFontCopyFamilyName(r.faces[italic.faceIndex].font) as String, "Monaco")
        XCTAssertEqual(CTFontCopyPostScriptName(r.faces[both.faceIndex].font) as String, "CourierNewPS-BoldMT")
        XCTAssertEqual(CTFontGetMatrix(r.faces[both.faceIndex].font).c, 0.267949, accuracy: 1e-6)
        // The first one installed makes the cells.
        XCTAssertEqual(VTFontMetrics(families: families, points: 13, scale: 2),
                       VTFontMetrics(families: VTFontFamilies("Monaco"), points: 13, scale: 2))
        // An emoji font first is not what the other styles are made of.
        families.regular = ["Apple Color Emoji", "Monaco"]
        families.bold = []
        let emoji = VTFontResolver(families: families, points: 13, scale: 2)
        let bold = try XCTUnwrap(emoji.resolve(0x41, style: .bold))
        XCTAssertEqual(CTFontCopyFamilyName(emoji.faces[bold.faceIndex].font) as String, "Monaco")
        XCTAssertNotNil(emoji.faces[bold.faceIndex].syntheticBold)
    }

    func testMetricsAreOfTheFaceDrawn() throws {
        for family in ["Menlo", "Monaco", "PT Mono", "Courier New"] {
            let r = try resolver(family)
            XCTAssertEqual(VTFontMetrics(families: VTFontFamilies(family), points: 13, scale: 2),
                           VTFontMetrics(VTFaceMetrics(font: r.faces[0].font)), family)
        }
    }

    func testUnknownFamily() {
        // Without the built-in fonts too: Menlo, for the cells as well.
        for family in ["No Such Family 1047", "", nil] {
            let r = VTFontResolver(families: VTFontFamilies(family), points: 13, scale: 2)
            XCTAssertEqual(CTFontCopyPostScriptName(r.faces[0].font) as String, "Menlo-Regular")
            XCTAssertEqual(r.resolve(0x41, style: .bold).map {
                CTFontCopyPostScriptName(r.faces[$0.faceIndex].font) as String
            }, "Menlo-Bold")
            XCTAssertEqual(VTFontMetrics(families: VTFontFamilies(family), points: 13, scale: 2),
                           VTFontMetrics(families: VTFontFamilies("Menlo"), points: 13, scale: 2))
        }
    }

    func testDrawnBoldAndItalic() throws {
        let r = try resolver("Monaco")
        let cache = VTGlyphCache(resolver: r, metrics: VTFontMetrics(VTFaceMetrics(font: r.faces[0].font)))
        func ink(_ glyph: VTGlyph) -> Int {
            (0..<glyph.region.height).reduce(0) { sum, row in
                let start = (glyph.region.y + row) * cache.grayscale.size + glyph.region.x
                return sum + cache.grayscale.data[start..<start + glyph.region.width].reduce(0) { $0 + Int($1) }
            }
        }
        let regular = try XCTUnwrap(cache.glyph(for: 0x6C)), bold = try XCTUnwrap(cache.glyph(for: 0x6C, style: .bold))
        let italic = try XCTUnwrap(cache.glyph(for: 0x6C, style: .italic))
        XCTAssertGreaterThan(Double(ink(bold)), Double(ink(regular)) * 1.2)
        XCTAssertGreaterThan(italic.region.width, regular.region.width)
        XCTAssertEqual(Double(ink(italic)), Double(ink(regular)), accuracy: Double(ink(regular)) * 0.1)
        for style in VTFontStyle.allCases {
            XCTAssertEqual(cache.glyph(for: 0x20, style: style)?.isEmpty, true, "a space in \(style)")
        }
        // A sprite is the same in every style.
        XCTAssertEqual(cache.glyph(for: 0x2500, style: .bold), cache.glyph(for: 0x2500))
    }
}
