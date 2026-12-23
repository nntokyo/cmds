import Foundation

/// How the fonts are drawn, from the user's Ghostty config: `font-feature`, `font-synthetic-style`, `font-thicken`,
/// `font-shaping-break` and the `adjust-` keys.
public struct VTFontLook: Hashable, Sendable {
    /// An OpenType feature and its value, 0: off.
    struct Feature: Hashable, Sendable {
        var tag: String
        var value: UInt32
    }

    /// A change of a size: `20%` makes it a fifth larger, `2` two pixels.
    enum Change: Hashable, Sendable {
        case factor(Double)
        case pixels(Int)

        init?(_ value: String) {
            if value.last == "%" {
                guard let percent = VTUserConfig.number(String(value.dropLast())), percent.isFinite else { return nil }
                self = .factor(max(1 + percent / 100, 0))
            } else {
                guard let pixels = VTUserConfig.digits(value).flatMap({ Int32($0) }) else { return nil }
                self = .pixels(Int(pixels))
            }
        }
    }

    /// What the `adjust-` keys change, in the order they take effect: a percentage of the baseline or the overline's
    /// place is of what it was before the cell's height changed, one of the other lines' places of what it is then.
    /// (libghostty's order, given by its hash table.)
    enum Metric: String, CaseIterable, Sendable {
        case baseline = "adjust-font-baseline", overlinePosition = "adjust-overline-position"
        case cellWidth = "adjust-cell-width", cellHeight = "adjust-cell-height"
        case underlinePosition = "adjust-underline-position", underlineThickness = "adjust-underline-thickness"
        case strikethroughPosition = "adjust-strikethrough-position", strikethroughThickness = "adjust-strikethrough-thickness"
        case overlineThickness = "adjust-overline-thickness"
        case cursorThickness = "adjust-cursor-thickness", cursorHeight = "adjust-cursor-height"
        case boxThickness = "adjust-box-thickness", iconHeight = "adjust-icon-height"
    }

    var features: [Feature] = []
    var changes: [Metric: Change] = [:]
    /// The styles made of the regular face when the families have none.
    var synthesized: Set<VTFontStyle> = [.bold, .italic, .boldItalic]
    /// `font-thicken`
    var thickens = false
    /// `font-thicken-strength`: 0 thickens least.
    var strength: UInt8 = 255
    /// No ligature over the cursor.
    var breaksAtCursor = true

    public init() {}

    // MARK: Parsing

    /// `font-feature`: features with commas between, as HarfBuzz writes them ("-calt", "ss01 on", "'cv01' = 2").
    /// Wrong ones are left out.
    static func features(_ value: String) -> [Feature] {
        value.utf8.split(separator: UInt8(ascii: ","), omittingEmptySubsequences: false).compactMap { feature(Array($0)) }
    }

