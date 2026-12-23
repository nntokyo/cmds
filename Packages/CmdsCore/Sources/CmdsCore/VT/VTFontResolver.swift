import CoreGraphics
import CoreText
import Foundation

/// Text or emoji: how a character is to be drawn (libghostty `font/Presentation`).
public enum VTPresentation: Sendable {
    case text, emoji
}

/// The face a cell asks for (libghostty `font.Style`).
public enum VTFontStyle: Hashable, Sendable, CaseIterable {
    case regular, bold, italic, boldItalic

    public init(bold: Bool, italic: Bool) {
        self = bold ? (italic ? .boldItalic : .bold) : italic ? .italic : .regular
    }

    var isBold: Bool { self == .bold || self == .boldItalic }
    var isItalic: Bool { self == .italic || self == .boldItalic }
}

/// The font families of a terminal, each style's in the order they are asked (`font-family` and those for the styles).
/// Those that are not installed are passed over.
public struct VTFontFamilies: Hashable, Sendable {
    public var regular: [String] = [], bold: [String] = [], italic: [String] = [], boldItalic: [String] = []
    public var look = VTFontLook()
    var choices: [VTFontStyle: VTFontChoice] = [:]
    /// The last one with a character counts.
    var replacements: [VTFontReplacement] = []

    public init() {}

    /// One family for all styles; nil: the built-in font.
    public init(_ family: String?) {
        let all = family.map { [$0] } ?? []
        (regular, bold, italic, boldItalic) = (all, all, all, all)
    }

    /// Styles without a family of their own have the regular ones (`Config.finalize`).
    public var completed: VTFontFamilies {
        var all = self
        if bold.isEmpty { all.bold = regular }
        if italic.isEmpty { all.italic = regular }
        if boldItalic.isEmpty { all.boldItalic = regular }
        return all
    }

    subscript(style: VTFontStyle) -> [String] {
        switch style {
        case .regular: regular
        case .bold: bold
        case .italic: italic
        case .boldItalic: boldItalic
        }
    }
}

/// Which font draws a character (#1047 stage 4 step 1), chosen as libghostty's `font/CodepointResolver.zig` chooses
/// for a style. First comes the font the user names for the character (`font-codepoint-map`). Else a bold or italic character first tries the families' faces of that style. Then, and for the regular
/// style, come the faces already in the collection in the order they were added (the user's families, of which the first
/// is the primary font, the built-in ones,
/// Apple Color Emoji), then a fallback found as `font/discovery.zig` finds one on macOS — for the CJK unified
/// ideographs the font Core Text picks with `CTFontCreateForString` (it follows the system's languages), otherwise
/// every installed font that has the character, ranked as libghostty ranks them, and Core Text's pick only when no font
/// has it (never LastResort). A fallback face is sized so its ideograph width (else its x height, cap height or line height)
/// matches the primary font's, as `Collection.scaleFactor` does with `.ic_width`.
///
/// Without a bold or italic face in any family one is made (`Collection.completeStyles`): italic by slanting the regular
/// face, bold by stroking its outlines when it is drawn, bold italic from the real bold or else the italic face.
///
/// The presentation is the character's own (emoji presentation from Unicode) unless one is asked for (VS15/VS16);
/// the primary font has a character whatever its presentation, a fallback only in the right one; when nothing has it
/// in that presentation, the faces are asked again for any presentation.
public final class VTFontResolver {
    /// A face in the collection.
    public struct Face {
        public let font: CTFont
        public fileprivate(set) var isFallback: Bool
        /// The outlines are stroked this wide (in pixels) to make them bold; nil for a face drawn as it is.
        public var syntheticBold: Double?
        fileprivate let color: ColorState?

        /// Whether the face draws `glyph` in colour (`isColorGlyph`).
        public func isColorGlyph(_ glyph: CGGlyph) -> Bool { color?.isColorGlyph(glyph) ?? false }
        /// Its colour glyphs are bitmaps (an `sbix` table, as Apple Color Emoji has).
        var hasBitmapGlyphs: Bool { color?.sbix ?? false }
    }

    /// The face and glyph for a character.
    public struct Resolved {
        public let faceIndex: Int
        public let glyph: CGGlyph
    }

