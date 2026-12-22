import CoreGraphics
import CoreText
import Foundation

/// What a font face says about its size (#1047 stage 4 step 1), read as libghostty's Core Text face reads it
/// (`font/face/coretext.zig` `getMetrics`): vertical metrics from the `hhea` and `OS/2` tables (`OS/2`'s typo
/// metrics when it asks for them), underline from `post`, strikethrough, cap and x height from `OS/2`, the cell width
/// as the widest advance of the printable ASCII characters, and the ideograph width from "水". Values are in pixels
/// for a font made at its pixel size (points × the backing scale; libghostty's macOS DPI is 72).
public struct VTFaceMetrics: Equatable, Sendable {
    public var pxPerEm: Double
    public var cellWidth: Double
    public var ascent: Double
    /// Negative below the baseline.
    public var descent: Double
    public var lineGap: Double
    public var underlinePosition: Double?
    public var underlineThickness: Double?
    public var strikethroughPosition: Double?
    public var strikethroughThickness: Double?
    public var capHeight: Double?
    public var exHeight: Double?
    public var asciiHeight: Double?
    public var icWidth: Double?

    public init(pxPerEm: Double, cellWidth: Double, ascent: Double, descent: Double, lineGap: Double,
                underlinePosition: Double? = nil, underlineThickness: Double? = nil,
                strikethroughPosition: Double? = nil, strikethroughThickness: Double? = nil,
                capHeight: Double? = nil, exHeight: Double? = nil, asciiHeight: Double? = nil, icWidth: Double? = nil) {
        self.pxPerEm = pxPerEm
        self.cellWidth = cellWidth
        self.ascent = ascent
        self.descent = descent
        self.lineGap = lineGap
        self.underlinePosition = underlinePosition
        self.underlineThickness = underlineThickness
        self.strikethroughPosition = strikethroughPosition
        self.strikethroughThickness = strikethroughThickness
        self.capHeight = capHeight
        self.exHeight = exHeight
        self.asciiHeight = asciiHeight
        self.icWidth = icWidth
    }

    // MARK: Estimates (Metrics.zig `FaceMetrics`)

    var lineHeight: Double { ascent - descent + lineGap }
    /// 75% of the ascent when the font gives none.
    var capHeightOrEstimate: Double { capHeight.flatMap { $0 > 0 ? $0 : nil } ?? 0.75 * ascent }
    /// 75% of the cap height when the font gives none.
    var exHeightOrEstimate: Double { exHeight.flatMap { $0 > 0 ? $0 : nil } ?? 0.75 * capHeightOrEstimate }
    var asciiHeightOrEstimate: Double { asciiHeight.flatMap { $0 > 0 ? $0 : nil } ?? 1.5 * capHeightOrEstimate }
    var icWidthOrEstimate: Double { icWidth.flatMap { $0 > 0 ? $0 : nil } ?? min(asciiHeightOrEstimate, 2 * cellWidth) }
    /// 15% of the x height when the font gives none.
    var underlineThicknessOrEstimate: Double {
        underlineThickness.flatMap { $0 > 0 ? $0 : nil } ?? 0.15 * exHeightOrEstimate
    }
    var strikethroughThicknessOrEstimate: Double {
        strikethroughThickness.flatMap { $0 > 0 ? $0 : nil } ?? underlineThicknessOrEstimate
    }
    /// One underline thickness below the baseline when the font gives none.
    var underlinePositionOrEstimate: Double { underlinePosition ?? -underlineThicknessOrEstimate }
    /// Centred on lowercase text when the font gives none.
    var strikethroughPositionOrEstimate: Double {
        strikethroughPosition ?? (exHeightOrEstimate + strikethroughThicknessOrEstimate) * 0.5
    }

    // MARK: Reading a face

