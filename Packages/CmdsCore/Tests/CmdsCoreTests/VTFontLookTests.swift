@testable import CmdsCore
import CoreText
import XCTest

/// `font-feature`, `font-synthetic-style`, `font-thicken`, `font-shaping-break` and the `adjust-` keys.
final class VTFontLookTests: XCTestCase {
    private func look(_ lines: String...) -> VTFontLook {
        VTUserConfig(VTConfigFile.entries(Array(lines.joined(separator: "\n").utf8))).fonts.look
    }

    private func menlo(_ look: VTFontLook = .init()) throws -> VTFontFamilies {
        let font = CTFontCreateWithName("Menlo-Regular" as CFString, 26, nil)
        try XCTSkipUnless((CTFontCopyPostScriptName(font) as String) == "Menlo-Regular", "Menlo not installed")
        var families = VTFontFamilies("Menlo")
        families.look = look
        return families
    }

    /// `feature.zig`'s tests.
    func testFeatures() {
        func check(_ texts: [String], _ value: UInt32?, tag: String = "kern", line: UInt = #line) {
            for text in texts {
                XCTAssertEqual(VTFontLook.features(text), value.map { [.init(tag: tag, value: $0)] } ?? [], text, line: line)
            }
        }
        check(["kern", "+kern", "kern on", "kern=on", "kern 1", "\"kern\" = 1", "'kern' ON", " \tkern=1", "kern on "], 1)
        check(["-kern", "kern off", "kern=0", "\"kern\" = 0", "-'kern'"], 0)
        check(["aalt=2", "'aalt' 2"], 2, tag: "aalt")
        check(["aalt=2x", "toolong", "sht", "-kern 1", "-kern on", "aalt=o", "aalt=ofn", "", "aalt=4294967296", "aalt=-1", "aalt=2 "], nil)
        XCTAssertEqual(VTFontLook.features("kern, bad, -liga,,ss01 = 3"),
                       [.init(tag: "kern", value: 1), .init(tag: "liga", value: 0), .init(tag: "ss01", value: 3)])
    }

    func testKeys() {
        XCTAssertEqual(look(), VTFontLook())
        XCTAssertEqual(look("font-feature = -calt", "font-feature = ss01, cv01=2").features,
                       [.init(tag: "calt", value: 0), .init(tag: "ss01", value: 1), .init(tag: "cv01", value: 2)])
        XCTAssertEqual(look("font-feature = -calt", "font-feature =").features, [])

        XCTAssertEqual(look("font-synthetic-style = false").synthesized, [])
        XCTAssertEqual(look("font-synthetic-style = false", "font-synthetic-style = true").synthesized, [.bold, .italic, .boldItalic])
        XCTAssertEqual(look("font-synthetic-style = no-bold, no-bold-italic").synthesized, [.italic])
        XCTAssertEqual(look("font-synthetic-style = no-bold", "font-synthetic-style = heavy").synthesized, [.italic, .boldItalic])

        XCTAssertTrue(look("font-thicken = true").thickens)
        XCTAssertFalse(look("font-thicken = true", "font-thicken = false").thickens)
        XCTAssertEqual(look().strength, 255)
        XCTAssertEqual(look("font-thicken-strength = 0").strength, 0)
        XCTAssertEqual(look("font-thicken-strength = 0x80").strength, 128)
        XCTAssertEqual(look("font-thicken-strength = 7", "font-thicken-strength = 256").strength, 7)

        XCTAssertFalse(look("font-shaping-break = no-cursor").breaksAtCursor)
        XCTAssertFalse(look("font-shaping-break = false").breaksAtCursor)
        XCTAssertTrue(look("font-shaping-break = no-cursor", "font-shaping-break = cursor").breaksAtCursor)
    }