    private static func feature(_ text: [UInt8]) -> Feature? {
        func isBlank(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x09 }
        func isQuote(_ byte: UInt8) -> Bool { byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") }
        var rest = text.drop(while: isBlank)
        var value: UInt32?
        if let sign = rest.first, sign == UInt8(ascii: "+") || sign == UInt8(ascii: "-") {
            value = sign == UInt8(ascii: "+") ? 1 : 0
            rest.removeFirst()
        }
        // Quotes count for nothing, also inside.
        var tag: [UInt8] = []
        while tag.count < 4 {
            guard let byte = rest.popFirst() else { return nil }
            if !isQuote(byte) { tag.append(byte) }
        }
        guard tag.allSatisfy({ (0x20...0x7E).contains($0) }) else { return nil }
        let name = String(decoding: tag, as: UTF8.self)
        var word = rest.drop { isBlank($0) || isQuote($0) }
        if value != nil { return word.isEmpty ? Feature(tag: name, value: value!) : nil }
        while let byte = word.first, isBlank(byte) || isQuote(byte) || byte == UInt8(ascii: "=") { word.removeFirst() }
        if word.isEmpty { return Feature(tag: name, value: 1) }
        // Blanks may follow a word, but not a number.
        let text = String(decoding: word, as: UTF8.self)
        switch text.trimmingCharacters(in: VTUserConfig.blanks).lowercased() {
        case "on": return Feature(tag: name, value: 1)
        case "off": return Feature(tag: name, value: 0)
        default: return word.allSatisfy { (0x30...0x39).contains($0) } ? UInt32(text).map { Feature(tag: name, value: $0) } : nil
        }
    }

    /// `font-synthetic-style`: `true`, `false`, or `no-bold`, `no-italic`, `no-bold-italic` with commas between.
    static func synthesized(_ value: String) -> Set<VTFontStyle>? {
        let styles: [String: VTFontStyle] = ["bold": .bold, "italic": .italic, "bold-italic": .boldItalic]
        return VTUserConfig.flags(value, Array(styles.keys)).map { on in Set(styles.filter { on[$0.key] ?? true }.values) }
    }
}

extension VTFontMetrics {
    /// With the changes of the user's config (`Metrics.apply`).
    func changed(_ changes: [VTFontLook.Metric: VTFontLook.Change]) -> VTFontMetrics {
        var new = self
        for metric in VTFontLook.Metric.allCases {
            guard let change = changes[metric] else { continue }
            switch metric {
            case .cellWidth: new.cellWidth = max(change.applied(to: cellWidth), 1)
            case .cellHeight: new.setCellHeight(max(change.applied(to: cellHeight), 1))
            case .baseline: new.cellBaseline = max(change.applied(to: new.cellBaseline), 0)
            case .underlinePosition: new.underlinePosition = max(change.applied(to: new.underlinePosition), 0)
            case .underlineThickness: new.underlineThickness = max(change.applied(to: underlineThickness), 1)
            case .strikethroughPosition: new.strikethroughPosition = max(change.applied(to: new.strikethroughPosition), 0)
            case .strikethroughThickness: new.strikethroughThickness = max(change.applied(to: strikethroughThickness), 1)
            // It may be above the cell.
            case .overlinePosition: new.overlinePosition = change.applied(to: new.overlinePosition)
            case .overlineThickness: new.overlineThickness = max(change.applied(to: overlineThickness), 1)
            case .cursorThickness: new.cursorThickness = max(change.applied(to: cursorThickness), 1)
            case .cursorHeight: new.cursorHeight = max(change.applied(to: cursorHeight), 1)
            case .boxThickness: new.boxThickness = max(change.applied(to: boxThickness), 1)
            case .iconHeight:
                new.iconHeight = max(change.applied(to: iconHeight), 1)
                new.iconHeightSingle = max(change.applied(to: iconHeightSingle), 1)
            }
        }
        return new
    }

    /// The text stays in the middle; an odd pixel goes to the side the face is further from.
    private mutating func setCellHeight(_ height: Int) {
        let half = Double(height - cellHeight) / 2, isHigh = faceY > (Double(cellHeight) - faceHeight) / 2
        let top = Int(half.rounded(isHigh ? .up : .down)), bottom = Int(half.rounded(isHigh ? .down : .up))
        cellHeight = height
        cellBaseline = max(cellBaseline + bottom, 0)
        faceY += Double(bottom)
        underlinePosition = max(underlinePosition + top, 0)
        strikethroughPosition = max(strikethroughPosition + top, 0)
        overlinePosition += top
    }
}

extension VTFontLook.Change {
    /// Within ±2^20, as all metrics.
    fileprivate func applied(to size: Double) -> Double {
        let new = switch self {
        case .factor(let factor): size * factor
        case .pixels(let pixels): size + Double(pixels)
        }
        return min(max(new, -1_048_576), 1_048_576)
    }

    fileprivate func applied(to size: Int) -> Int { Int(applied(to: Double(size)).rounded()) }
}
