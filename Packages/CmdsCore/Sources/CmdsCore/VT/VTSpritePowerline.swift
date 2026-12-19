import CoreGraphics
import Foundation

/// The powerline symbols libghostty draws itself (U+E0B0–E0BF, U+E0D2, U+E0D4), as
/// `font/sprite/draw/powerline.zig` draws them over the whole glyph width (two cells for a wide one).
enum VTSpritePowerline {
    static let codepoints: Set<UInt32> = Set(UInt32(0xE0B0)...0xE0BF).union([0xE0D2, 0xE0D4])

    // swiftlint:disable:next cyclomatic_complexity
    static func draw(_ cp: UInt32, _ c: inout VTSpriteCanvas, _ m: VTFontMetrics) {
        let w = CGFloat(c.width), h = CGFloat(c.height)
        switch cp {
        case 0xE0B0: triangle(&c, CGPoint(x: 0, y: 0), CGPoint(x: w, y: h / 2), CGPoint(x: 0, y: h))
        case 0xE0B1: chevron(&c, m)
        case 0xE0B2: triangle(&c, CGPoint(x: w, y: 0), CGPoint(x: 0, y: h / 2), CGPoint(x: w, y: h))
        case 0xE0B3:
            chevron(&c, m)
            c.flipHorizontal()
        case 0xE0B4: halfCircle(&c)
        case 0xE0B5: halfCircleOutline(&c, m)
        case 0xE0B6:
            halfCircle(&c)
            c.flipHorizontal()
        case 0xE0B7:
            halfCircleOutline(&c, m)
            c.flipHorizontal()
        case 0xE0B8: triangle(&c, CGPoint(x: 0, y: 0), CGPoint(x: w, y: h), CGPoint(x: 0, y: h))
        case 0xE0B9, 0xE0BF: VTSpriteBox.diagonal(m, &c, fromUpperRight: false)
        case 0xE0BA: triangle(&c, CGPoint(x: w, y: 0), CGPoint(x: w, y: h), CGPoint(x: 0, y: h))
        case 0xE0BB, 0xE0BD: VTSpriteBox.diagonal(m, &c, fromUpperRight: true)
        case 0xE0BC: triangle(&c, CGPoint(x: 0, y: 0), CGPoint(x: w, y: 0), CGPoint(x: 0, y: h))
        case 0xE0BE: triangle(&c, CGPoint(x: 0, y: 0), CGPoint(x: w, y: 0), CGPoint(x: w, y: h))
        case 0xE0D2: flame(&c, m)
        case 0xE0D4:
            flame(&c, m)
            c.flipHorizontal()
        default: break
        }
    }

    static func triangle(_ c: inout VTSpriteCanvas, _ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint) {
        c.fill { path in path.addLines(between: [p0, p1, p2]); path.closeSubpath() }
    }

    /// `>` as a light line from the top-left corner to the middle of the right edge and back to the bottom-left.
    static func chevron(_ c: inout VTSpriteCanvas, _ m: VTFontMetrics) {
        let w = CGFloat(c.width), h = CGFloat(c.height)
        c.stroke(width: Double(VTSpriteThickness.light.pixels(m.boxThickness))) { path in
            path.addLines(between: [CGPoint(x: 0, y: 0), CGPoint(x: w, y: h / 2), CGPoint(x: 0, y: h)])
        }
    }

    /// The control distance of a quarter circle as a cubic curve.
    static let kappa = (2.0.squareRoot() - 1) * 4 / 3

    /// A filled right half circle (a stadium end when the cell is tall), radius the smaller of the width and half
    /// the height.
    static func halfCircle(_ c: inout VTSpriteCanvas) {
        let w = Double(c.width), h = Double(c.height), r = min(w, h / 2), k = kappa
        c.fill { path in
            path.move(to: CGPoint(x: 0, y: 0))
            path.addCurve(to: CGPoint(x: r, y: r), control1: CGPoint(x: r * k, y: 0),
                          control2: CGPoint(x: r, y: r - r * k))
            path.addLine(to: CGPoint(x: r, y: h - r))
            path.addCurve(to: CGPoint(x: 0, y: h), control1: CGPoint(x: r, y: h - r + r * k),
                          control2: CGPoint(x: r * k, y: h))
            path.closeSubpath()
        }
    }

