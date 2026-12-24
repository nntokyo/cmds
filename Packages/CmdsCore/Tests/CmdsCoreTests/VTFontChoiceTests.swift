@testable import CmdsCore
import CoreText
import XCTest

/// `font-style`, `font-variation` and `font-codepoint-map`.
final class VTFontChoiceTests: XCTestCase {
    private func fonts(_ lines: String...) -> VTFontFamilies {
        VTUserConfig(VTConfigFile.entries(Array(lines.joined(separator: "\n").utf8))).fonts.completed
    }

    private func requireFont(_ name: String) throws {
        let font = CTFontCreateWithName(name as CFString, 26, nil)
        try XCTSkipUnless((CTFontCopyPostScriptName(font) as String) == name, "\(name) not installed")
    }

    private func resolver(_ families: VTFontFamilies) -> VTFontResolver {
        VTFontResolver(families: families, points: 13, scale: 2, builtIn: .inRepository)
    }

    private func name(_ character: Unicode.Scalar, _ style: VTFontStyle = .regular, in resolver: VTFontResolver) -> String? {
        resolver.resolve(character.value, style: style).map { CTFontCopyPostScriptName(resolver.faces[$0.faceIndex].font) as String }
    }

    // MARK: Config

    func testStyleKeys() {
        let keys: [(String, VTFontStyle)] = [("", .regular), ("-bold", .bold), ("-italic", .italic), ("-bold-italic", .boldItalic)]
        for (key, style) in keys {
            XCTAssertEqual(fonts("font-style\(key) = Heavy").choices[style], .init(name: "Heavy"))
            XCTAssertEqual(fonts("font-style\(key) = Heavy", "font-style\(key) = false").choices[style], .init(isOff: true))
            for reset in ["default", ""] {
                XCTAssertEqual(fonts("font-style\(key) = Heavy", "font-style\(key) = \(reset)").choices[style], .init())
                XCTAssertEqual(fonts("font-style\(key) = false", "font-style\(key) = \(reset)").choices[style], .init())
            }
            XCTAssertEqual(fonts("font-variation\(key) = wght=650", "font-variation\(key) = slnt = -7.5").choices[style]?.variations,
                           [.init(axis: 2_003_265_652, value: 650), .init(axis: 0x736C_6E74, value: -7.5)])
            XCTAssertEqual(fonts("font-variation\(key) = wght=650", "font-variation\(key) =").choices[style]?.variations, [])
        }
        // Ghostty takes "nan" and "inf"; they set nothing sensible.
        for wrong in ["wght", "wgh=1", "weight=1", "wght=", "wght=bold", "wght=nan", "wght=inf", "太い=1"] {
            XCTAssertEqual(fonts("font-variation = \(wrong)").choices[.regular]?.variations ?? [], [], wrong)
        }
    }

    /// `RepeatableCodepointMap`'s tests.
    func testReplacementKey() {
        func check(_ value: String, _ ranges: [ClosedRange<UInt32>], line: UInt = #line) {
            XCTAssertEqual(VTFontReplacement.parse(value), ranges.map { .init(characters: $0, family: "Comic Sans") }, value, line: line)
        }
        check("U+ABCD=Comic Sans", [0xABCD...0xABCD])
        check(" U+0001 - U+0005 = Comic Sans ", [1...5])
        check("U+0001-U+0005, U+0006-U+0009=Comic Sans", [1...5, 6...9])
        check("U+1,U+2-U+3,U+1f600=Comic Sans", [1...1, 2...3, 0x1F600...0x1F600])
        check("U+1-U+2,=Comic Sans", [1...2])
        check("U+1\t-\tU+2\t,\tU+1FFFFF=Comic Sans", [1...2, 0x1F_FFFF...0x1F_FFFF])
        // What comes before the mistake counts.
        check("U+1,U+5-U+4=Comic Sans", [1...1])
        check("U+1,X=Comic Sans", [1...1])
        for wrong in ["U+1,=Comic Sans", "U+=Comic Sans", "1=Comic Sans", "U+1-2=Comic Sans", "U+1 U+2=Comic Sans", "U+1-=Comic Sans", "=Comic Sans",
                      "U+200000=Comic Sans", "U+99999999999=Comic Sans", "U+1", ""] { check(wrong, []) }
        XCTAssertEqual(fonts("font-codepoint-map = U+1=A", "font-codepoint-map = U+2=B").replacements.map(\.family), ["A", "B"])
        XCTAssertEqual(fonts("font-codepoint-map = U+1=A", "font-codepoint-map =").replacements, [])
    }