    public private(set) var faces: [Face]
    /// The faces of the regular style, in the order they are asked.
    private var regular: [Int]
    private let builtIn: VTBuiltInFonts?
    /// JetBrains Mono's faces for the other styles, asked after the family's; nil inside when there is none.
    private var builtInStyled: [VTFontStyle: Int?] = [:]
    private var cache: [Key: Int?] = [:]
    /// The faces of the font families for the styles looked for so far, each made when first asked for.
    private var styled: [VTFontStyle: (faces: [Int], isReal: Bool)] = [:]
    /// The faces of `families.replacements` looked for so far; nil inside: not installed.
    private var replacing: [String: Int?] = [:]
    private var replaced: [UInt32: Int?] = [:]
    /// The families to look for bold and italic faces in; without one they are made from `base`.
    private let families: VTFontFamilies
    var look: VTFontLook { families.look }
    /// The regular face the others are made from, nil when none has letters.
    private var base: Int?
    private let primaryMetrics: VTFaceMetrics
    private let points: Double
    /// Finds fallback fonts; replaceable in tests.
    var discover: (_ codepoint: UInt32, _ primary: CTFont, _ points: Double) -> [CTFontDescriptor]

    private struct Key: Hashable {
        let codepoint: UInt32
        let presentation: VTPresentation?
        let style: VTFontStyle
    }

    /// The best regular face of each of `families` (`discovery.zig` with the family and `font-style`) at `points` × `scale` pixels,
    /// and the other styles; the built-in font without a family or when none is installed, Menlo without that too (its
    /// file cannot be read).
    public convenience init(families: VTFontFamilies, points: Double, scale: Double, builtIn: VTBuiltInFonts? = nil) {
        let primary = Self.primary(families: families, points: points, scale: scale, builtIn: builtIn)
        self.init(primary: primary.fonts, points: points, families: primary.families, builtIn: builtIn,
                  primaryIsBuiltIn: primary.isBuiltIn)
    }

    /// The regular fonts, of which the first one's metrics make the cells; with `onlyFirst` just that one.
    static func primary(families: VTFontFamilies, points: Double, scale: Double, builtIn: VTBuiltInFonts?,
                        onlyFirst: Bool = false) -> (fonts: [CTFont], families: VTFontFamilies, isBuiltIn: Bool) {
        let size = CGFloat(points * scale)
        let choice = families.choices[.regular] ?? .init()
        let all = families.regular.lazy.compactMap { matching(family: $0, style: .regular, name: choice.name, size: points).first }
        let found = Array(all.prefix(onlyFirst ? 1 : .max))
        if !found.isEmpty { return (found.map { choice.applied(to: CTFontCreateWithFontDescriptor($0, size, nil)) }, families, false) }
        if let text = builtIn?.text(.regular) { return ([CTFontCreateWithFontDescriptor(text, size, nil)], families, true) }
        var menlo = VTFontFamilies("Menlo")
        menlo.look = families.look
        menlo.replacements = families.replacements
        // The names and axes were for another family.
        menlo.choices = families.choices.compactMapValues { $0.isOff ? VTFontChoice(isOff: true) : nil }
        return ([CTFontCreateWithName("Menlo-Regular" as CFString, size, nil)], menlo, false)
    }

    /// `primary` made at its pixel size; `points` is the size the user chose (discovery asks for fonts at it).
    /// `family` is where its bold and italic faces are looked for.
    public convenience init(primary: CTFont, points: Double, family: String? = nil, builtIn: VTBuiltInFonts? = nil) {
        self.init(primary: [primary], points: points, families: VTFontFamilies(family), builtIn: builtIn,
                  primaryIsBuiltIn: false)
    }

    private init(primary fonts: [CTFont], points: Double, families: VTFontFamilies, builtIn: VTBuiltInFonts?,
                 primaryIsBuiltIn: Bool) {
        let primary = fonts[0]
        self.points = points
        self.families = families
        self.builtIn = builtIn
        faces = fonts.map { Face(font: $0, isFallback: primaryIsBuiltIn, color: ColorState(font: $0)) }
        regular = Array(faces.indices)
        // An emoji font without letters is not made bold or italic; a family that is not there has no faces to make them of.
        base = primaryIsBuiltIn ? nil : faces.firstIndex { $0.color == nil || Self.glyph($0.font, 0x41) != nil }
        primaryMetrics = VTFaceMetrics(font: primary)
        discover = VTFontResolver.discoverFallback
        if !primaryIsBuiltIn, let text = builtIn?.text(.regular) { regular.append(add(makeFallback(text))) }
        if let symbols = builtIn?.symbols {
            let font = CTFontCreateWithFontDescriptor(symbols, CTFontGetSize(primary), nil) // not scaled there either
            regular.append(add(Face(font: font, isFallback: true, color: ColorState(font: font))))
        }
        // Always there, at the primary's size (`SharedGridSet.collection`): preferred to other emoji fonts, and what a
        // character without any text glyph is drawn with whatever was drawn before.
        let emoji = CTFontCreateWithName("Apple Color Emoji" as CFString, CTFontGetSize(primary), nil)
        if (CTFontCopyFamilyName(emoji) as String) == "Apple Color Emoji" {
            regular.append(add(Face(font: emoji, isFallback: true, color: ColorState(font: emoji))))
        }
    }

