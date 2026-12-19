import CoreGraphics
import Foundation

/// Braille patterns, U+2800–28FF, as libghostty's `font/sprite/draw/braille.zig` draws them: eight square dots on a
/// grid fitted to the cell, the spare pixels handed out to dot size, margins and spacing in a fixed order.
enum VTSpriteBraille {
    static func draw(_ cp: UInt32, _ c: inout VTSpriteCanvas, width: Int, height: Int) {
        var w = min(width / 4, height / 8)
        var xSpacing = width / 4, ySpacing = height / 8
        var xMargin = xSpacing / 2, yMargin = ySpacing / 2
        var xLeft = width - 2 * xMargin - xSpacing - 2 * w
        var yLeft = height - 2 * yMargin - 3 * ySpacing - 4 * w
        if xLeft >= 2, yLeft >= 4, w == 0 { w += 1; xLeft -= 2; yLeft -= 4 }
        if xLeft >= 2, xMargin == 0 { xMargin = 1; xLeft -= 2 }
        if yLeft >= 2, yMargin == 0 { yMargin = 1; yLeft -= 2 }
        if xLeft >= 1 { xSpacing += 1; xLeft -= 1 }
        if yLeft >= 3 { ySpacing += 1; yLeft -= 3 }
        if xLeft >= 2 { xMargin += 1; xLeft -= 2 }
        if yLeft >= 2 { yMargin += 1; yLeft -= 2 }
        if xLeft >= 2, yLeft >= 4 { w += 1 }
        let x = [xMargin, xMargin + w + xSpacing]
        let y0 = yMargin, y1 = y0 + w + ySpacing, y2 = y1 + w + ySpacing, y3 = y2 + w + ySpacing
        // The bits of the pattern, lowest first: dots 1, 2, 3 (left column), 4, 5, 6 (right), 7 (left), 8 (right).
        let dots: [(Int, Int)] = [(x[0], y0), (x[0], y1), (x[0], y2), (x[1], y0), (x[1], y1), (x[1], y2),
                                  (x[0], y3), (x[1], y3)]
        let pattern = cp & 0xFF
        for (bit, dot) in dots.enumerated() where pattern & (1 << bit) != 0 {
            c.box(dot.0, dot.1, dot.0 + w, dot.1 + w)
        }
    }
}

/// The corner triangles of the geometric shapes, U+25E2–25E5 (filled) and U+25F8–25FA, U+25FF (outlined), as
/// `font/sprite/draw/geometric_shapes.zig` draws them; the rest of the block comes from the font.
enum VTSpriteGeometric {
    static let codepoints: Set<UInt32> = [0x25E2, 0x25E3, 0x25E4, 0x25E5, 0x25F8, 0x25F9, 0x25FA, 0x25FF]

    static func draw(_ cp: UInt32, _ c: inout VTSpriteCanvas, _ m: VTFontMetrics) {
        switch cp {
        case 0x25E2: filled(m, &c, .br)
        case 0x25E3: filled(m, &c, .bl)
        case 0x25E4: filled(m, &c, .tl)
        case 0x25E5: filled(m, &c, .tr)
        case 0x25F8: outlined(m, &c, .tl)
        case 0x25F9: outlined(m, &c, .tr)
        case 0x25FA: outlined(m, &c, .bl)
        case 0x25FF: outlined(m, &c, .br)
        default: break
        }
    }

    static func triangle(_ m: VTFontMetrics, _ corner: VTSpriteBox.Corner) -> [CGPoint] {
        let w = CGFloat(m.cellWidth), h = CGFloat(m.cellHeight)
        switch corner {
        case .tl: return [CGPoint(x: 0, y: 0), CGPoint(x: 0, y: h), CGPoint(x: w, y: 0)]
        case .tr: return [CGPoint(x: 0, y: 0), CGPoint(x: w, y: h), CGPoint(x: w, y: 0)]
        case .bl: return [CGPoint(x: 0, y: 0), CGPoint(x: 0, y: h), CGPoint(x: w, y: h)]
        case .br: return [CGPoint(x: 0, y: h), CGPoint(x: w, y: h), CGPoint(x: w, y: 0)]
        }
    }

    static func filled(_ m: VTFontMetrics, _ c: inout VTSpriteCanvas, _ corner: VTSpriteBox.Corner) {
        let points = triangle(m, corner)
        c.fill { path in path.addLines(between: points); path.closeSubpath() }
    }

    /// The triangle's outline stroked inside it: the path is moved inward by half the line's width first
    /// (`Canvas.innerStrokePath`), with mitred corners.
    static func outlined(_ m: VTFontMetrics, _ c: inout VTSpriteCanvas, _ corner: VTSpriteBox.Corner) {
        let thick = Double(VTSpriteThickness.light.pixels(m.boxThickness))
        let inset = inset(triangle(m, corner), by: thick / 2)
        guard inset.count == 3 else { return }
        c.stroke(width: thick) { path in path.addLines(between: inset); path.closeSubpath() }
    }

    /// A convex polygon with every edge moved `d` toward its inside, the corners where the moved edges meet.
    static func inset(_ points: [CGPoint], by d: Double) -> [CGPoint] {
        let n = points.count
        let cx = points.map(\.x).reduce(0, +) / CGFloat(n), cy = points.map(\.y).reduce(0, +) / CGFloat(n)
        // Each edge as a point on the moved line and its direction.
        var lines: [(CGPoint, CGVector)] = []
        for i in 0..<n {
            let a = points[i], b = points[(i + 1) % n]
            let dx = b.x - a.x, dy = b.y - a.y, length = (dx * dx + dy * dy).squareRoot()
            guard length > 0 else { return [] }
            var nx = -dy / length, ny = dx / length
            // Toward the centre.
            if (cx - a.x) * nx + (cy - a.y) * ny < 0 { nx = -nx; ny = -ny }
            lines.append((CGPoint(x: a.x + nx * d, y: a.y + ny * d), CGVector(dx: dx, dy: dy)))
        }
        var result: [CGPoint] = []
        for i in 0..<n {
            let (p, r) = lines[(i + n - 1) % n], (q, s) = lines[i]
            let cross = r.dx * s.dy - r.dy * s.dx
            guard abs(cross) > 1e-12 else { return [] }
            let t = ((q.x - p.x) * s.dy - (q.y - p.y) * s.dx) / cross
            result.append(CGPoint(x: p.x + t * r.dx, y: p.y + t * r.dy))
        }
        return result
    }
}