    /// The half circle's outline, stroked inside it (`innerStrokePath` on the open path).
    static func halfCircleOutline(_ c: inout VTSpriteCanvas, _ m: VTFontMetrics) {
        let w = Double(c.width), h = Double(c.height), r = min(w, h / 2), k = kappa
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: 0))
        path.addLine(to: CGPoint(x: 1, y: 0))
        path.addCurve(to: CGPoint(x: r, y: r), control1: CGPoint(x: r * k, y: 0), control2: CGPoint(x: r, y: r - r * k))
        path.addLine(to: CGPoint(x: r, y: h - r))
        path.addCurve(to: CGPoint(x: 1, y: h), control1: CGPoint(x: r, y: h - r + r * k),
                      control2: CGPoint(x: r * k, y: h))
        path.addLine(to: CGPoint(x: 0, y: h))
        let thick = Double(m.boxThickness)
        let inset = VTSpritePath.offset(VTSpritePath.flatten(path), by: -thick / 2, closed: false)
        guard inset.count >= 2 else { return }
        c.stroke(width: thick) { path in path.addLines(between: inset) }
    }

    /// Two quads meeting in a point in the middle of the right half, a thickness apart (the "flame"/"pixelated"
    /// separator).
    static func flame(_ c: inout VTSpriteCanvas, _ m: VTFontMetrics) {
        let w = CGFloat(c.width), h = CGFloat(c.height), t = CGFloat(m.boxThickness)
        c.fill { path in
            path.addLines(between: [CGPoint(x: 0, y: 0), CGPoint(x: w, y: 0), CGPoint(x: w / 2, y: h / 2 - t / 2),
                                    CGPoint(x: 0, y: h / 2 - t / 2)])
            path.closeSubpath()
        }
        c.fill { path in
            path.addLines(between: [CGPoint(x: 0, y: h), CGPoint(x: w, y: h), CGPoint(x: w / 2, y: h / 2 + t / 2),
                                    CGPoint(x: 0, y: h / 2 + t / 2)])
            path.closeSubpath()
        }
    }
}

/// Path helpers standing in for z2d's: curves flattened to lines within its tolerance (0.1 px), and its offset
/// (`internal/path_fx/offset.zig`): each segment moved sideways, the corners where neighbouring moved segments meet,
/// the ends of an open path moved along their segment's normal. A negative offset moves inward, the side the
/// path turns to.
enum VTSpritePath {
    static let tolerance = 0.1

    /// The path's points, with each cubic curve split into enough lines to stay within the tolerance.
    static func flatten(_ path: CGPath) -> [CGPoint] {
        var points: [CGPoint] = []
        path.applyWithBlock { element in
            let e = element.pointee
            switch e.type {
            case .moveToPoint, .addLineToPoint:
                points.append(e.points[0])
            case .addCurveToPoint:
                appendCubic(&points, points.last ?? .zero, e.points[0], e.points[1], e.points[2])
            case .addQuadCurveToPoint:
                // As a cubic with the same shape, flattened the same way.
                let p0 = points.last ?? .zero, q = e.points[0], p3 = e.points[1]
                let p1 = CGPoint(x: p0.x + 2 / 3 * (q.x - p0.x), y: p0.y + 2 / 3 * (q.y - p0.y))
                let p2 = CGPoint(x: p3.x + 2 / 3 * (q.x - p3.x), y: p3.y + 2 / 3 * (q.y - p3.y))
                appendCubic(&points, p0, p1, p2, p3)
            case .closeSubpath:
                break
            @unknown default:
                break
            }
        }
        // Drop repeated points (a segment of length 0 has no direction), the closing one too.
        var result: [CGPoint] = []
        for p in points where result.last.map({ hypot($0.x - p.x, $0.y - p.y) > 1e-9 }) ?? true { result.append(p) }
        if result.count > 2, let first = result.first, let last = result.last,
           hypot(first.x - last.x, first.y - last.y) <= 1e-9 {
            result.removeLast()
        }
        return result
    }