    // MARK: Faces

    func testNamedStyles() throws {
        try requireFont("AvenirNext-Heavy")
        let r = resolver(fonts("font-family = Avenir Next", "font-style = Medium", "font-style-bold = heavy",
                               "font-style-italic = Regular", "font-style-bold-italic = Demi Bold Italic"))
        XCTAssertEqual(name("A", in: r), "AvenirNext-Medium")
        XCTAssertEqual(name("A", .bold, in: r), "AvenirNext-Heavy", "in any case")
        XCTAssertEqual(name("A", .italic, in: r), "AvenirNext-Regular", "not an italic one")
        XCTAssertEqual(name("A", .boldItalic, in: r), "AvenirNext-DemiBoldItalic")
    }

    func testAStyleThatIsOff() throws {
        try requireFont("Menlo-Bold")
        let r = resolver(fonts("font-family = Menlo", "font-style = false", "font-style-bold = false"))
        XCTAssertEqual(name("A", in: r), "Menlo-Regular", "the regular style cannot be off")
        XCTAssertEqual(name("A", .bold, in: r), "Menlo-Regular")
        XCTAssertEqual(name("A", .italic, in: r), "Menlo-Italic")
        XCTAssertEqual(name("A", .boldItalic, in: r), "Menlo-BoldItalic")
        // Without a family too.
        let builtIn = resolver(fonts("font-style-bold = false"))
        XCTAssertEqual(name("A", .bold, in: builtIn), name("A", in: builtIn))
        XCTAssertNotEqual(name("A", .bold, in: resolver(fonts())), name("A", in: builtIn))
    }

    func testVariations() throws {
        try requireFont("Skia-Regular")
        func weight(_ r: VTFontResolver, _ style: VTFontStyle) -> Double? {
            guard let found = r.resolve(0x41, style: style) else { return nil }
            return (CTFontCopyVariation(r.faces[found.faceIndex].font) as? [NSNumber: NSNumber])?[0x7767_6874]?.doubleValue
        }
        let r = resolver(fonts("font-family = Skia", "font-variation = wght=2", "font-variation-bold = wght=3"))
        XCTAssertEqual(try XCTUnwrap(weight(r, .regular)), 2, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(weight(r, .bold)), 3, accuracy: 0.01)
        XCTAssertEqual(CTFontGetSize(r.faces[0].font), 26)
        // Skia has no italic face: with axes set it is the regular one with these, not one made slanted.
        let italic = resolver(fonts("font-family = Skia", "font-variation-italic = wght=2", "font-variation-italic = wdth=1.2"))
        // First, as it adds the face.
        let index = try XCTUnwrap(italic.resolve(0x41, style: .italic)).faceIndex
        let face = italic.faces[index].font
        XCTAssertEqual(CTFontGetMatrix(face).c, 0)
        let axes = try XCTUnwrap(CTFontCopyVariation(face) as? [NSNumber: NSNumber])
        XCTAssertEqual(try XCTUnwrap(axes[0x7767_6874]).doubleValue, 2, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(axes[0x7764_7468]).doubleValue, 1.2, accuracy: 0.01)
        // The cells are the varied face's.
        let wide = fonts("font-family = Skia", "font-variation = wdth=1.3")
        XCTAssertGreaterThan(VTFontMetrics(families: wide, points: 13, scale: 2).faceWidth,
                             VTFontMetrics(families: fonts("font-family = Skia"), points: 13, scale: 2).faceWidth)
    }

    // MARK: Replacements