    /// The metrics of `font` (made at its pixel size).
    public init(font: CTFont) {
        let head = Self.table(font, "head") ?? Self.table(font, "bhed")
        // The whole table or none of it, as `opentype/head.zig` reads it; never 0 (libghostty would divide by it).
        let unitsPerEm = head.flatMap { $0.count >= 54 ? Double(Self.u16($0, 18)) : nil }
            .flatMap { $0 > 0 ? $0 : nil } ?? max(Double(CTFontGetUnitsPerEm(font)), 1)
        let pxPerEm = Double(CTFontGetSize(font))
        let pxPerUnit = pxPerEm / unitsPerEm
        let os2 = Self.table(font, "OS/2").flatMap(OS2.init)
        let hhea = Self.table(font, "hhea").flatMap { $0.count >= 36 ? $0 : nil }
        let post = Self.table(font, "post").flatMap { $0.count >= 32 ? $0 : nil }

        // Vertical metrics: hhea, OS/2's typo metrics when the font says to use them, else hhea when it has any,
        // then OS/2 typo, then OS/2 win (without a line gap).
        var vertical: (Double, Double, Double)
        if let hhea {
            let hAscent = Double(Self.i16(hhea, 4)), hDescent = Double(Self.i16(hhea, 6)),
                hGap = Double(Self.i16(hhea, 8))
            if let os2 {
                if os2.useTypoMetrics {
                    vertical = (os2.typoAscender * pxPerUnit, os2.typoDescender * pxPerUnit, os2.typoLineGap * pxPerUnit)
                } else if hAscent != 0 || hDescent != 0 {
                    vertical = (hAscent * pxPerUnit, hDescent * pxPerUnit, hGap * pxPerUnit)
                } else if os2.typoAscender != 0 || os2.typoDescender != 0 {
                    vertical = (os2.typoAscender * pxPerUnit, os2.typoDescender * pxPerUnit, os2.typoLineGap * pxPerUnit)
                } else {
                    vertical = (os2.winAscent * pxPerUnit, -os2.winDescent * pxPerUnit, 0)
                }
            } else {
                vertical = (hAscent * pxPerUnit, hDescent * pxPerUnit, hGap * pxPerUnit)
            }
        } else {
            vertical = (Double(CTFontGetAscent(font)), -Double(CTFontGetDescent(font)), Double(CTFontGetLeading(font)))
        }

        // Underline from post, strikethrough from OS/2; a thickness of 0 means the table is broken (a position of 0
        // with it too).
        var underline: (Double?, Double?) = (nil, nil)
        if let post {
            let position = Double(Self.i16(post, 8)), thickness = Double(Self.i16(post, 10))
            let broken = thickness == 0
            underline = (broken && position == 0 ? nil : position * pxPerUnit, broken ? nil : thickness * pxPerUnit)
        }
        var strikethrough: (Double?, Double?) = (nil, nil)
        if let os2 {
            let broken = os2.strikeoutSize == 0
            strikethrough = (broken && os2.strikeoutPosition == 0 ? nil : os2.strikeoutPosition * pxPerUnit,
                             broken ? nil : os2.strikeoutSize * pxPerUnit)
        }
        let capHeight = os2?.capHeight.map { $0 * pxPerUnit } ?? Double(CTFontGetCapHeight(font))
        let exHeight = os2?.xHeight.map { $0 * pxPerUnit } ?? Double(CTFontGetXHeight(font))

        // The widest advance of the printable ASCII characters, and the height of their overall bounds.
        var characters = (32..<127).map { UniChar($0) }
        var glyphs = [CGGlyph](repeating: 0, count: characters.count)
        _ = CTFontGetGlyphsForCharacters(font, &characters, &glyphs, characters.count)
        var advances = [CGSize](repeating: .zero, count: glyphs.count)
        _ = CTFontGetAdvancesForGlyphs(font, .horizontal, glyphs, &advances, glyphs.count)
        let cellWidth = Double(advances.map(\.width).max() ?? 0)
        let bounds = CTFontGetBoundingRectsForGlyphs(font, .horizontal, glyphs, nil, glyphs.count)

        // "水": its advance, unless the glyph is wider than it (a patched font's broken advance).
        var icWidth: Double?
        var water: [UniChar] = [0x6C34]
        var waterGlyph: [CGGlyph] = [0]
        if CTFontGetGlyphsForCharacters(font, &water, &waterGlyph, 1), waterGlyph[0] != 0 {
            let advance = CTFontGetAdvancesForGlyphs(font, .horizontal, waterGlyph, nil, 1)
            let rect = CTFontGetBoundingRectsForGlyphs(font, .horizontal, waterGlyph, nil, 1)
            if rect.width <= CGFloat(advance) { icWidth = advance }
        }

        self.init(pxPerEm: pxPerEm, cellWidth: cellWidth, ascent: vertical.0, descent: vertical.1, lineGap: vertical.2,
                  underlinePosition: underline.0, underlineThickness: underline.1,
                  strikethroughPosition: strikethrough.0, strikethroughThickness: strikethrough.1,
                  capHeight: capHeight, exHeight: exHeight, asciiHeight: Double(bounds.height), icWidth: icWidth)
    }

    /// The parts of the `OS/2` table libghostty reads; nil for a version it does not know or a table shorter than
    /// its version's (`opentype/os2.zig`).
    struct OS2 {
        var useTypoMetrics: Bool
        var typoAscender: Double, typoDescender: Double, typoLineGap: Double
        var winAscent: Double, winDescent: Double
        var strikeoutSize: Double, strikeoutPosition: Double
        var xHeight: Double?, capHeight: Double?

        init?(_ data: [UInt8]) {
            guard data.count >= 2 else { return nil }
            let version = VTFaceMetrics.u16(data, 0)
            let size: Int
            switch version {
            case 0: size = 78
            case 1: size = 86
            case 2, 3, 4: size = 96
            case 5: size = 100
            default: return nil
            }
            guard data.count >= size else { return nil }
            useTypoMetrics = VTFaceMetrics.u16(data, 62) & (1 << 7) != 0
            typoAscender = Double(VTFaceMetrics.i16(data, 68))
            typoDescender = Double(VTFaceMetrics.i16(data, 70))
            typoLineGap = Double(VTFaceMetrics.i16(data, 72))
            winAscent = Double(VTFaceMetrics.u16(data, 74))
            winDescent = Double(VTFaceMetrics.u16(data, 76))
            strikeoutSize = Double(VTFaceMetrics.i16(data, 26))
            strikeoutPosition = Double(VTFaceMetrics.i16(data, 28))
            xHeight = version >= 2 ? Double(VTFaceMetrics.i16(data, 86)) : nil
            capHeight = version >= 2 ? Double(VTFaceMetrics.i16(data, 88)) : nil
        }
    }