    /// The face for `codepoint` (its index in `faces`) and the glyph there; nil when no font has it. A character the
    /// style's own face does not have is drawn as in the regular style: a regular glyph of a font already here is
    /// better than another font's bold.
    public func resolve(_ codepoint: UInt32, style: VTFontStyle = .regular,
                        presentation: VTPresentation? = nil) -> Resolved? {
        guard let index = faceIndex(for: codepoint, style: style, presentation: presentation),
              let glyph = Self.glyph(faces[index].font, codepoint) else { return nil }
        return Resolved(faceIndex: index, glyph: glyph)
    }

    /// The face alone, looked up once a character.
    func faceIndex(for codepoint: UInt32, style: VTFontStyle = .regular, presentation: VTPresentation? = nil) -> Int? {
        let key = Key(codepoint: codepoint, presentation: presentation, style: style)
        if let cached = cache[key] { return cached }
        let index = replacement(for: codepoint) ?? (style == .regular ? find(codepoint, presentation: presentation)
            : families.choices[style]?.isOff ?? false ? faceIndex(for: codepoint, presentation: presentation)
            : findStyled(codepoint, style, presentation: presentation))
        cache.updateValue(index, forKey: key)
        return index
    }

    /// Whether the engine draws `codepoint` itself: box drawing and the like, unless the user names a font for it.
    func drawsSprite(_ codepoint: UInt32) -> Bool { VTSprite.draws(codepoint) && replacement(for: codepoint) == nil }

    /// The face the user wants `codepoint` drawn with in every style (`getIndexCodepointOverride`); nil when there is
    /// none, or it is not installed or does not have it. Looked up once a character.
    func replacement(for codepoint: UInt32) -> Int? {
        if families.replacements.isEmpty { return nil }
        if let known = replaced[codepoint] { return known }
        let face = findReplacement(codepoint)
        replaced.updateValue(face, forKey: codepoint)
        return face
    }

    private func findReplacement(_ codepoint: UInt32) -> Int? {
        guard let family = families.replacements.last(where: { $0.characters.contains(codepoint) })?.family else { return nil }
        let index: Int?
        if let known = replacing[family] {
            index = known
        } else {
            index = family.isEmpty ? nil : Self.matching(family: family, style: .regular, size: points).first.map {
                // From now on it is asked for other characters too, before a fallback is looked for.
                var face = makeFallback($0)
                face.isFallback = false
                regular.append(add(face))
                return faces.count - 1
            }
            replacing.updateValue(index, forKey: family)
        }
        return index.flatMap { Self.glyph(faces[$0].font, codepoint) == nil ? nil : $0 }
    }

    /// Whether a face has `codepoint`, in `presentation` when one is given (`SharedGrid.hasCodepoint`).
    func has(_ codepoint: UInt32, face index: Int, presentation: VTPresentation? = nil) -> Bool {
        has(faces[index], codepoint, presentation.map { .explicit($0) } ?? .any)
    }

    private func findStyled(_ codepoint: UInt32, _ style: VTFontStyle, presentation: VTPresentation?) -> Int? {
        let mode = Self.mode(codepoint, presentation)
        if let face = styledFaces(style).faces.first(where: { has(faces[$0], codepoint, mode) }) { return face }
        if let face = builtInFace(style), has(faces[face], codepoint, mode) { return face }
        return faceIndex(for: codepoint, presentation: presentation)
    }

