import CoreGraphics
import Foundation

/// Branch drawing, U+F5D0–F60D (the git graph symbols of the Kitty/Ghostty private range), as libghostty's
/// `font/sprite/draw/branch.zig` draws them: lines, fading lines, the rounded corners of the box drawing, and nodes
/// (a circle, filled or outlined, with lines out of it).
enum VTSpriteBranch {
    struct Node {
        var up = false, right = false, down = false, left = false, filled = false
    }

    enum Edge { case top, left, bottom, right }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func draw(_ cp: UInt32, _ c: inout VTSpriteCanvas, _ m: VTFontMetrics) {
        func arcs(_ corners: VTSpriteBox.Corner...) { for corner in corners { VTSpriteBox.arc(m, &c, corner) } }
        switch cp {
        case 0xF5D0: c.hlineMiddle(m, .light)
        case 0xF5D1: c.vlineMiddle(m, .light)
        case 0xF5D2: fadingLine(m, &c, .right)
        case 0xF5D3: fadingLine(m, &c, .left)
        case 0xF5D4: fadingLine(m, &c, .bottom)
        case 0xF5D5: fadingLine(m, &c, .top)
        case 0xF5D6: arcs(.br)
        case 0xF5D7: arcs(.bl)
        case 0xF5D8: arcs(.tr)
        case 0xF5D9: arcs(.tl)
        case 0xF5DA: c.vlineMiddle(m, .light); arcs(.tr)
        case 0xF5DB: c.vlineMiddle(m, .light); arcs(.br)
        case 0xF5DC: arcs(.tr, .br)
        case 0xF5DD: c.vlineMiddle(m, .light); arcs(.tl)
        case 0xF5DE: c.vlineMiddle(m, .light); arcs(.bl)
        case 0xF5DF: arcs(.tl, .bl)
        case 0xF5E0: arcs(.bl); c.hlineMiddle(m, .light)
        case 0xF5E1: arcs(.br); c.hlineMiddle(m, .light)
        case 0xF5E2: arcs(.br, .bl)
        case 0xF5E3: arcs(.tl); c.hlineMiddle(m, .light)
        case 0xF5E4: arcs(.tr); c.hlineMiddle(m, .light)
        case 0xF5E5: arcs(.tr, .tl)
        case 0xF5E6: c.vlineMiddle(m, .light); arcs(.tl, .tr)
        case 0xF5E7: c.vlineMiddle(m, .light); arcs(.bl, .br)
        case 0xF5E8: c.hlineMiddle(m, .light); arcs(.bl, .tl)
        case 0xF5E9: c.hlineMiddle(m, .light); arcs(.tr, .br)
        case 0xF5EA: c.vlineMiddle(m, .light); arcs(.tl, .br)
        case 0xF5EB: c.vlineMiddle(m, .light); arcs(.tr, .bl)
        case 0xF5EC: c.hlineMiddle(m, .light); arcs(.tl, .br)
        case 0xF5ED: c.hlineMiddle(m, .light); arcs(.tr, .bl)
        case 0xF5EE...0xF60D:
            // Pairs, filled then outlined, in this order of lines.
            let shapes: [(up: Bool, right: Bool, down: Bool, left: Bool)] = [
                (false, false, false, false), (false, true, false, false), (false, false, false, true),
                (false, true, false, true), (false, false, true, false), (true, false, false, false),
                (true, false, true, false), (false, true, true, false), (false, false, true, true),
                (true, true, false, false), (true, false, false, true), (true, true, true, false),
                (true, false, true, true), (false, true, true, true), (true, true, false, true),
                (true, true, true, true),
            ]
            let index = Int(cp - 0xF5EE)
            let s = shapes[index / 2]
            node(m, &c, Node(up: s.up, right: s.right, down: s.down, left: s.left, filled: index % 2 == 0))
        default: break
        }
    }

    /// A circle in the middle of the cell, as large as fits, with lines from it to the edges asked for.
    static func node(_ m: VTFontMetrics, _ c: inout VTSpriteCanvas, _ node: Node) {
        let thickPx = VTSpriteThickness.light.pixels(m.boxThickness)
        let w = Double(m.cellWidth), h = Double(m.cellHeight), t = Double(thickPx)
        let hTop = max(m.cellHeight - thickPx, 0) / 2, hBottom = hTop + thickPx
        let vLeft = max(m.cellWidth - thickPx, 0) / 2, vRight = vLeft + thickPx
        let cx = Double(vLeft) + t / 2, cy = Double(hTop) + t / 2
        let r = min(min(cx, cy), min(w - cx, h - cy))
        if node.up { c.box(vLeft, 0, vRight, Int((cy - r + t / 2).rounded(.up))) }
        if node.right { c.box(Int((cx + r - t / 2).rounded(.down)), hTop, m.cellWidth, hBottom) }
        if node.down { c.box(vLeft, Int((cy + r - t / 2).rounded(.down)), vRight, m.cellHeight) }
        if node.left { c.box(0, hTop, Int((cx - r + t / 2).rounded(.up)), hBottom) }
        if node.filled {
            c.fill { path in
                path.addArc(center: CGPoint(x: cx, y: cy), radius: r, startAngle: 0, endAngle: 2 * .pi,
                            clockwise: false)
                path.closeSubpath()
            }
        } else {
            c.stroke(width: t) { path in
                path.addArc(center: CGPoint(x: cx, y: cy), radius: max(r - t / 2, 0), startAngle: 0,
                            endAngle: 2 * .pi, clockwise: false)
                path.closeSubpath()
            }
        }
    }

    /// A light line from full at one edge to nothing at the other (`to` is the edge where it is full… as
    /// libghostty names it: the line fades toward the opposite side).
    static func fadingLine(_ m: VTFontMetrics, _ c: inout VTSpriteCanvas, _ to: Edge) {
        let thickPx = VTSpriteThickness.light.pixels(m.boxThickness)
        let hTop = max(m.cellHeight - thickPx, 0) / 2, hBottom = hTop + thickPx
        let vLeft = max(m.cellWidth - thickPx, 0) / 2, vRight = vLeft + thickPx
        var color: Double = to == .top || to == .left ? 0 : 255
        let step: Double
        switch to {
        case .top: step = 255 / Double(m.cellHeight)
        case .bottom: step = -255 / Double(m.cellHeight)
        case .left: step = 255 / Double(m.cellWidth)
        case .right: step = -255 / Double(m.cellWidth)
        }
        func shade() -> UInt8 { UInt8(clamping: Int(color.rounded())) }
        switch to {
        case .top, .bottom:
            for y in 0..<m.cellHeight {
                for x in vLeft..<vRight { c.pixel(x, y, shade()) }
                color += step
            }
        case .left, .right:
            for x in 0..<m.cellWidth {
                for y in hTop..<hBottom { c.pixel(x, y, shade()) }
                color += step
            }
        }
    }
}