    func testChanges() {
        for metric in VTFontLook.Metric.allCases {
            XCTAssertEqual(look("\(metric.rawValue) = 3").changes, [metric: .pixels(3)])
            XCTAssertEqual(look("\(metric.rawValue) = 3", "\(metric.rawValue) =").changes, [:])
        }
        func change(_ value: String) -> VTFontLook.Change? { look("adjust-cell-width = \(value)").changes[.cellWidth] }
        XCTAssertEqual(change("-100"), .pixels(-100))
        XCTAssertEqual(change("20%"), .factor(1.2))
        XCTAssertEqual(change("-20%"), .factor(0.8))
        XCTAssertEqual(change("0%"), .factor(1))
        XCTAssertEqual(change("-150%"), .factor(0))
        for wrong in ["wide", "%", "1.5", "99999999999", "nan%", "inf%", "-inf%", "1e999%"] { XCTAssertNil(change(wrong), wrong) }
    }

    /// `Metrics.zig`'s tests of `apply`.
    func testCellHeight() {
        var m = VTFontMetrics(VTFaceMetrics(font: CTFontCreateWithName("Menlo-Regular" as CFString, 26, nil)))
        m.faceY = 0.33
        m.cellBaseline = 50
        m.underlinePosition = 55
        m.strikethroughPosition = 30
        m.overlinePosition = 0
        m.cellHeight = 100
        m.faceHeight = 99.67
        m.cursorHeight = 100
        let small = m.changed([.cellHeight: .factor(0.75)])
        XCTAssertEqual(small.faceY, -12.67, accuracy: 1e-9)
        XCTAssertEqual([small.cellHeight, small.cellBaseline, small.underlinePosition, small.strikethroughPosition,
                        small.overlinePosition, small.cursorHeight], [75, 37, 43, 18, -12, 100])
        let large = m.changed([.cellHeight: .factor(1.75)])
        XCTAssertEqual(large.faceY, 37.33, accuracy: 1e-9)
        XCTAssertEqual([large.cellHeight, large.cellBaseline, large.underlinePosition, large.strikethroughPosition,
                        large.overlinePosition, large.cursorHeight], [175, 87, 93, 68, 38, 100])
        // The odd pixel on the other side.
        var low = m
        low.faceY = 0
        low = low.changed([.cellHeight: .factor(0.75)])
        XCTAssertEqual(low.faceY, -12)
        XCTAssertEqual([low.cellBaseline, low.underlinePosition, low.strikethroughPosition, low.overlinePosition], [38, 42, 17, -13])
        let none = m.changed([.cellHeight: .factor(0)])
        XCTAssertEqual([none.cellHeight, none.cellBaseline, none.underlinePosition, none.strikethroughPosition], [1, 0, 6, 0])
        // Percentages: of the baseline before, of the underline's place after.
        let both = m.changed([.cellHeight: .factor(0.75), .baseline: .factor(0.5), .underlinePosition: .pixels(2), .overlinePosition: .pixels(3)])
        XCTAssertEqual([both.cellBaseline, both.underlinePosition, both.overlinePosition], [12, 45, -9])
    }