    /// The families' faces for `style`, found as `SharedGridSet.collection` finds them, else one made as
    /// `Collection.completeStyles` makes it, or the regular one when the user wants none made
    /// (`font-synthetic-style`); none when there is nothing to make it of.
    private func styledFaces(_ style: VTFontStyle) -> (faces: [Int], isReal: Bool) {
        if let known = styled[style] { return known }
        let choice = families.choices[style] ?? .init()
        let found = families[style].compactMap {
            Self.matching(family: $0, style: style, name: choice.name, size: points).first
                // A variable font may not say that it can be bold or italic.
                ?? (choice.variations.isEmpty ? nil : Self.matching(family: $0, style: .regular, name: choice.name, size: points).first)
        }
        var made: (faces: [Int], isReal: Bool) = ([], false)
        if !found.isEmpty {
            made = (found.map {
                let font = choice.applied(to: CTFontCreateWithFontDescriptor($0, CTFontGetSize(faces[0].font), nil))
                return add(Face(font: font, isFallback: false, color: ColorState(font: font)))
            }, true)
        } else if let base, !families.look.synthesized.contains(style) {
            made = ([base], false)
        } else if let base {
            switch style {
            case .regular: made = ([base], true)
            case .italic: made = ([add(Self.slanted(faces[base]))], false)
            case .bold: made = ([add(emboldened(faces[base]))], false)
            case .boldItalic:
                // From a real bold face when there is one, else from the italic one, real or made.
                let bold = styledFaces(.bold)
                made = ([add(bold.isReal ? Self.slanted(faces[bold.faces[0]])
                    : emboldened(faces[styledFaces(.italic).faces[0]]))], false)
            }
        }
        styled[style] = made
        return made
    }

    private func builtInFace(_ style: VTFontStyle) -> Int? {
        if let known = builtInStyled[style] { return known }
        let face = builtIn?.text(style).map { add(makeFallback($0)) }
        builtInStyled.updateValue(face, forKey: style)
        return face
    }

    private func add(_ face: Face) -> Int {
        faces.append(face)
        return faces.count - 1
    }

    /// `coretext.zig` `syntheticItalic`: slanted by about 15°.
    private static func slanted(_ face: Face) -> Face {
        var skew = CGAffineTransform(a: 1, b: 0, c: 0.267949, d: 1, tx: 0, ty: 0)
        let font = CTFontCreateCopyWithAttributes(face.font, 0, &skew, nil)
        return Face(font: font, isFallback: false, color: ColorState(font: font))
    }

    /// `coretext.zig` `syntheticBold`: a line wider with the size in points, at least a pixel.
    private func emboldened(_ face: Face) -> Face {
        var face = face
        face.syntheticBold = points.isFinite ? max(points / 14, 1) : 1
        return face
    }

    private enum Mode {
        case explicit(VTPresentation), byDefault(VTPresentation), any
    }

    private static func mode(_ codepoint: UInt32, _ presentation: VTPresentation?) -> Mode {
        presentation.map { .explicit($0) } ?? .byDefault(defaultPresentation(codepoint))
    }

    private func find(_ codepoint: UInt32, presentation: VTPresentation?) -> Int? {
        let mode = Self.mode(codepoint, presentation)
        if let index = collectionIndex(codepoint, mode) { return index }
        let wanted: VTPresentation
        switch mode {
        case .explicit(let p), .byDefault(let p): wanted = p
        case .any: wanted = .text
        }
        for found in discover(codepoint, faces[0].font, points) {
            // Without the character set the search used, or the face would have only that character.
            let descriptor = CTFontDescriptorCreateCopyWithAttributes(
                found, [kCTFontCharacterSetAttribute: kCFNull] as CFDictionary)
            let probe = CTFontCreateWithFontDescriptor(descriptor, 12, nil)
            // Discovery cannot ask for a presentation: the face's colour trait has to match.
            let isColor = CTFontGetSymbolicTraits(probe).contains(.traitColorGlyphs)
            guard isColor == (wanted == .emoji), Self.glyph(probe, codepoint) != nil else { continue }
            let face = add(makeFallback(descriptor))
            regular.append(face)
            return face
        }
        return collectionIndex(codepoint, .any)
    }

    /// The first face of the regular style that has `codepoint` in `mode`.
    private func collectionIndex(_ codepoint: UInt32, _ mode: Mode) -> Int? {
        regular.first { has(faces[$0], codepoint, mode) }
    }