    func testReplacements() throws {
        try requireFont("Menlo-Regular")
        try requireFont("Courier")
        try requireFont("Monaco")
        let r = resolver(fonts("font-family = Menlo", "font-codepoint-map = U+41-U+43=Monaco", "font-codepoint-map = U+42=Courier",
                               "font-codepoint-map = U+44=Monaco", "font-codepoint-map = U+44=No Such Family",
                               "font-codepoint-map = U+65E5=Courier"))
        XCTAssertEqual(name("A", in: r), "Monaco")
        XCTAssertEqual(name("A", .bold, in: r), "Monaco", "in every style")
        XCTAssertEqual(name("B", in: r), "Courier", "the last one counts")
        XCTAssertEqual(name("D", in: r), "Menlo-Regular", "the last one counts though it is not installed")
        XCTAssertNil(r.replacement(for: 0x65E5), "Courier does not have it")
        XCTAssertNotNil(name("日", in: r))
        XCTAssertEqual(r.resolve(0x41, presentation: .emoji)?.faceIndex, r.replacement(for: 0x41))
        let count = r.faces.count
        XCTAssertEqual(name("C", in: r), "Monaco")
        XCTAssertEqual(r.faces.count, count, "looked for once")
    }

    /// The family is asked for other characters too, once it is there, as one of the user's; sized like a fallback.
    func testAReplacementServesOtherCharacters() throws {
        try requireFont("Monaco")
        try requireFont("HiraginoSans-W3")
        let families = fonts("font-family = Monaco", "font-codepoint-map = U+41=Hiragino Sans")
        let before = resolver(families), after = resolver(families)
        before.discover = { _, _, _ in [] }
        after.discover = before.discover
        XCTAssertNil(before.resolve(0x6C34))
        let index = try XCTUnwrap(after.replacement(for: 0x41)), face = after.faces[index]
        XCTAssertEqual(after.resolve(0x6C34)?.faceIndex, index)
        XCTAssertFalse(face.isFallback)
        let unscaled = CTFontCreateCopyWithAttributes(face.font, 26, nil, nil)
        let scale = VTFontResolver.scaleFactor(primary: VTFaceMetrics(font: after.faces[0].font), face: VTFaceMetrics(font: unscaled))
        XCTAssertNotEqual(scale, 1, accuracy: 0.001)
        XCTAssertEqual(CTFontGetSize(face.font), 26 * scale, accuracy: 0.001)
    }

    /// Without the built-in fonts' files an unknown family is Menlo, with what does not depend on the family.
    func testWithoutBuiltInFonts() throws {
        try requireFont("Menlo-Bold")
        try requireFont("Monaco")
        let families = fonts("font-family = No Such Family", "font-style-bold = false", "font-style-italic = Bold", "font-codepoint-map = U+41=Monaco")
        let r = VTFontResolver(families: families, points: 13, scale: 2)
        XCTAssertEqual(name("B", .bold, in: r), "Menlo-Regular")
        XCTAssertEqual(name("B", .italic, in: r), "Menlo-Italic", "the name was for the other family")
        XCTAssertEqual(name("A", in: r), "Monaco")
    }

    func testAReplacementOfASprite() throws {
        try requireFont("Menlo-Regular")
        try requireFont("Monaco")
        let line: UInt32 = 0x2500
        func face(_ r: VTFontResolver) throws -> VTTextRun.Face {
            let cells = [VTCell(text: "\u{2500}", style: VTStyle(), width: 1, link: 0)]
            return try XCTUnwrap(VTShaper(resolver: r).runs(in: cells).first).face
        }
        XCTAssertEqual(try face(resolver(fonts("font-family = Monaco"))), .sprite)
        XCTAssertEqual(try face(resolver(fonts("font-codepoint-map = U+2500=No Such Family"))), .sprite)
        // Skia is there, but has no such line.
        XCTAssertEqual(try face(resolver(fonts("font-codepoint-map = U+2500=Skia"))), .sprite)

        let mapped = fonts("font-family = Monaco", "font-codepoint-map = U+2500=Menlo"), r = resolver(mapped)
        let found = try XCTUnwrap(r.resolve(line))
        XCTAssertEqual(CTFontCopyPostScriptName(r.faces[found.faceIndex].font) as String, "Menlo-Regular")
        XCTAssertEqual(try face(r), .font(found.faceIndex))
        // The cache draws the font's glyph too: once, for the character and for the shaped glyph.
        let cache = VTGlyphCache(resolver: r, metrics: VTFontMetrics(families: mapped, points: 13, scale: 2))
        XCTAssertEqual(try XCTUnwrap(cache.glyph(for: line)), cache.glyph(found.glyph, face: found.faceIndex))
    }
}
