@testable import CmdsCore
import CoreText
import XCTest

/// Which font draws a character, as libghostty's `font/CodepointResolver.zig` and `font/discovery.zig` choose.
final class VTFontResolverTests: XCTestCase {
    private func menlo() throws -> VTFontResolver {
        let font = CTFontCreateWithName("Menlo-Regular" as CFString, 26, nil)
        try XCTSkipUnless((CTFontCopyPostScriptName(font) as String) == "Menlo-Regular", "Menlo not installed")
        return VTFontResolver(primary: font, points: 13)
    }

    private func name(_ resolver: VTFontResolver, _ resolved: VTFontResolver.Resolved?) -> String? {
        resolved.map { CTFontCopyPostScriptName(resolver.faces[$0.faceIndex].font) as String }
    }

    func testPrimaryFontFirst() throws {
        let r = try menlo()
        XCTAssertEqual(r.resolve(UInt32(UInt8(ascii: "A")))?.faceIndex, 0)
        // A text-presentation character the primary font has, even when emoji is asked for: the primary font has a
        // character in any presentation only by default; asked explicitly, Menlo's glyph is not a colour glyph.
        XCTAssertEqual(r.resolve(0x2502)?.faceIndex, 0, "box drawing is in Menlo")
        XCTAssertEqual(r.faces.count, 2, "and Apple Color Emoji, there from the start")
    }

    // MARK: Built-in fonts (libghostty `SharedGridSet.collection`)

    private let builtIn = VTBuiltInFonts.inRepository

    private func weight(_ font: CTFont) -> Double? {
        (CTFontCopyVariation(font) as? [NSNumber: NSNumber])?[0x7767_6874]?.doubleValue
    }

    func testTheBuiltInFontDrawsWithoutAFamily() throws {
        for family in [nil, "No Such Family"] {
            let r = VTFontResolver(families: VTFontFamilies(family), points: 13, scale: 2, builtIn: builtIn)
            for style in VTFontStyle.allCases {
                let a = try XCTUnwrap(r.resolve(0x41, style: style)), face = r.faces[a.faceIndex]
                XCTAssertEqual(CTFontCopyFamilyName(face.font) as String, "JetBrains Mono")
                XCTAssertEqual(CTFontGetSize(face.font), 26)
                XCTAssertNil(face.syntheticBold)
                XCTAssertEqual(CTFontGetSymbolicTraits(face.font).contains(.traitItalic), style.isItalic)
                XCTAssertEqual(weight(face.font) ?? 400, style.isBold ? 700 : 400)
            }
            // JetBrains Mono has a glyph for it, but is no font the person chose: an emoji stays one.
            XCTAssertEqual(name(r, r.resolve(0x26A1)), "AppleColorEmoji")
            let metrics = VTFontMetrics(families: VTFontFamilies(family), points: 13, scale: 2, builtIn: builtIn)
            // As libghostty's cells at this size.
            XCTAssertEqual([metrics.cellWidth, metrics.cellHeight], [16, 34])
        }
    }

