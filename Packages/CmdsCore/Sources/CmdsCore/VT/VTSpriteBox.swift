import CoreGraphics
import Foundation

/// Box drawing, U+2500–257F, as libghostty's `font/sprite/draw/box.zig` draws it.
enum VTSpriteBox {
    enum Style { case none, light, heavy, double }

    struct Lines {
        var up = Style.none, right = Style.none, down = Style.none, left = Style.none
    }

    enum Corner { case tl, tr, bl, br }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func draw(_ cp: UInt32, _ c: inout VTSpriteCanvas, _ m: VTFontMetrics) {
        let light = VTSpriteThickness.light.pixels(m.boxThickness)
        let heavy = VTSpriteThickness.heavy.pixels(m.boxThickness)
        func lines(up: Style = .none, right: Style = .none, down: Style = .none, left: Style = .none) {
            linesChar(m, &c, Lines(up: up, right: right, down: down, left: left))
        }
        switch cp {
        case 0x2500: lines(right: .light, left: .light)
        case 0x2501: lines(right: .heavy, left: .heavy)
        case 0x2502: lines(up: .light, down: .light)
        case 0x2503: lines(up: .heavy, down: .heavy)
        case 0x2504: dashHorizontal(m, &c, 3, light, max(4, light))
        case 0x2505: dashHorizontal(m, &c, 3, heavy, max(4, light))
        case 0x2506: dashVertical(m, &c, 3, light, max(4, light))
        case 0x2507: dashVertical(m, &c, 3, heavy, max(4, light))
        case 0x2508: dashHorizontal(m, &c, 4, light, max(4, light))
        case 0x2509: dashHorizontal(m, &c, 4, heavy, max(4, light))
        case 0x250A: dashVertical(m, &c, 4, light, max(4, light))
        case 0x250B: dashVertical(m, &c, 4, heavy, max(4, light))
        case 0x250C: lines(right: .light, down: .light)
        case 0x250D: lines(right: .heavy, down: .light)
        case 0x250E: lines(right: .light, down: .heavy)
        case 0x250F: lines(right: .heavy, down: .heavy)
        case 0x2510: lines(down: .light, left: .light)
        case 0x2511: lines(down: .light, left: .heavy)
        case 0x2512: lines(down: .heavy, left: .light)
        case 0x2513: lines(down: .heavy, left: .heavy)
        case 0x2514: lines(up: .light, right: .light)
        case 0x2515: lines(up: .light, right: .heavy)
        case 0x2516: lines(up: .heavy, right: .light)
        case 0x2517: lines(up: .heavy, right: .heavy)
        case 0x2518: lines(up: .light, left: .light)
        case 0x2519: lines(up: .light, left: .heavy)
        case 0x251A: lines(up: .heavy, left: .light)
        case 0x251B: lines(up: .heavy, left: .heavy)
        case 0x251C: lines(up: .light, right: .light, down: .light)
        case 0x251D: lines(up: .light, right: .heavy, down: .light)
        case 0x251E: lines(up: .heavy, right: .light, down: .light)
        case 0x251F: lines(up: .light, right: .light, down: .heavy)
        case 0x2520: lines(up: .heavy, right: .light, down: .heavy)
        case 0x2521: lines(up: .heavy, right: .heavy, down: .light)
        case 0x2522: lines(up: .light, right: .heavy, down: .heavy)
        case 0x2523: lines(up: .heavy, right: .heavy, down: .heavy)
        case 0x2524: lines(up: .light, down: .light, left: .light)
        case 0x2525: lines(up: .light, down: .light, left: .heavy)
        case 0x2526: lines(up: .heavy, down: .light, left: .light)
        case 0x2527: lines(up: .light, down: .heavy, left: .light)
        case 0x2528: lines(up: .heavy, down: .heavy, left: .light)
        case 0x2529: lines(up: .heavy, down: .light, left: .heavy)
        case 0x252A: lines(up: .light, down: .heavy, left: .heavy)
        case 0x252B: lines(up: .heavy, down: .heavy, left: .heavy)
        case 0x252C: lines(right: .light, down: .light, left: .light)
        case 0x252D: lines(right: .light, down: .light, left: .heavy)
        case 0x252E: lines(right: .heavy, down: .light, left: .light)
        case 0x252F: lines(right: .heavy, down: .light, left: .heavy)
        case 0x2530: lines(right: .light, down: .heavy, left: .light)
        case 0x2531: lines(right: .light, down: .heavy, left: .heavy)
        case 0x2532: lines(right: .heavy, down: .heavy, left: .light)
        case 0x2533: lines(right: .heavy, down: .heavy, left: .heavy)
        case 0x2534: lines(up: .light, right: .light, left: .light)
        case 0x2535: lines(up: .light, right: .light, left: .heavy)
        case 0x2536: lines(up: .light, right: .heavy, left: .light)
        case 0x2537: lines(up: .light, right: .heavy, left: .heavy)
        case 0x2538: lines(up: .heavy, right: .light, left: .light)
        case 0x2539: lines(up: .heavy, right: .light, left: .heavy)
        case 0x253A: lines(up: .heavy, right: .heavy, left: .light)
        case 0x253B: lines(up: .heavy, right: .heavy, left: .heavy)
        case 0x253C: lines(up: .light, right: .light, down: .light, left: .light)
        case 0x253D: lines(up: .light, right: .light, down: .light, left: .heavy)
        case 0x253E: lines(up: .light, right: .heavy, down: .light, left: .light)
        case 0x253F: lines(up: .light, right: .heavy, down: .light, left: .heavy)
        case 0x2540: lines(up: .heavy, right: .light, down: .light, left: .light)
        case 0x2541: lines(up: .light, right: .light, down: .heavy, left: .light)
        case 0x2542: lines(up: .heavy, right: .light, down: .heavy, left: .light)
        case 0x2543: lines(up: .heavy, right: .light, down: .light, left: .heavy)
        case 0x2544: lines(up: .heavy, right: .heavy, down: .light, left: .light)
        case 0x2545: lines(up: .light, right: .light, down: .heavy, left: .heavy)
        case 0x2546: lines(up: .light, right: .heavy, down: .heavy, left: .light)
        case 0x2547: lines(up: .heavy, right: .heavy, down: .light, left: .heavy)
        case 0x2548: lines(up: .light, right: .heavy, down: .heavy, left: .heavy)
        case 0x2549: lines(up: .heavy, right: .light, down: .heavy, left: .heavy)
        case 0x254A: lines(up: .heavy, right: .heavy, down: .heavy, left: .light)
        case 0x254B: lines(up: .heavy, right: .heavy, down: .heavy, left: .heavy)
        case 0x254C: dashHorizontal(m, &c, 2, light, light)
        case 0x254D: dashHorizontal(m, &c, 2, heavy, heavy)
        case 0x254E: dashVertical(m, &c, 2, light, heavy)
        case 0x254F: dashVertical(m, &c, 2, heavy, heavy)
        case 0x2550: lines(right: .double, left: .double)
        case 0x2551: lines(up: .double, down: .double)
        case 0x2552: lines(right: .double, down: .light)
        case 0x2553: lines(right: .light, down: .double)
        case 0x2554: lines(right: .double, down: .double)
        case 0x2555: lines(down: .light, left: .double)
        case 0x2556: lines(down: .double, left: .light)
        case 0x2557: lines(down: .double, left: .double)
        case 0x2558: lines(up: .light, right: .double)
        case 0x2559: lines(up: .double, right: .light)
        case 0x255A: lines(up: .double, right: .double)
        case 0x255B: lines(up: .light, left: .double)
        case 0x255C: lines(up: .double, left: .light)
        case 0x255D: lines(up: .double, left: .double)
        case 0x255E: lines(up: .light, right: .double, down: .light)
        case 0x255F: lines(up: .double, right: .light, down: .double)
        case 0x2560: lines(up: .double, right: .double, down: .double)
        case 0x2561: lines(up: .light, down: .light, left: .double)
        case 0x2562: lines(up: .double, down: .double, left: .light)
        case 0x2563: lines(up: .double, down: .double, left: .double)
        case 0x2564: lines(right: .double, down: .light, left: .double)
        case 0x2565: lines(right: .light, down: .double, left: .light)
        case 0x2566: lines(right: .double, down: .double, left: .double)
        case 0x2567: lines(up: .light, right: .double, left: .double)
        case 0x2568: lines(up: .double, right: .light, left: .light)
        case 0x2569: lines(up: .double, right: .double, left: .double)
        case 0x256A: lines(up: .light, right: .double, down: .light, left: .double)
        case 0x256B: lines(up: .double, right: .light, down: .double, left: .light)
        case 0x256C: lines(up: .double, right: .double, down: .double, left: .double)
        case 0x256D: arc(m, &c, .br)
        case 0x256E: arc(m, &c, .bl)
        case 0x256F: arc(m, &c, .tl)
        case 0x2570: arc(m, &c, .tr)
        case 0x2571: diagonal(m, &c, fromUpperRight: true)
        case 0x2572: diagonal(m, &c, fromUpperRight: false)
        case 0x2573:
            diagonal(m, &c, fromUpperRight: true)
            diagonal(m, &c, fromUpperRight: false)
        case 0x2574: lines(left: .light)
        case 0x2575: lines(up: .light)
        case 0x2576: lines(right: .light)
        case 0x2577: lines(down: .light)
        case 0x2578: lines(left: .heavy)
        case 0x2579: lines(up: .heavy)
        case 0x257A: lines(right: .heavy)
        case 0x257B: lines(down: .heavy)
        case 0x257C: lines(right: .heavy, left: .light)
        case 0x257D: lines(up: .light, down: .heavy)
        case 0x257E: lines(right: .light, left: .heavy)
        case 0x257F: lines(up: .heavy, down: .light)
        default: break
        }
    }

