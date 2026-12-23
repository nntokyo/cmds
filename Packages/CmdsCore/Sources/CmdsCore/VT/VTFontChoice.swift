import CoreText
import Foundation

/// The face of a family for one style, from the user's Ghostty config: `font-style` and `font-variation`, and those
/// for bold, italic and bold italic.
struct VTFontChoice: Hashable, Sendable {
    /// An axis of a variable font and where to set it.
    struct Variation: Hashable, Sendable {
        var axis: UInt32
        var value: Double
    }

    /// The name the font gives the style ("Heavy"); nil: the best one.
    var name: String?
    /// The regular style is used instead. Nothing for the regular style itself.
    var isOff = false
    var variations: [Variation] = []

    mutating func setStyle(_ value: String?) {
        guard let value else { return }
        isOff = value == "false"
        name = ["", "false", "default"].contains(value) ? nil : value
    }

    mutating func addVariation(_ value: String?) {
        guard let value else { return }
        if value.isEmpty { return variations = [] }
        // `wght=650`
        let parts = value.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: VTUserConfig.blanks)
        }
        guard parts.count == 2, parts[0].utf8.count == 4, let number = VTUserConfig.number(parts[1]), number.isFinite
        else { return }
        variations.append(.init(axis: parts[0].utf8.reduce(0) { $0 << 8 | UInt32($1) }, value: number))
    }

    /// `font` with the variations (`coretext.zig` `setVariations`).
    func applied(to font: CTFont) -> CTFont {
        if variations.isEmpty { return font }
        let descriptor = variations.reduce(CTFontCopyFontDescriptor(font)) {
            CTFontDescriptorCreateCopyWithVariation($0, NSNumber(value: $1.axis), $1.value)
        }
        return CTFontCreateCopyWithAttributes(font, 0, nil, descriptor)
    }
}

/// Characters drawn with a family of their own (`font-codepoint-map`).
struct VTFontReplacement: Hashable, Sendable {
    var characters: ClosedRange<UInt32>
    var family: String

    /// `U+E0A0-U+E0A3,U+F101=Family`; what comes before a mistake counts, as in Ghostty.
    static func parse(_ value: String) -> [VTFontReplacement] {
        let parts = value.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: VTUserConfig.blanks)
        }
        guard parts.count == 2 else { return [] }
        var found: [VTFontReplacement] = []
        var rest = Substring(parts[0])
        func skipBlanks() { rest = rest.drop { $0 == " " || $0 == "\t" } }
        func codepoint() -> UInt32? {
            guard rest.hasPrefix("U+") else { return nil }
            let digits = rest.dropFirst(2).prefix { $0.isASCII && $0.isHexDigit }
            rest = rest.dropFirst(2 + digits.count)
            return UInt32(digits, radix: 16).flatMap { $0 <= 0x1F_FFFF ? $0 : nil }
        }
        while !rest.isEmpty {
            guard let first = codepoint() else { break }
            skipBlanks()
            var last = first
            let isRange = rest.first == "-"
            if isRange {
                rest.removeFirst()
                skipBlanks()
                guard let end = codepoint(), end >= first else { break }
                last = end
                skipBlanks()
            }
            if !rest.isEmpty {
                guard rest.removeFirst() == "," else { break }
                skipBlanks()
                if rest.isEmpty, !isRange { break }
            }
            found.append(.init(characters: first...last, family: parts[1]))
        }
        return found
    }
}