    func testEachChangeReachesItsMetric() {
        let m = VTFontMetrics(VTFaceMetrics(font: CTFontCreateWithName("Menlo-Regular" as CFString, 26, nil)))
        let paths: [(VTFontLook.Metric, WritableKeyPath<VTFontMetrics, Int>)] = [
            (.cellWidth, \.cellWidth), (.baseline, \.cellBaseline), (.underlinePosition, \.underlinePosition),
            (.underlineThickness, \.underlineThickness), (.strikethroughPosition, \.strikethroughPosition),
            (.strikethroughThickness, \.strikethroughThickness), (.overlinePosition, \.overlinePosition),
            (.overlineThickness, \.overlineThickness), (.cursorThickness, \.cursorThickness),
            (.cursorHeight, \.cursorHeight), (.boxThickness, \.boxThickness),
        ]
        for (metric, path) in paths {
            var expected = m
            expected[keyPath: path] += 2
            XCTAssertEqual(m.changed([metric: .pixels(2)]), expected, metric.rawValue)
        }
        let all = Dictionary(uniqueKeysWithValues: VTFontLook.Metric.allCases.map { ($0, VTFontLook.Change.factor(0)) })
        let least = m.changed(all)
        XCTAssertEqual([least.cellWidth, least.cellHeight, least.underlineThickness, least.strikethroughThickness, least.overlineThickness,
                        least.cursorThickness, least.cursorHeight, least.boxThickness], Array(repeating: 1, count: 8))
        XCTAssertEqual([least.iconHeight, least.iconHeightSingle], [1, 1])
        for metric in [VTFontLook.Metric.baseline, .underlinePosition, .strikethroughPosition] {
            let low = m.changed([metric: .pixels(-1000)])
            XCTAssertEqual(min(low.cellBaseline, low.underlinePosition, low.strikethroughPosition), 0, metric.rawValue)
        }
        XCTAssertEqual(m.changed([.overlinePosition: .pixels(-3)]).overlinePosition, m.overlinePosition - 3)
        var ten = m
        ten.cellWidth = 10
        XCTAssertEqual(ten.changed([.cellWidth: .factor(0.25)]).cellWidth, 3, "rounded")
        var icons = m
        icons.iconHeight = 100
        icons.iconHeightSingle = 80
        let scaled = icons.changed([.iconHeight: .factor(0.75)]), cut = icons.changed([.iconHeight: .pixels(-5)])
        XCTAssertEqual([scaled.iconHeight, scaled.iconHeightSingle, cut.iconHeight, cut.iconHeightSingle], [75, 60, 95, 75])
        XCTAssertEqual(scaled.faceHeight, m.faceHeight)
    }

    func testMetricsOfTheFamiliesAreChanged() throws {
        let plain = VTFontMetrics(families: try menlo(), points: 13, scale: 2)
        let wide = VTFontMetrics(families: try menlo(look("adjust-cell-width = 4")), points: 13, scale: 2)
        XCTAssertEqual(wide.cellWidth, plain.cellWidth + 4)
    }

    /// Monaco has no bold or italic of its own.
    func testStylesAreNotMade() throws {
        let font = CTFontCreateWithName("Monaco" as CFString, 26, nil)
        try XCTSkipUnless((CTFontCopyPostScriptName(font) as String) == "Monaco", "Monaco not installed")
        func face(_ look: VTFontLook, _ style: VTFontStyle) throws -> Int {
            var families = VTFontFamilies("Monaco")
            families.look = look
            return try XCTUnwrap(VTFontResolver(families: families, points: 13, scale: 2).resolve(0x41, style: style)).faceIndex
        }
        for style in [VTFontStyle.bold, .italic, .boldItalic] {
            XCTAssertNotEqual(try face(.init(), style), try face(.init(), .regular), "\(style)")
            let off = look("font-synthetic-style = false")
            XCTAssertEqual(try face(off, style), try face(off, .regular), "\(style)")
        }
        // Only bold is off.
        let noBold = look("font-synthetic-style = no-bold")
        XCTAssertEqual(try face(noBold, .bold), try face(noBold, .regular))
        XCTAssertNotEqual(try face(noBold, .italic), try face(noBold, .regular))
        var families = VTFontFamilies("Monaco")
        families.look = noBold
        let monaco = VTFontResolver(families: families, points: 13, scale: 2)
        // First, as it adds the face.
        let made = try XCTUnwrap(monaco.resolve(0x41, style: .boldItalic)).faceIndex
        XCTAssertNotNil(monaco.faces[made].syntheticBold)
        // A real one is used all the same, and an unknown family keeps the settings.
        let real = VTFontResolver(families: try menlo(look("font-synthetic-style = false")), points: 13, scale: 2)
        let bold = try XCTUnwrap(real.resolve(0x41, style: .bold)).faceIndex
        XCTAssertEqual(CTFontCopyPostScriptName(real.faces[bold].font) as String, "Menlo-Bold")
        families.regular = ["No Such Family 1047"]
        XCTAssertEqual(VTFontResolver(families: families, points: 13, scale: 2).look, noBold)
    }