    /// Lines from the middle of the cell to its edges, joined as `linesChar` joins them.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func linesChar(_ m: VTFontMetrics, _ c: inout VTSpriteCanvas, _ l: Lines) {
        let lightPx = VTSpriteThickness.light.pixels(m.boxThickness)
        let heavyPx = VTSpriteThickness.heavy.pixels(m.boxThickness)
        let w = m.cellWidth, h = m.cellHeight
        let hLightTop = max(h - lightPx, 0) / 2, hLightBottom = hLightTop + lightPx
        let hHeavyTop = max(h - heavyPx, 0) / 2, hHeavyBottom = hHeavyTop + heavyPx
        let hDoubleTop = max(hLightTop - lightPx, 0), hDoubleBottom = hLightBottom + lightPx
        let vLightLeft = max(w - lightPx, 0) / 2, vLightRight = vLightLeft + lightPx
        let vHeavyLeft = max(w - heavyPx, 0) / 2, vHeavyRight = vHeavyLeft + heavyPx
        let vDoubleLeft = max(vLightLeft - lightPx, 0), vDoubleRight = vLightRight + lightPx

        let upBottom: Int
        if l.left == .heavy || l.right == .heavy {
            upBottom = hHeavyBottom
        } else if l.left != l.right || l.down == l.up {
            upBottom = l.left == .double || l.right == .double ? hDoubleBottom : hLightBottom
        } else if l.left == .none && l.right == .none {
            upBottom = hLightBottom
        } else {
            upBottom = hLightTop
        }
        let downTop: Int
        if l.left == .heavy || l.right == .heavy {
            downTop = hHeavyTop
        } else if l.left != l.right || l.up == l.down {
            downTop = l.left == .double || l.right == .double ? hDoubleTop : hLightTop
        } else if l.left == .none && l.right == .none {
            downTop = hLightTop
        } else {
            downTop = hLightBottom
        }
        let leftRight: Int
        if l.up == .heavy || l.down == .heavy {
            leftRight = vHeavyRight
        } else if l.up != l.down || l.left == l.right {
            leftRight = l.up == .double || l.down == .double ? vDoubleRight : vLightRight
        } else if l.up == .none && l.down == .none {
            leftRight = vLightRight
        } else {
            leftRight = vLightLeft
        }
        let rightLeft: Int
        if l.up == .heavy || l.down == .heavy {
            rightLeft = vHeavyLeft
        } else if l.up != l.down || l.right == l.left {
            rightLeft = l.up == .double || l.down == .double ? vDoubleLeft : vLightLeft
        } else if l.up == .none && l.down == .none {
            rightLeft = vLightLeft
        } else {
            rightLeft = vLightRight
        }