    /// A cubic curve as lines, enough of them to stay within the tolerance (the second differences bound how far
    /// the curve leaves its chords).
    static func appendCubic(_ points: inout [CGPoint], _ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint) {
        let dd = max(hypot(p0.x - 2 * p1.x + p2.x, p0.y - 2 * p1.y + p2.y),
                     hypot(p1.x - 2 * p2.x + p3.x, p1.y - 2 * p2.y + p3.y))
        let n = min(max(1, Int((Double(dd) * 0.75 / tolerance).squareRoot().rounded(.up))), 4096)
        for i in 1...n {
            let t = CGFloat(i) / CGFloat(n), u = 1 - t
            let a = u * u * u, b = 3 * u * u * t, cc = 3 * u * t * t, d = t * t * t
            points.append(CGPoint(x: a * p0.x + b * p1.x + cc * p2.x + d * p3.x,
                                  y: a * p0.y + b * p1.y + cc * p2.y + d * p3.y))
        }
    }

    /// The polyline moved `value` to the side: negative toward the side it turns to (inside), as z2d's offset.
    static func offset(_ input: [CGPoint], by value: Double, closed: Bool) -> [CGPoint] {
        // Without segments of length 0 (no direction), and without a closing point equal to the first.
        var points: [CGPoint] = []
        for p in input where points.last.map({ hypot($0.x - p.x, $0.y - p.y) > 1e-9 }) ?? true { points.append(p) }
        if closed, points.count > 2, hypot(points[0].x - points[points.count - 1].x,
                                           points[0].y - points[points.count - 1].y) <= 1e-9 {
            points.removeLast()
        }
        guard points.count >= 2, value.isFinite else { return points }
        // Which way the path turns overall (y down): the sign of its area.
        var area = 0.0
        for i in 0..<points.count {
            let a = points[i], b = points[(i + 1) % points.count]
            area += Double(a.x * b.y - b.x * a.y)
        }
        // With y down, a positive area turns clockwise on screen; inward is then to the right of each segment.
        let inwardSign: CGFloat = area >= 0 ? 1 : -1
        let d = CGFloat(-value)
        func normal(_ a: CGPoint, _ b: CGPoint) -> CGVector {
            let dx = b.x - a.x, dy = b.y - a.y, l = hypot(dx, dy)
            // Right of the direction (y down): (-dy, dx).
            return CGVector(dx: -dy / l * inwardSign, dy: dx / l * inwardSign)
        }
        let count = points.count
        let segments = closed ? count : count - 1
        var moved: [(CGPoint, CGVector)] = []
        for i in 0..<segments {
            let a = points[i], b = points[(i + 1) % count], n = normal(a, b)
            moved.append((CGPoint(x: a.x + n.dx * d, y: a.y + n.dy * d), CGVector(dx: b.x - a.x, dy: b.y - a.y)))
        }
        func meet(_ i: Int, _ j: Int) -> CGPoint {
            let (p, r) = moved[i], (q, s) = moved[j]
            let cross = r.dx * s.dy - r.dy * s.dx
            // Parallel (relative to the segments' lengths): the moved segments join where they touch.
            if abs(cross) <= 1e-9 * hypot(r.dx, r.dy) * hypot(s.dx, s.dy) { return q }
            let t = ((q.x - p.x) * s.dy - (q.y - p.y) * s.dx) / cross
            return CGPoint(x: p.x + t * r.dx, y: p.y + t * r.dy)
        }
        var result: [CGPoint] = []
        if closed {
            for i in 0..<segments { result.append(meet((i + segments - 1) % segments, i)) }
        } else {
            result.append(moved[0].0)
            for i in 1..<segments { result.append(meet(i - 1, i)) }
            let last = moved[segments - 1]
            result.append(CGPoint(x: last.0.x + last.1.dx, y: last.0.y + last.1.dy))
        }
        return result
    }
}