    func testShaping() throws {
        func shape(_ look: VTFontLook, _ text: String, cursor: Int? = nil) throws -> [[VTShapedGlyph]] {
            let shaper = VTShaper(resolver: VTFontResolver(families: try menlo(look), points: 13, scale: 2))
            let cells = text.map { VTCell(text: String($0), style: VTStyle(), width: 1, link: 0) }
            return shaper.runs(in: cells, selection: nil, cursor: cursor).map { shaper.shape($0) }
        }
        XCTAssertEqual(try shape(.init(), "abcd", cursor: 1).count, 3)
        XCTAssertEqual(try shape(look("font-shaping-break = no-cursor"), "abcd", cursor: 1).count, 1)
    }

    /// Hoefler Text joins "ff"; Core Text takes the last value of a feature.
    func testLigatures() throws {
        let font = CTFontCreateWithName("HoeflerText-Regular" as CFString, 26, nil)
        try XCTSkipUnless((CTFontCopyFamilyName(font) as String) == "Hoefler Text", "Hoefler Text not installed")
        func glyphs(_ look: VTFontLook) -> Int {
            var families = VTFontFamilies("Hoefler Text")
            families.look = look
            let shaper = VTShaper(resolver: VTFontResolver(families: families, points: 13, scale: 2))
            return shaper.runs(in: "ff".map { VTCell(text: String($0), style: VTStyle(), width: 1, link: 0) })
                .flatMap(shaper.shape).count
        }
        XCTAssertEqual(glyphs(.init()), 1)
        XCTAssertEqual(glyphs(look("font-feature = -liga")), 2)
        XCTAssertEqual(glyphs(look("font-feature = -liga, liga")), 1)
    }

    func testThickening() throws {
        func drawn(_ look: VTFontLook, _ codepoint: UInt32) throws -> (glyph: VTGlyph, ink: Int) {
            let families = try menlo(look)
            let cache = VTGlyphCache(resolver: VTFontResolver(families: families, points: 13, scale: 2),
                                     metrics: VTFontMetrics(families: families, points: 13, scale: 2))
            let glyph = try XCTUnwrap(cache.glyph(for: codepoint, cells: 2)), region = glyph.region
            if glyph.isColor { return (glyph, 0) }
            return (glyph, (0..<region.height).reduce(0) { sum, row in
                let start = (region.y + row) * cache.grayscale.size + region.x
                return sum + cache.grayscale.data[start..<start + region.width].reduce(0) { $0 + Int($1) }
            })
        }
        let on = look("font-thicken = true"), faint = look("font-thicken = true", "font-thicken-strength = 0")
        let plain = try drawn(.init(), 0x6C), strong = try drawn(on, 0x6C)
        // A pixel more on each side.
        XCTAssertEqual([strong.glyph.region.width, strong.glyph.region.height, strong.glyph.offsetX, strong.glyph.offsetY],
                       [plain.glyph.region.width + 2, plain.glyph.region.height + 2, plain.glyph.offsetX - 1, plain.glyph.offsetY + 1])
        let emoji = try drawn(.init(), 0x1F600).glyph, same = try drawn(on, 0x1F600).glyph
        XCTAssertEqual([same.region.width, same.region.height, same.offsetX, same.offsetY],
                       [emoji.region.width, emoji.region.height, emoji.offsetX, emoji.offsetY])
        XCTAssertEqual(try drawn(look("font-thicken-strength = 0"), 0x6C).ink, plain.ink, "only with font-thicken")
        try XCTSkipIf(strong.ink == plain.ink, "this Mac does not smooth fonts")
        let weak = try drawn(faint, 0x6C).ink
        XCTAssertGreaterThan(weak, plain.ink)
        XCTAssertGreaterThan(strong.ink, weak)
    }
}