    private func has(_ face: Face, _ codepoint: UInt32, _ mode: Mode) -> Bool {
        guard let glyph = Self.glyph(face.font, codepoint) else { return false }
        let wanted: VTPresentation
        switch mode {
        case .any: return true
        case .byDefault(let p):
            // The fonts asked for draw a character in either presentation; a fallback only in its own.
            guard face.isFallback else { return true }
            wanted = p
        case .explicit(let p): wanted = p
        }
        let isColor = face.color?.isColorGlyph(glyph) ?? false
        return isColor == (wanted == .emoji)
    }

    /// A fallback face at the primary's size scaled so the faces' ideograph widths match.
    private func makeFallback(_ descriptor: CTFontDescriptor) -> Face {
        let size = CTFontGetSize(faces[0].font)
        let unscaled = CTFontCreateWithFontDescriptor(descriptor, size, nil)
        let scale = Self.scaleFactor(primary: primaryMetrics, face: VTFaceMetrics(font: unscaled))
        let font = scale == 1 ? unscaled : CTFontCreateWithFontDescriptor(descriptor, size * CGFloat(scale), nil)
        return Face(font: font, isFallback: true, color: ColorState(font: font))
    }

    /// `Collection.scaleFactor` with `.ic_width`: the first metric the face itself gives, of ideograph width, x
    /// height and cap height, else the line height, compared in ems.
    static func scaleFactor(primary: VTFaceMetrics, face: VTFaceMetrics) -> Double {
        let p = 1 / primary.pxPerEm, f = 1 / face.pxPerEm
        let pair: (Double, Double)
        if face.icWidth == face.icWidthOrEstimate {
            pair = (primary.icWidthOrEstimate * p, face.icWidthOrEstimate * f)
        } else if face.exHeight == face.exHeightOrEstimate {
            pair = (primary.exHeightOrEstimate * p, face.exHeightOrEstimate * f)
        } else if face.capHeight == face.capHeightOrEstimate {
            pair = (primary.capHeightOrEstimate * p, face.capHeightOrEstimate * f)
        } else {
            pair = (primary.lineHeight * p, face.lineHeight * f)
        }
        let factor = pair.0 / pair.1
        return factor.isFinite && factor > 0 ? factor : 1
    }

    /// Emoji presentation by default (Unicode `Emoji_Presentation`).
    static func defaultPresentation(_ codepoint: UInt32) -> VTPresentation {
        guard let scalar = Unicode.Scalar(codepoint) else { return .text }
        return scalar.properties.isEmojiPresentation ? .emoji : .text
    }

    static func glyph(_ font: CTFont, _ codepoint: UInt32) -> CGGlyph? {
        guard let scalar = Unicode.Scalar(codepoint) else { return nil }
        var units = Array(String(Character(scalar)).utf16)
        var glyphs = [CGGlyph](repeating: 0, count: units.count)
        guard CTFontGetGlyphsForCharacters(font, &units, &glyphs, units.count) else { return nil }
        return glyphs[0]
    }

    // MARK: Discovery (font/discovery.zig, CoreText)

    /// Fallback candidates for `codepoint`, best first.
    static func discoverFallback(_ codepoint: UInt32, _ primary: CTFont, _ points: Double) -> [CTFontDescriptor] {
        if (0x4E00...0x9FFF).contains(codepoint), let pick = forString(codepoint, primary) { return [pick] }
        let found = matching(codepoint, size: points)
        if found.isEmpty { return forString(codepoint, primary).map { [$0] } ?? [] }
        return found
    }

    /// Every installed font with `codepoint`, ranked as `discovery.zig`'s `Score` ranks them for a regular,
    /// not necessarily monospaced face.
    static func matching(_ codepoint: UInt32, size: Double) -> [CTFontDescriptor] {
        guard let scalar = Unicode.Scalar(codepoint) else { return [] }
        var attributes: [CFString: Any] = [:]
        attributes[kCTFontCharacterSetAttribute] = CharacterSet(charactersIn: scalar...scalar)
        return matching(attributes, size: size) { Score(codepoint: codepoint, descriptor: $0) }
    }

    /// The installed fonts of `family` for `style`, best first; none when the family has no such face. With `name` the
    /// one the family calls so, whether it is bold or italic or not.
    static func matching(family: String, style: VTFontStyle, name: String? = nil, size: Double) -> [CTFontDescriptor] {
        var attributes: [CFString: Any] = [kCTFontFamilyNameAttribute: family]
        if let name { attributes[kCTFontStyleNameAttribute] = name }
        let style = name == nil ? style : .regular
        var traits = CTFontSymbolicTraits(rawValue: 0)
        if style.isBold { traits.insert(.traitBold) }
        if style.isItalic { traits.insert(.traitItalic) }
        if traits.rawValue != 0 {
            attributes[kCTFontTraitsAttribute] = [kCTFontSymbolicTrait: NSNumber(value: traits.rawValue)]
        }
        return matching(attributes, size: size) { Score(codepoint: nil, descriptor: $0, style: style, name: name) }
    }