        switch l.up {
        case .none: break
        case .light: c.box(vLightLeft, 0, vLightRight, upBottom)
        case .heavy: c.box(vHeavyLeft, 0, vHeavyRight, upBottom)
        case .double:
            c.box(vDoubleLeft, 0, vLightLeft, l.left == .double ? hLightTop : upBottom)
            c.box(vLightRight, 0, vDoubleRight, l.right == .double ? hLightTop : upBottom)
        }
        switch l.right {
        case .none: break
        case .light: c.box(rightLeft, hLightTop, w, hLightBottom)
        case .heavy: c.box(rightLeft, hHeavyTop, w, hHeavyBottom)
        case .double:
            c.box(l.up == .double ? vLightRight : rightLeft, hDoubleTop, w, hLightTop)
            c.box(l.down == .double ? vLightRight : rightLeft, hLightBottom, w, hDoubleBottom)
        }
        switch l.down {
        case .none: break
        case .light: c.box(vLightLeft, downTop, vLightRight, h)
        case .heavy: c.box(vHeavyLeft, downTop, vHeavyRight, h)
        case .double:
            c.box(vDoubleLeft, l.left == .double ? hLightBottom : downTop, vLightLeft, h)
            c.box(vLightRight, l.right == .double ? hLightBottom : downTop, vDoubleRight, h)
        }
        switch l.left {
        case .none: break
        case .light: c.box(0, hLightTop, leftRight, hLightBottom)
        case .heavy: c.box(0, hHeavyTop, leftRight, hHeavyBottom)
        case .double:
            c.box(0, hDoubleTop, l.up == .double ? vLightLeft : leftRight, hLightTop)
            c.box(0, hLightBottom, l.down == .double ? vLightLeft : leftRight, hDoubleBottom)
        }
    }

    /// A light diagonal from corner to corner, overshooting by half a pixel along the slope so it meets the next
    /// cell's.
    static func diagonal(_ m: VTFontMetrics, _ c: inout VTSpriteCanvas, fromUpperRight: Bool) {
        let w = Double(m.cellWidth), h = Double(m.cellHeight)
        let sx = min(1, w / h), sy = min(1, h / w)
        let thickness = Double(VTSpriteThickness.light.pixels(m.boxThickness))
        if fromUpperRight {
            c.line(from: CGPoint(x: w + 0.5 * sx, y: -0.5 * sy), to: CGPoint(x: -0.5 * sx, y: h + 0.5 * sy),
                   width: thickness)
        } else {
            c.line(from: CGPoint(x: -0.5 * sx, y: -0.5 * sy), to: CGPoint(x: w + 0.5 * sx, y: h + 0.5 * sy),
                   width: thickness)
        }
    }

    /// A rounded corner: a straight line from the edge, a cubic curve of radius half the cell's smaller side, and a
    /// straight line to the other edge.
    static func arc(_ m: VTFontMetrics, _ c: inout VTSpriteCanvas, _ corner: Corner) {
        let thick = VTSpriteThickness.light.pixels(m.boxThickness)
        let w = Double(m.cellWidth), h = Double(m.cellHeight), t = Double(thick)
        let cx = Double(max(m.cellWidth - thick, 0) / 2) + t / 2
        let cy = Double(max(m.cellHeight - thick, 0) / 2) + t / 2
        let r = min(w, h) / 2, s = 0.25
        c.stroke(width: t) { path in
            switch corner {
            case .tl:
                path.move(to: CGPoint(x: cx, y: 0))
                path.addLine(to: CGPoint(x: cx, y: cy - r))
                path.addCurve(to: CGPoint(x: cx - r, y: cy), control1: CGPoint(x: cx, y: cy - s * r),
                              control2: CGPoint(x: cx - s * r, y: cy))
                path.addLine(to: CGPoint(x: 0, y: cy))
            case .tr:
                path.move(to: CGPoint(x: cx, y: 0))
                path.addLine(to: CGPoint(x: cx, y: cy - r))
                path.addCurve(to: CGPoint(x: cx + r, y: cy), control1: CGPoint(x: cx, y: cy - s * r),
                              control2: CGPoint(x: cx + s * r, y: cy))
                path.addLine(to: CGPoint(x: w, y: cy))
            case .bl:
                path.move(to: CGPoint(x: cx, y: h))
                path.addLine(to: CGPoint(x: cx, y: cy + r))
                path.addCurve(to: CGPoint(x: cx - r, y: cy), control1: CGPoint(x: cx, y: cy + s * r),
                              control2: CGPoint(x: cx - s * r, y: cy))
                path.addLine(to: CGPoint(x: 0, y: cy))
            case .br:
                path.move(to: CGPoint(x: cx, y: h))
                path.addLine(to: CGPoint(x: cx, y: cy + r))
                path.addCurve(to: CGPoint(x: cx + r, y: cy), control1: CGPoint(x: cx, y: cy + s * r),
                              control2: CGPoint(x: cx + s * r, y: cy))
                path.addLine(to: CGPoint(x: w, y: cy))
            }
        }
    }

    /// `count` dashes across the cell with gaps of at most `desiredGap` (and at most an eighth of the cell per gap),
    /// the remainder handed out one pixel per dash from the left; a single line when the cell is too narrow.
    static func dashHorizontal(_ m: VTFontMetrics, _ c: inout VTSpriteCanvas, _ count: Int, _ thick: Int,
                               _ desiredGap: Int) {
        if m.cellWidth < 2 * count {
            c.hlineMiddle(m, .light)
            return
        }
        let gap = min(desiredGap, m.cellWidth / (2 * count))
        let totalDash = m.cellWidth - count * gap
        let dash = totalDash / count
        var extra = totalDash % count
        let y = max(m.cellHeight - thick, 0) / 2
        var x = gap / 2
        for _ in 0..<count {
            var x1 = x + dash
            if extra > 0 { extra -= 1; x1 += 1 }
            c.hline(x, x1, y, thick)
            x = x1 + gap
        }
    }

    /// As `dashHorizontal`, down the cell, starting at the top edge.
    static func dashVertical(_ m: VTFontMetrics, _ c: inout VTSpriteCanvas, _ count: Int, _ thick: Int,
                             _ desiredGap: Int) {
        if m.cellHeight < 2 * count {
            c.vlineMiddle(m, .light)
            return
        }
        let gap = min(desiredGap, m.cellHeight / (2 * count))
        let totalDash = m.cellHeight - count * gap
        let dash = totalDash / count
        var extra = totalDash % count
        let x = max(m.cellWidth - thick, 0) / 2
        var y = 0
        for _ in 0..<count {
            var y1 = y + dash
            if extra > 0 { extra -= 1; y1 += 1 }
            c.vline(y, y1, x, thick)
            y = y1 + gap
        }
    }
}

