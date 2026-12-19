import AppKit
import CmdsCore

/// Program output in the chat view with the colours it printed (#667, `ChatStyledText`), readable on the chat's
/// Light and Dark background:
/// - the 16 ANSI colours are macOS system colours (darker shades in Light, where terminal yellow and cyan fade);
///   black, white and grey are the label colours;
/// - a 256-colour or RGB colour too close to the background (contrast under 3:1) is darkened (Light) or lightened
///   (Dark) until it reads, keeping its hue;
/// - backgrounds are translucent, so the text over them stays readable; inverse text is the background colour on the
///   text colour; faint text is the tertiary label colour (or its colour at 60%).
enum ChatOutputText {
    static func attributed(_ text: String, font: NSFont, color: NSColor) -> NSAttributedString {
        let plain: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        guard ChatStyledText.needsParsing(text) else { return NSAttributedString(string: text, attributes: plain) }
        let bold = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
        let result = NSMutableAttributedString()
        let lines = ChatStyledText.segments(text)
        for (index, line) in lines.enumerated() {
            for segment in line {
                let attributes = segment.style.isPlain ? plain : self.attributes(segment.style, font: font, bold: bold, color: color)
                result.append(NSAttributedString(string: segment.text, attributes: attributes))
            }
            if index < lines.count - 1 { result.append(NSAttributedString(string: "\n", attributes: plain)) }
        }
        return result
    }

    private static func attributes(_ style: TerminalStyle, font: NSFont, bold: NSFont,
                                   color defaultColor: NSColor) -> [NSAttributedString.Key: Any] {
        let inverse = style.attributes.contains(.inverse)
        let (foreground, background) = style.colors(
            foreground: defaultColor, background: NSColor.textBackgroundColor, color: color,
            faint: { $0 == NSColor.secondaryLabelColor ? NSColor.tertiaryLabelColor : tint($0, 0.6) })
        var attributes: [NSAttributedString.Key: Any] = [
            .font: style.attributes.contains(.bold) ? bold : font, .foregroundColor: foreground,
        ]
        // Inverse: the swapped text colour is the background, drawn solid (translucent, the text over it would vanish).
        if let background {
            attributes[.backgroundColor] = inverse ? (background == defaultColor ? NSColor.labelColor : background)
                : tint(background, backgroundOpacity)
        }
        if style.attributes.contains(.underline) { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if style.attributes.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if style.attributes.contains(.italic) { attributes[.obliqueness] = 0.18 }
        return attributes
    }

    static let backgroundOpacity = 0.3

    /// `dynamicAlpha`, made once per colour and alpha: a text rendered again (a resize) gets the same colour objects,
    /// so it still equals the one shown and is not set again (`ChatReplyField`).
    private static func tint(_ base: NSColor, _ alpha: CGFloat) -> NSColor {
        tintLock.lock()
        defer { tintLock.unlock() }
        let key = TintKey(base: ObjectIdentifier(base), alpha: alpha)
        // The entry keeps its base alive, so its identifier is not another colour's.
        if let entry = tints[key], entry.base === base { return entry.tint }
        if tints.count >= 512 { tints.removeAll() }
        let tint = base.dynamicAlpha(alpha)
        tints[key] = (base, tint)
        return tint
    }

    private struct TintKey: Hashable {
        let base: ObjectIdentifier
        let alpha: CGFloat
    }

    nonisolated(unsafe) private static var tints: [TintKey: (base: NSColor, tint: NSColor)] = [:]
    private static let tintLock = NSLock()

    /// A terminal colour as the chat draws it (resolves per appearance).
    static func color(_ color: TerminalColor) -> NSColor {
        if case .palette(let index) = color, index < 16 { return ansi[Int(index)] }
        let rgb = TerminalPalette.rgb(color)
        let (r, g, b) = (Double(rgb.r) / 255, Double(rgb.g) / 255, Double(rgb.b) / 255)
        return NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            // The chat's background (textBackgroundColor): white, or about #1E1E1E.
            let background = dark ? luminance(0.118, 0.118, 0.118) : 1
            // Towards black (Light) or white (Dark) in steps until it reads.
            var (cr, cg, cb) = (r, g, b)
            let target = dark ? 1.0 : 0.0
            for _ in 0..<10 {
                let own = luminance(cr, cg, cb)
                if (max(own, background) + 0.05) / (min(own, background) + 0.05) >= minimumContrast { break }
                (cr, cg, cb) = (cr + (target - cr) * 0.2, cg + (target - cg) * 0.2, cb + (target - cb) * 0.2)
            }
            return NSColor(srgbRed: cr, green: cg, blue: cb, alpha: 1)
        }
    }

    static let minimumContrast = 3.0

    /// WCAG relative luminance of an sRGB colour.
    static func luminance(_ r: Double, _ g: Double, _ b: Double) -> Double {
        func linear(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    private static func shade(light: Int, dark: NSColor) -> NSColor {
        let lightColor = NSColor(srgbRed: Double(light >> 16 & 0xFF) / 255, green: Double(light >> 8 & 0xFF) / 255,
                                 blue: Double(light & 0xFF) / 255, alpha: 1)
        return NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : lightColor }
    }

    /// 0 black, 1 red, 2 green, 3 yellow, 4 blue, 5 magenta, 6 cyan, 7 white, then their bright forms.
    private static let ansi: [NSColor] = {
        let red = NSColor.systemRed, green = shade(light: 0x1A7F37, dark: .systemGreen)
        let yellow = shade(light: 0x9A6700, dark: .systemYellow), blue = NSColor.systemBlue
        let magenta = NSColor.systemPurple, cyan = shade(light: 0x0E7C86, dark: .systemCyan)
        return [.labelColor, red, green, yellow, blue, magenta, cyan, .secondaryLabelColor,
                .secondaryLabelColor, red, green, yellow, blue, magenta, cyan, .labelColor]
    }()
}
