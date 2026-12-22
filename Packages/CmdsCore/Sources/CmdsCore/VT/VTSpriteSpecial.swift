import CoreGraphics
import Foundation

/// The decorations and cursors libghostty draws as sprites (`font/sprite.zig` `Sprite`, drawn by
/// `font/sprite/draw/special.zig`): underlines in their five styles, strikethrough, overline, and the block,
/// hollow, bar and underline cursors.
public enum VTSpecialSprite: CaseIterable, Sendable {
    case underline, underlineDouble, underlineDotted, underlineDashed, underlineCurly
    case strikethrough, overline
    case cursorRect, cursorHollowRect, cursorBar, cursorUnderline

    /// The line of a cell's underline style; nil for none.
    public init?(_ underline: VTStyle.Underline) {
        switch underline {
        case .none: return nil
        case .single: self = .underline
        case .double: self = .underlineDouble
        case .curly: self = .underlineCurly
        case .dotted: self = .underlineDotted
        case .dashed: self = .underlineDashed
        }
    }

    var isCursor: Bool { isCursorBox || self == .cursorUnderline }
    var isCursorBox: Bool { self == .cursorRect || self == .cursorHollowRect || self == .cursorBar }
}

extension VTSprite {
    /// `sprite` over `cells` cells of `metrics`, with a quarter of the size as padding. The block, hollow and bar
    /// cursors are `cursorHeight` tall, the rest a cell.
    public static func render(_ sprite: VTSpecialSprite, metrics m: VTFontMetrics, cells: Int = 1) -> VTSpriteCanvas {
        let width = min(max(m.cellWidth, 0) * min(max(cells, 1), 16), 4096)
        let height = min(max(sprite.isCursorBox ? m.cursorHeight : m.cellHeight, 0), 4096)
        var c = VTSpriteCanvas(width: width, height: height, paddingX: width / 4, paddingY: height / 4)
        // Positions are kept inside the bottom padding, as `@min(position, height + padding - thickness)`.
        // libghostty's positions are unsigned: never above the cell's top.
        func lowest(_ position: Int, _ thickness: Int) -> Int {
            min(max(position, 0), max(height + c.paddingY - thickness, 0))
        }
        switch sprite {
        case .underline:
            c.rect(x: 0, y: lowest(m.underlinePosition, m.underlineThickness), width: width, height: m.underlineThickness)
        case .underlineDouble:
            let y = lowest(m.underlinePosition, 2 * m.underlineThickness)
            c.rect(x: 0, y: max(y - m.underlineThickness, 0), width: width, height: m.underlineThickness)
            c.rect(x: 0, y: y + m.underlineThickness, width: width, height: m.underlineThickness)
        case .underlineDotted:
            dotted(&c, m, width: width, height: height)
        case .underlineDashed:
            let y = lowest(m.underlinePosition, m.underlineThickness)
            let dash = width / 3 + 1, count = width / dash + 1
            for i in stride(from: 0, to: count, by: 2) {
                c.rect(x: i * dash, y: y, width: dash, height: m.underlineThickness)
            }
        case .underlineCurly:
            curly(&c, m, width: width, height: height)
        case .strikethrough:
            c.rect(x: 0, y: m.strikethroughPosition, width: width, height: m.strikethroughThickness)
        case .overline:
            c.rect(x: 0, y: max(m.overlinePosition, -c.paddingY), width: width, height: m.overlineThickness)
        case .cursorRect:
            c.rect(x: 0, y: 0, width: width, height: height)
        case .cursorHollowRect:
            c.rect(x: 0, y: 0, width: width, height: height)
            let t = m.cursorThickness
            c.rect(x: t, y: t, width: max(width - 2 * t, 0), height: max(height - 2 * t, 0), 0)
        case .cursorBar:
            c.rect(x: -((m.cursorThickness + 1) / 2), y: 0, width: m.cursorThickness, height: height)
        case .cursorUnderline:
            c.rect(x: 0, y: lowest(m.underlinePosition, m.underlineThickness), width: width, height: m.cursorThickness)
        }
        return c
    }

    /// Round dots of radius thickness/√2 along the underline, as many as fit at about four radii apart.
    static func dotted(_ c: inout VTSpriteCanvas, _ m: VTFontMetrics, width: Int, height: Int) {
        let w = Double(width), h = Double(height), thick = Double(m.underlineThickness)
        let radius = 0.5.squareRoot() * thick
        guard radius > 0 else { return }
        let y = min(Double(m.underlinePosition) + 0.5 * thick, h + Double(c.paddingY) - radius.rounded(.up))
        let count = max(min((w / (4 * radius)).rounded(.up), (w / (3 * radius)).rounded(.down),
                            (w / (2 * radius + 1)).rounded(.down)), 1)
        var x = (w / count) / 2
        c.fill { path in
            for _ in 0..<Int(count) {
                path.addArc(center: CGPoint(x: x, y: y), radius: radius, startAngle: 0, endAngle: 2 * .pi,
                            clockwise: false)
                path.closeSubpath()
                x += w / count
            }
        }
    }

    /// One wave across the cell (two cubic curves, round caps), its amplitude the width over π, kept inside the
    /// bottom padding.
    static func curly(_ c: inout VTSpriteCanvas, _ m: VTFontMetrics, width: Int, height: Int) {
        let w = Double(width), h = Double(height), lineWidth = Double(m.underlineThickness)
        let amplitude = w / .pi
        let top = min(Double(m.underlinePosition), h + Double(c.paddingY) - amplitude - lineWidth)
        let bottom = top + amplitude, r = 0.4, center = 0.5 * w
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: bottom))
        path.addCurve(to: CGPoint(x: center, y: top), control1: CGPoint(x: center * r, y: bottom),
                      control2: CGPoint(x: center - center * r, y: top))
        path.addCurve(to: CGPoint(x: w, y: bottom), control1: CGPoint(x: center + center * r, y: top),
                      control2: CGPoint(x: w - center * r, y: bottom))
        c.stroke(width: lineWidth, cap: .round) { $0.addPath(path) }
    }
}