/// Block elements, U+2580–259F, as `font/sprite/draw/block.zig` draws them.
enum VTSpriteBlock {
    enum Horizontal { case left, right, center }
    enum Vertical { case top, bottom, middle }

    static func draw(_ cp: UInt32, _ c: inout VTSpriteCanvas, _ m: VTFontMetrics) {
        switch cp {
        case 0x2580: block(m, &c, .center, .top, 1, 0.5)
        case 0x2581...0x2587: block(m, &c, .center, .bottom, 1, Double(cp - 0x2580) / 8)
        case 0x2588: full(m, &c, .on)
        case 0x2589...0x258F: block(m, &c, .left, .middle, Double(0x2590 - cp) / 8, 1)
        case 0x2590: block(m, &c, .right, .middle, 0.5, 1)
        case 0x2591: full(m, &c, .light)
        case 0x2592: full(m, &c, .medium)
        case 0x2593: full(m, &c, .dark)
        case 0x2594: block(m, &c, .center, .top, 1, 0.125)
        case 0x2595: block(m, &c, .right, .middle, 0.125, 1)
        case 0x2596: quadrants(m, &c, bl: true)
        case 0x2597: quadrants(m, &c, br: true)
        case 0x2598: quadrants(m, &c, tl: true)
        case 0x2599: quadrants(m, &c, tl: true, bl: true, br: true)
        case 0x259A: quadrants(m, &c, tl: true, br: true)
        case 0x259B: quadrants(m, &c, tl: true, tr: true, bl: true)
        case 0x259C: quadrants(m, &c, tl: true, tr: true, br: true)
        case 0x259D: quadrants(m, &c, tr: true)
        case 0x259E: quadrants(m, &c, tr: true, bl: true)
        case 0x259F: quadrants(m, &c, tr: true, bl: true, br: true)
        default: break
        }
    }