    private static func table(_ font: CTFont, _ tag: String) -> [UInt8]? {
        let code = tag.utf8.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        guard let data = CTFontCopyTable(font, CTFontTableTag(code), []) else { return nil }
        return [UInt8](data as Data)
    }

    static func u16(_ data: [UInt8], _ offset: Int) -> UInt16 { UInt16(data[offset]) << 8 | UInt16(data[offset + 1]) }
    static func i16(_ data: [UInt8], _ offset: Int) -> Int16 { Int16(bitPattern: u16(data, offset)) }
}

/// The grid's metrics in whole pixels, computed from a face as libghostty's `Metrics.calc` does: cell width and
/// height rounded from the face's (not ceiled), the line gap split above and below, the baseline centring the face
/// in the rounded height, and the decoration lines placed from the top of the cell.
public struct VTFontMetrics: Equatable, Sendable {
    public var cellWidth: Int
    public var cellHeight: Int
    /// From the bottom of the cell.
    public var cellBaseline: Int
    /// From the top of the cell.
    public var underlinePosition: Int
    public var underlineThickness: Int
    public var strikethroughPosition: Int
    public var strikethroughThickness: Int
    public var overlinePosition: Int
    public var overlineThickness: Int
    public var boxThickness: Int
    public var cursorThickness: Int
    public var cursorHeight: Int
    public var iconHeight: Double
    public var iconHeightSingle: Double
    public var faceWidth: Double
    public var faceHeight: Double
    /// From the bottom of the cell to the bottom of the face's box.
    public var faceY: Double

    public init(_ face: VTFaceMetrics) {
        // A face with values that are not finite (a broken font, an absurd size) gives the minimums, not a trap.
        var face = face
        for path in [\VTFaceMetrics.pxPerEm, \.cellWidth, \.ascent, \.descent, \.lineGap] where !face[keyPath: path].isFinite {
            face[keyPath: path] = 0
        }
        for path in [\VTFaceMetrics.underlinePosition, \.underlineThickness, \.strikethroughPosition,
                     \.strikethroughThickness, \.capHeight, \.exHeight, \.asciiHeight, \.icWidth]
        where face[keyPath: path].map({ !$0.isFinite }) ?? false {
            face[keyPath: path] = nil
        }
        let faceWidth = face.cellWidth, faceHeight = face.lineHeight
        let cellWidth = faceWidth.rounded(), cellHeight = faceHeight.rounded()
        let faceBaseline = face.lineGap / 2 - face.descent
        let cellBaseline = (faceBaseline - (cellHeight - faceHeight) / 2).rounded()
        let topToBaseline = cellHeight - cellBaseline
        let underlineThickness = max(1, face.underlineThicknessOrEstimate.rounded(.up))
        let capHeight = face.capHeightOrEstimate
        self.cellWidth = max(Self.int(cellWidth), 1)
        self.cellHeight = max(Self.int(cellHeight), 1)
        self.cellBaseline = Self.int(cellBaseline)
        self.underlinePosition = Self.int((topToBaseline - face.underlinePositionOrEstimate).rounded())
        self.underlineThickness = Self.int(underlineThickness)
        self.strikethroughPosition = Self.int((topToBaseline - face.strikethroughPositionOrEstimate).rounded())
        self.strikethroughThickness = max(Self.int(face.strikethroughThicknessOrEstimate.rounded(.up)), 1)
        self.overlinePosition = 0
        self.overlineThickness = Self.int(underlineThickness)
        self.boxThickness = Self.int(underlineThickness)
        self.cursorThickness = 1
        self.cursorHeight = max(Self.int(cellHeight), 1)
        self.iconHeight = max(faceHeight, 1)
        self.iconHeightSingle = max((2 * capHeight + faceHeight) / 3, 1)
        self.faceWidth = max(faceWidth, 1)
        self.faceHeight = max(faceHeight, 1)
        self.faceY = cellBaseline - faceBaseline
    }

    /// A whole number of pixels, kept within ±2^20 (no font is that large; libghostty's fields are 32-bit).
    private static func int(_ value: Double) -> Int {
        Int(min(max(value, -1_048_576), 1_048_576))
    }

    /// The metrics of the regular face of `family` (as Settings › Terminal font names it) at `points` × `scale`
    /// pixels; without it, of the built-in font, else of one Core Text picks.
    public init(family: String?, points: Double, scale: Double, builtIn: VTBuiltInFonts? = nil) {
        // The face the resolver draws with.
        let font = VTFontResolver.primary(family: family, points: points, scale: scale, builtIn: builtIn)?.font
            ?? CTFontCreateWithName((family ?? "Menlo") as CFString, CGFloat(points * scale), nil)
        self.init(VTFaceMetrics(font: font))
    }
}