    private static func matching(_ attributes: [CFString: Any], size: Double,
                                 score: (CTFontDescriptor) -> Score) -> [CTFontDescriptor] {
        var attributes = attributes
        if size.isFinite, size > 0 {
            attributes[kCTFontSizeAttribute] = NSNumber(value: Int32(min(size.rounded(), Double(Int32.max))))
        }
        let descriptor = CTFontDescriptorCreateWithAttributes(attributes as CFDictionary)
        let collection = CTFontCollectionCreateWithFontDescriptors([descriptor] as CFArray, nil)
        guard let list = CTFontCollectionCreateMatchingFontDescriptors(collection) as? [CTFontDescriptor] else {
            return []
        }
        let scored = list.map { (descriptor: $0, score: score($0)) }
        // Stable for equal scores (libghostty's sort is unstable; equal scores are fonts it does not tell apart).
        return scored.enumerated().sorted { a, b in
            a.element.score != b.element.score ? a.element.score > b.element.score : a.offset < b.offset
        }.map(\.element.descriptor)
    }

    /// Core Text's own pick for `codepoint` after the primary font; nil for LastResort.
    static func forString(_ codepoint: UInt32, _ primary: CTFont) -> CTFontDescriptor? {
        guard let scalar = Unicode.Scalar(codepoint) else { return nil }
        let string = String(Character(scalar)) as CFString
        let font = CTFontCreateForString(primary, string, CFRange(location: 0, length: CFStringGetLength(string)))
        guard (CTFontCopyPostScriptName(font) as String) != "LastResort" else { return nil }
        return CTFontCopyFontDescriptor(font)
    }

    /// `discovery.zig` `Score`: has the character, monospace, exact style, italic and bold
    /// matching, fuzzy style, glyph count — in that order of weight (packed into one integer there).
    struct Score: Comparable {
        var codepoint = false
        var monospace = false
        var exactStyle = false
        var italic = false
        var bold = false
        var fuzzyStyle: UInt8 = 0
        var glyphCount: UInt16 = 0

        static func < (a: Score, b: Score) -> Bool { a.packed < b.packed }

        var packed: UInt32 {
            var value = UInt32(glyphCount) | UInt32(fuzzyStyle) << 16
            if bold { value |= 1 << 24 }
            if italic { value |= 1 << 25 }
            if exactStyle { value |= 1 << 26 }
            if monospace { value |= 1 << 27 }
            if codepoint { value |= 1 << 28 }
            return value
        }

        /// `codepoint` nil: none is asked for.
        init(codepoint: UInt32?, descriptor: CTFontDescriptor, style wanted: VTFontStyle = .regular,
             name: String? = nil) {
            let font = CTFontCreateWithFontDescriptor(descriptor, 12, nil)
            glyphCount = UInt16(clamping: CTFontGetGlyphCount(font))
            self.codepoint = codepoint.map { VTFontResolver.glyph(font, $0) != nil } ?? false
            var symbolic = CTFontSymbolicTraits(rawValue: 0)
            if let traits = CTFontDescriptorCopyAttribute(descriptor, kCTFontTraitsAttribute) as? [CFString: Any],
               let number = traits[kCTFontSymbolicTrait] as? NSNumber {
                symbolic = CTFontSymbolicTraits(rawValue: number.uint32Value)
            }
            monospace = symbolic.contains(.traitMonoSpace)
            let (isBold, isItalic) = Self.boldItalic(font, symbolic)
            bold = isBold == wanted.isBold
            italic = isItalic == wanted.isItalic
            // libghostty copies the name into a 128-byte C string: a longer one counts as none.
            var style = CTFontDescriptorCopyAttribute(descriptor, kCTFontStyleNameAttribute) as? String ?? ""
            if style.utf8.count > 127 { style = "" }
            let desired: [String]
            switch wanted {
            case _ where name != nil: desired = [name!]
            case .regular: desired = ["regular", "upright"]
            case .bold: desired = ["bold", "upright"]
            case .italic: desired = ["italic", "regular", "oblique"]
            case .boldItalic: desired = ["bold italic", "bold", "italic", "oblique"]
            }
            exactStyle = style.caseInsensitiveCompare(desired[0]) == .orderedSame
            var fuzzy = style.utf8.count
            for s in desired where style.range(of: s, options: .caseInsensitive) != nil {
                fuzzy = max(fuzzy - s.utf8.count, 0)
            }
            fuzzyStyle = UInt8(255 - fuzzy)
        }