    func testTheBuiltInFontsAreReadOnce() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cmds-fonts-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: builtIn.folder, to: folder)
        let copy = VTBuiltInFonts(folder: folder)
        XCTAssertNotNil(copy.text(.regular))
        try FileManager.default.removeItem(at: folder)
        XCTAssertNotNil(copy.text(.regular), "the app was moved")
        XCTAssertNil(copy.symbols)
        XCTAssertEqual(VTFontMetrics(families: VTFontFamilies(nil), points: 13, scale: 2, builtIn: .init(folder: folder.appendingPathComponent("x"))),
                       VTFontMetrics(families: VTFontFamilies("Menlo"), points: 13, scale: 2), "no files")
    }

    func testTheBuiltInFontHelpsOut() throws {
        let r = VTFontResolver(families: VTFontFamilies("Menlo"), points: 13, scale: 2, builtIn: builtIn)
        for style in VTFontStyle.allCases {
            XCTAssertEqual(name(r, r.resolve(0x41, style: style))?.hasPrefix("Menlo"), true)
        }
        // U+20BF BITCOIN SIGN is in JetBrains Mono, not in Menlo. It is drawn in the style, as high as Menlo's letters.
        for style in VTFontStyle.allCases {
            let bitcoin = try XCTUnwrap(r.resolve(0x20BF, style: style)), font = r.faces[bitcoin.faceIndex].font
            XCTAssertEqual(CTFontCopyFamilyName(font) as String, "JetBrains Mono")
            XCTAssertEqual(weight(font) ?? 400, style.isBold ? 700 : 400)
            XCTAssertEqual(CTFontGetSymbolicTraits(font).contains(.traitItalic), style.isItalic)
            XCTAssertEqual(try XCTUnwrap(VTFaceMetrics(font: font).exHeight),
                           try XCTUnwrap(VTFaceMetrics(font: r.faces[0].font).exHeight), accuracy: 0.01)
        }
        // The branch icon is in both built-in fonts: JetBrains Mono comes first.
        XCTAssertEqual(name(r, r.resolve(0xE0A0))?.hasPrefix("JetBrainsMono"), true)
        // Icons come from the symbols font at the primary's size, also for bold text; emoji still from Apple's.
        for style in VTFontStyle.allCases {
            let icon = try XCTUnwrap(r.resolve(0xF07B, style: style))
            XCTAssertEqual(name(r, icon), "SymbolsNF")
            XCTAssertEqual(CTFontGetSize(r.faces[icon.faceIndex].font), 26)
        }
        XCTAssertEqual(name(r, r.resolve(0x1F600)), "AppleColorEmoji")
    }

    func testEmojiFromAColourFont() throws {
        let r = try menlo()
        let smile = r.resolve(0x1F600)
        XCTAssertNotNil(smile)
        XCTAssertEqual(name(r, smile), "AppleColorEmoji")
        XCTAssertTrue(r.faces[smile!.faceIndex].isFallback)
        // Cached, and the face is reused for the next emoji.
        XCTAssertEqual(r.resolve(0x1F600)?.faceIndex, smile?.faceIndex)
        XCTAssertEqual(r.resolve(0x1F680)?.faceIndex, smile?.faceIndex)
        XCTAssertEqual(r.faces.count, 2)
    }

    func testPresentationOfAFallback() throws {
        let r = try menlo()
        // U+2B50 WHITE MEDIUM STAR is emoji by default and not in Menlo; U+2764 HEAVY BLACK HEART is text by default and in Menlo: a text fallback, unless emoji is asked for.
        XCTAssertEqual(name(r, r.resolve(0x2B50)), "AppleColorEmoji")
        let text = r.resolve(0x2B50, presentation: .text)
        XCTAssertNotNil(text)
        XCTAssertNotEqual(name(r, text), "AppleColorEmoji", "a text font with the star")
        XCTAssertEqual(r.resolve(0x2764)?.faceIndex, 0)
        XCTAssertEqual(name(r, r.resolve(0x2764, presentation: .emoji)), "AppleColorEmoji", "Menlo's heart is not colour")
    }

    func testIdeographFromCoreTextsPick() throws {
        let r = try menlo()
        let water = try XCTUnwrap(r.resolve(0x6C34))
        let face = r.faces[water.faceIndex]
        XCTAssertTrue(face.isFallback)
        let expected = VTFontResolver.forString(0x6C34, r.faces[0].font).map {
            CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String
        }
        XCTAssertEqual(CTFontCopyPostScriptName(face.font) as String, expected ?? nil)
        // Sized so its ideograph is as wide as Menlo's estimate (Menlo has no "水": min(ascii height, 2 cells)).
        let primary = VTFaceMetrics(font: r.faces[0].font), fallback = VTFaceMetrics(font: face.font)
        if fallback.icWidth != nil {
            XCTAssertEqual(fallback.icWidth!, primary.icWidthOrEstimate, accuracy: 0.05)
        }
    }

    func testNothingHasIt() throws {
        let r = try menlo()
        r.discover = { _, _, _ in [] }
        XCTAssertNil(r.resolve(0x10FFFD), "a private-use character no font has")
        XCTAssertNil(r.resolve(0xD800), "not a scalar")
    }

    func testDiscoveredFaceMustHaveThePresentation() throws {
        let r = try menlo()
        // Discovery offers only an emoji font for a text request: it is skipped, and the character is drawn in any
        // presentation, by Apple Color Emoji, whatever was asked for before.
        let emojiFont = CTFontCreateWithName("AppleColorEmoji" as CFString, 12, nil)
        r.discover = { _, _, _ in [CTFontCopyFontDescriptor(emojiFont)] }
        XCTAssertEqual(r.resolve(0x2B50, presentation: .text)?.faceIndex, 1)
        XCTAssertEqual(r.faces.count, 2)
        XCTAssertEqual(r.resolve(0x2B50, presentation: .emoji)?.faceIndex, 1)
        XCTAssertEqual(r.resolve(0x1F680, presentation: .text)?.faceIndex, 1, "U+1F680 in no text face here")
    }

    func testScaleFactor() {
        let primary = VTFaceMetrics(pxPerEm: 20, cellWidth: 12, ascent: 16, descent: -4, lineGap: 0,
                                    capHeight: 14, exHeight: 10, asciiHeight: 22, icWidth: 20)
        // The face's own ideograph width: 20 px per 20 em-px vs 30 per 25.
        let wide = VTFaceMetrics(pxPerEm: 25, cellWidth: 15, ascent: 20, descent: -5, lineGap: 0, icWidth: 30)
        XCTAssertEqual(VTFontResolver.scaleFactor(primary: primary, face: wide), 1.0 / 1.2, accuracy: 1e-9)
        // No ideograph: x height; no x height: cap height; none: line height.
        let ex = VTFaceMetrics(pxPerEm: 20, cellWidth: 12, ascent: 16, descent: -4, lineGap: 0, exHeight: 8)
        XCTAssertEqual(VTFontResolver.scaleFactor(primary: primary, face: ex), 10.0 / 8, accuracy: 1e-9)
        let cap = VTFaceMetrics(pxPerEm: 20, cellWidth: 12, ascent: 16, descent: -4, lineGap: 0, capHeight: 7)
        XCTAssertEqual(VTFontResolver.scaleFactor(primary: primary, face: cap), 2, accuracy: 1e-9)
        let none = VTFaceMetrics(pxPerEm: 10, cellWidth: 6, ascent: 8, descent: -2, lineGap: 0)
        XCTAssertEqual(VTFontResolver.scaleFactor(primary: primary, face: none), 1, accuracy: 1e-9)
    }

    func testScoreOrder() {
        var a = VTFontResolver.Score(codepoint: 0x41, descriptor: CTFontDescriptorCreateWithNameAndSize("Menlo-Regular" as CFString, 12))
        var b = a
        a.codepoint = true; a.glyphCount = 1
        b.codepoint = false; b.monospace = true; b.exactStyle = true; b.glyphCount = .max; b.fuzzyStyle = .max
        XCTAssertGreaterThan(a, b, "having the character outweighs everything else")
        a.codepoint = false
        XCTAssertLessThan(a, b)
        b.monospace = false; a.exactStyle = true; b.exactStyle = false; a.fuzzyStyle = 0
        XCTAssertGreaterThan(a, b, "exact style outweighs fuzzy style and glyph count")
        // Menlo Regular: has "A", monospaced, regular, not bold or italic.
        let menlo = VTFontResolver.Score(codepoint: 0x41, descriptor: CTFontDescriptorCreateWithNameAndSize("Menlo-Regular" as CFString, 12))
        XCTAssertTrue(menlo.codepoint)
        XCTAssertTrue(menlo.monospace)
        XCTAssertTrue(menlo.exactStyle)
        XCTAssertTrue(menlo.bold)
        XCTAssertTrue(menlo.italic)
        XCTAssertEqual(menlo.fuzzyStyle, 255)
        let bold = VTFontResolver.Score(codepoint: 0x41, descriptor: CTFontDescriptorCreateWithNameAndSize("Menlo-Bold" as CFString, 12))
        XCTAssertFalse(bold.bold)
        XCTAssertFalse(bold.exactStyle)
        XCTAssertEqual(bold.fuzzyStyle, 255 - 4, "\"Bold\" shares nothing with regular/upright")
    }

    func testDiscoveryEdgeCases() {
        XCTAssertTrue(VTFontResolver.matching(0xD800, size: 12).isEmpty, "not a scalar")
        XCTAssertFalse(VTFontResolver.matching(0x41, size: .nan).isEmpty, "no size asked for")
        XCTAssertFalse(VTFontResolver.matching(0x41, size: 1e12).isEmpty)
        let zero = VTFaceMetrics(pxPerEm: 0, cellWidth: 0, ascent: 0, descent: 0, lineGap: 0)
        XCTAssertEqual(VTFontResolver.scaleFactor(primary: zero, face: zero), 1)
    }

    func testDefaultPresentation() {
        XCTAssertEqual(VTFontResolver.defaultPresentation(0x1F600), .emoji)
        XCTAssertEqual(VTFontResolver.defaultPresentation(0x2764), .text)
        XCTAssertEqual(VTFontResolver.defaultPresentation(0x41), .text)
    }
}

extension VTBuiltInFonts {
    /// The app's files.
    static let inRepository = VTBuiltInFonts(folder: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../../../App/Resources/Fonts").standardizedFileURL)
}
