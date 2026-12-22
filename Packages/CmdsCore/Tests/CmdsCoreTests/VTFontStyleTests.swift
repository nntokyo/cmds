@testable import CmdsCore
import CoreText
import XCTest

/// Bold and italic faces as `SharedGridSet.collection` finds them and `Collection.completeStyles` makes them.
final class VTFontStyleTests: XCTestCase {
    private func resolver(_ family: String) throws -> VTFontResolver {
        try XCTUnwrap(VTFontResolver(family: family, points: 13, scale: 2), "\(family) comes with macOS")
    }

    private func name(_ r: VTFontResolver, _ codepoint: UInt32, _ style: VTFontStyle) throws -> String {
        let found = try XCTUnwrap(r.resolve(codepoint, style: style))
        return CTFontCopyPostScriptName(r.faces[found.faceIndex].font) as String
    }

    func testAFamilyWithEveryStyle() throws {
        let r = try resolver("Menlo")
        XCTAssertEqual(try name(r, 0x41, .regular), "Menlo-Regular")
        XCTAssertEqual(r.faces.count, 1, "other styles are looked for when needed")
        XCTAssertEqual(try name(r, 0x41, .bold), "Menlo-Bold")
        XCTAssertEqual(try name(r, 0x41, .italic), "Menlo-Italic")
        XCTAssertEqual(try name(r, 0x41, .boldItalic), "Menlo-BoldItalic")
        XCTAssertEqual(r.faces.count, 4)
        XCTAssertTrue(r.faces.allSatisfy { $0.syntheticBold == nil && !$0.isFallback })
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
        // Andale Mono has only a regular face; PT Mono a bold one but no italic.
        let r = try resolver("PT Mono")
        try XCTSkipUnless(try name(r, 0x41, .bold) == "PTMono-Bold", "PT Mono Bold not installed")
        let found = try XCTUnwrap(r.resolve(0x41, style: .boldItalic)), face = r.faces[found.faceIndex]
        XCTAssertEqual(CTFontCopyPostScriptName(face.font) as String, "PTMono-Bold")
        XCTAssertNil(face.syntheticBold)
        XCTAssertEqual(CTFontGetMatrix(face.font).c, 0.267949, accuracy: 1e-6)
    }

    func testTheStrokeWidensWithTheSize() throws {
        let r = try XCTUnwrap(VTFontResolver(family: "Monaco", points: 28, scale: 1))
        let found = try XCTUnwrap(r.resolve(0x41, style: .bold))
        XCTAssertEqual(try XCTUnwrap(r.faces[found.faceIndex].syntheticBold), 2, accuracy: 1e-9)
    }

    /// A character the family lacks comes from the same regular fallback in every style, and the family's bold face
    /// is never taken for a regular character.
    func testFallbackIsTheRegularOne() throws {
        let r = try resolver("Menlo")
        _ = r.resolve(0x41, style: .bold)
        let smile = r.resolve(0x1F600)?.faceIndex, kanji = r.resolve(0x6C34)?.faceIndex
        for style in VTFontStyle.allCases {
            XCTAssertEqual(r.resolve(0x1F600, style: style)?.faceIndex, smile)
            XCTAssertEqual(r.resolve(0x6C34, style: style)?.faceIndex, kanji)
        }
        XCTAssertEqual(r.resolve(0x42)?.faceIndex, 0)
    }

    func testUnknownFamily() {
        XCTAssertNil(VTFontResolver(family: "No Such Family 1047", points: 13, scale: 2))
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
        // A sprite is the same in every style.
        XCTAssertEqual(cache.glyph(for: 0x2500, style: .bold), cache.glyph(for: 0x2500))
    }
}