        /// Bold and italic from the traits, the `head` and `OS/2` tables and the variation axes.
        static func boldItalic(_ font: CTFont, _ symbolic: CTFontSymbolicTraits) -> (Bool, Bool) {
            var bold = symbolic.contains(.traitBold), italic = symbolic.contains(.traitItalic)
            if let head = CTFontCopyTable(font, CTFontTableTag(kCTFontTableHead), []) as Data?, head.count >= 54 {
                let macStyle = UInt16(head[head.startIndex + 44]) << 8 | UInt16(head[head.startIndex + 45])
                bold = bold || macStyle & 1 != 0
                italic = italic || macStyle & 2 != 0
            }
            if let os2 = CTFontCopyTable(font, CTFontTableTag(kCTFontTableOS2), []).map({ [UInt8]($0 as Data) }),
               VTFaceMetrics.OS2(os2) != nil {
                let selection = VTFaceMetrics.u16(os2, 62)
                italic = italic || selection & 1 != 0
                bold = bold || selection & (1 << 5) != 0
            }
            // By the axis's name, as libghostty compares it (not its tag).
            if let axes = CTFontCopyVariationAxes(font) as? [[CFString: Any]] {
                let values = CTFontCopyVariation(font) as? [NSNumber: NSNumber] ?? [:]
                var italSeen = false
                for axis in axes {
                    guard let id = axis[kCTFontVariationAxisIdentifierKey] as? NSNumber,
                          let name = axis[kCTFontVariationAxisNameKey] as? String else { continue }
                    let defaultValue = (axis[kCTFontVariationAxisDefaultValueKey] as? NSNumber)?.doubleValue ?? 0
                    let value = values[id]?.doubleValue ?? defaultValue
                    switch name {
                    case "wght": bold = value > 600
                    case "ital": italic = value > 0.5; italSeen = true
                    case "slnt" where !italSeen: italic = value <= -5
                    default: break
                    }
                }
            }
            return (bold, italic)
        }
    }

    // MARK: Colour glyphs (face/coretext.zig ColorState)

    /// Which glyphs a face draws in colour: all of them when it has an `sbix` table, else those in its `SVG ` table.
    /// Only for faces with the colour-glyphs trait.
    fileprivate struct ColorState {
        let sbix: Bool
        let svgRanges: [(UInt16, UInt16)]

        init?(font: CTFont) {
            guard CTFontGetSymbolicTraits(font).contains(.traitColorGlyphs) else { return nil }
            sbix = (CTFontCopyTable(font, CTFontTableTag(kCTFontTableSbix), []) as Data?).map { !$0.isEmpty } ?? false
            var ranges: [(UInt16, UInt16)] = []
            if let data = CTFontCopyTable(font, CTFontTableTag(0x5356_4720), []).map({ [UInt8]($0 as Data) }),
               data.count >= 6, VTFaceMetrics.u16(data, 0) == 0 {
                let offset = Int(VTFaceMetrics.u16(data, 2)) << 16 | Int(VTFaceMetrics.u16(data, 4))
                if offset + 2 <= data.count {
                    let count = Int(VTFaceMetrics.u16(data, offset))
                    for i in 0..<count {
                        let record = offset + 2 + i * 12
                        guard record + 12 <= data.count else { break }
                        ranges.append((VTFaceMetrics.u16(data, record), VTFaceMetrics.u16(data, record + 2)))
                    }
                }
            }
            svgRanges = ranges
        }

        func isColorGlyph(_ glyph: CGGlyph) -> Bool {
            if sbix { return true }
            var low = 0, high = svgRanges.count - 1
            while low <= high {
                let mid = (low + high) / 2
                if glyph < svgRanges[mid].0 { high = mid - 1 } else if glyph > svgRanges[mid].1 { low = mid + 1 } else {
                    return true
                }
            }
            return false
        }
    }
}
