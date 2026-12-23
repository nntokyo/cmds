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
        check(["kern", "+kern", "kern on", "kern=on", "kern 1", "\"kern\" = 1", "'kern' ON", " \tkern=1 "], 1)
        check(["-kern", "kern off", "kern=0", "\"kern\" = 0", "-'kern'"], 0)
        check(["aalt=2", "'aalt' 2"], 2, tag: "aalt")
        check(["aalt=2x", "toolong", "sht", "-kern 1", "-kern on", "aalt=o", "aalt=ofn", "", "aalt=4294967296", "aalt=-1"], nil)
        XCTAssertEqual(VTFontLook.features("kern, bad, -liga,,ss01 = 3"),
                       [.init(tag: "kern", value: 1), .init(tag: "liga", value: 0), .init(tag: "ss01", value: 3)])
    }

    func testKeys() {
        XCTAssertEqual(look(), VTFontLook())
        XCTAssertEqual(look("font-feature = -calt", "font-feature = ss01, cv01=2").features,
                       [.init(tag: "calt", value: 0), .init(tag: "ss01", value: 1), .init(tag: "cv01", value: 2)])
        XCTAssertEqual(look("font-feature = -calt", "font-feature =").features, [])

        XCTAssertEqual(look("font-synthetic-style = false").made, [])
        XCTAssertEqual(look("font-synthetic-style = false", "font-synthetic-style = true").made, [.bold, .italic, .boldItalic])
        XCTAssertEqual(look("font-synthetic-style = no-bold, no-bold-italic").made, [.italic])
        XCTAssertEqual(look("font-synthetic-style = no-bold", "font-synthetic-style = heavy").made, [.italic, .boldItalic])

        XCTAssertTrue(look("font-thicken = true").thickens)
        XCTAssertFalse(look("font-thicken = true", "font-thicken = false").thickens)
        XCTAssertEqual(look("font-thicken-strength = 0").strength, 0)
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
        for wrong in ["wide", "%", "1.5", "99999999999", "nan%"] { XCTAssertNil(change(wrong), wrong) }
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
        for metric in [VTFontLook.Metric.cellWidth, .cellHeight, .underlineThickness, .cursorThickness, .boxThickness] {
            let new = m.changed([metric: .factor(0)])
            XCTAssertGreaterThanOrEqual(min(new.cellWidth, new.cellHeight, new.underlineThickness, new.cursorThickness, new.boxThickness), 1)
        }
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
        /// How much ink an "l" has.
        func ink(_ look: VTFontLook) throws -> Int {
            let families = try menlo(look)
            let cache = VTGlyphCache(resolver: VTFontResolver(families: families, points: 13, scale: 2),
                                     metrics: VTFontMetrics(families: families, points: 13, scale: 2))
            let glyph = try XCTUnwrap(cache.glyph(for: 0x6C)), region = glyph.region
            return (0..<region.height).reduce(0) { sum, row in
                let start = (region.y + row) * cache.grayscale.size + region.x
                return sum + cache.grayscale.data[start..<start + region.width].reduce(0) { $0 + Int($1) }
            }
        }
        let plain = try ink(.init()), weak = try ink(look("font-thicken = true", "font-thicken-strength = 0"))
        let strong = try ink(look("font-thicken = true"))
        XCTAssertGreaterThan(weak, plain)
        XCTAssertGreaterThan(strong, weak)
        XCTAssertEqual(try ink(look("font-thicken-strength = 0")), plain, "only with font-thicken")
    }
}