    /// A block of a fraction of the cell's width and height, placed by `horizontal` and `vertical`.
    static func block(_ m: VTFontMetrics, _ c: inout VTSpriteCanvas, _ horizontal: Horizontal, _ vertical: Vertical,
                      _ width: Double, _ height: Double, shade: VTSpriteShade = .on) {
        let w = Int((Double(m.cellWidth) * width).rounded()), h = Int((Double(m.cellHeight) * height).rounded())
        let x: Int
        switch horizontal {
        case .left: x = 0
        case .right: x = m.cellWidth - w
        case .center: x = (m.cellWidth - w) / 2
        }
        let y: Int
        switch vertical {
        case .top: y = 0
        case .bottom: y = m.cellHeight - h
        case .middle: y = (m.cellHeight - h) / 2
        }
        c.rect(x: x, y: y, width: w, height: h, shade.rawValue)
    }

    static func full(_ m: VTFontMetrics, _ c: inout VTSpriteCanvas, _ shade: VTSpriteShade) {
        c.box(0, 0, m.cellWidth, m.cellHeight, shade.rawValue)
    }

    static func quadrants(_ m: VTFontMetrics, _ c: inout VTSpriteCanvas, tl: Bool = false, tr: Bool = false,
                          bl: Bool = false, br: Bool = false) {
        if tl { c.fill(m, 0, 0.5, 0, 0.5) }
        if tr { c.fill(m, 0.5, 1, 0, 0.5) }
        if bl { c.fill(m, 0, 0.5, 0.5, 1) }
        if br { c.fill(m, 0.5, 1, 0.5, 1) }
    }
}
