import CoreGraphics
import Foundation

/// Symbols for Legacy Computing, U+1FB00–1FBEF, as libghostty's
/// `font/sprite/draw/symbols_for_legacy_computing.zig` draws them: sextants, smooth mosaics, eighth blocks, shaded
/// halves, checkerboards, diagonal fills, corner and cell diagonals, and circles. U+1FBB0–1FBBC, U+1FBC0–1FBCD and
/// U+1FBF0–1FBFF come from the font, as there.
enum VTSpriteLegacy {
    static let codepoints: Set<UInt32> = Set(UInt32(0x1FB00)...0x1FBAF)
        .union([0x1FBBD, 0x1FBBE, 0x1FBBF, 0x1FBCE, 0x1FBCF])
        .union(UInt32(0x1FBD0)...0x1FBEF)

    /// Drawn with paths (antialiased); the rest are whole-pixel rectangles.
    static let antialiased: Set<UInt32> = Set(UInt32(0x1FB3C)...0x1FB6F)
        .union([0x1FB98, 0x1FB99])
        .union(UInt32(0x1FB9A)...0x1FBAE)
        .union([0x1FBBD, 0x1FBBE, 0x1FBBF])
        .union(UInt32(0x1FBD0)...0x1FBE3)
        .union(UInt32(0x1FBE8)...0x1FBEF)

    enum Edge { case top, left, bottom, right }
    enum Horizontal { case left, center, right }
    enum Vertical { case top, middle, bottom }

    /// A point of the cell (`Alignment`).
    struct Alignment {
        var horizontal: Horizontal, vertical: Vertical

        static let upperLeft = Self(horizontal: .left, vertical: .top)
        static let upperCenter = Self(horizontal: .center, vertical: .top)
        static let upperRight = Self(horizontal: .right, vertical: .top)
        static let middleLeft = Self(horizontal: .left, vertical: .middle)
        static let middleCenter = Self(horizontal: .center, vertical: .middle)
        static let middleRight = Self(horizontal: .right, vertical: .middle)
        static let lowerLeft = Self(horizontal: .left, vertical: .bottom)
        static let lowerCenter = Self(horizontal: .center, vertical: .bottom)
        static let lowerRight = Self(horizontal: .right, vertical: .bottom)
    }

    struct Quads: OptionSet {
        let rawValue: Int
        static let tl = Self(rawValue: 1), tr = Self(rawValue: 2), bl = Self(rawValue: 4), br = Self(rawValue: 8)
    }

    /// libghostty's metrics are 32-bit unsigned; sizes are kept to 0...2^20 (as `VTFontMetrics` keeps them) so the
    /// integer math below cannot overflow, which changes nothing for any real cell.
    static func clamped(_ m: VTFontMetrics) -> VTFontMetrics {
        var m = m
        m.cellWidth = min(max(m.cellWidth, 0), 1 << 20)
        m.cellHeight = min(max(m.cellHeight, 0), 1 << 20)
        m.boxThickness = min(max(m.boxThickness, 0), 1 << 20)
        return m
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func draw(_ cp: UInt32, _ c: inout VTSpriteCanvas, _ metrics: VTFontMetrics) {
        let m = clamped(metrics)
        func block(_ a: Alignment, _ width: Double, _ height: Double, _ shade: VTSpriteShade = .on) {
            let h: VTSpriteBlock.Horizontal
            switch a.horizontal {
            case .left: h = .left
            case .center: h = .center
            case .right: h = .right
            }
            let v: VTSpriteBlock.Vertical
            switch a.vertical {
            case .top: v = .top
            case .middle: v = .middle
            case .bottom: v = .bottom
            }
            VTSpriteBlock.block(m, &c, h, v, width, height, shade: shade)
        }
        func edgeTriangles(_ edges: Edge...) { for edge in edges { edgeTriangle(m, &c, edge) } }
        func corners(_ quads: Quads) { cornerDiagonalLines(m, &c, quads) }
        func diagonals(_ points: Alignment...) {
            for index in 0..<(points.count - 1) { cellDiagonal(m, &c, points[index], points[index + 1]) }
        }
        switch cp {
        case 0x1FB00...0x1FB3B: sextants(cp, m, &c)
        case 0x1FB3C...0x1FB67: smoothMosaic(cp, m, &c)
        case 0x1FB68: edgeTriangles(.left); c.invert(); c.clipToCell()
        case 0x1FB69: edgeTriangles(.top); c.invert(); c.clipToCell()
        case 0x1FB6A: edgeTriangles(.right); c.invert(); c.clipToCell()
        case 0x1FB6B: edgeTriangles(.bottom); c.invert(); c.clipToCell()
        case 0x1FB6C: edgeTriangles(.left)
        case 0x1FB6D: edgeTriangles(.top)
        case 0x1FB6E: edgeTriangles(.right)
        case 0x1FB6F: edgeTriangles(.bottom)
        case 0x1FB70...0x1FB75:
            // Vertical one eighth blocks, the second to the seventh.
            let n = Double(cp + 1 - 0x1FB70)
            c.fill(m, n / 8, (n + 1) / 8, 0, 1)
        case 0x1FB76...0x1FB7B: horizontalEighth(Int(cp + 1 - 0x1FB76), m, &c)
        case 0x1FB7C: block(.middleLeft, 0.125, 1); block(.lowerCenter, 1, 0.125)
        case 0x1FB7D: block(.middleLeft, 0.125, 1); block(.upperCenter, 1, 0.125)
        case 0x1FB7E: block(.middleRight, 0.125, 1); block(.upperCenter, 1, 0.125)
        case 0x1FB7F: block(.middleRight, 0.125, 1); block(.lowerCenter, 1, 0.125)
        case 0x1FB80: block(.upperCenter, 1, 0.125); block(.lowerCenter, 1, 0.125)
        case 0x1FB81:
            // Horizontal one eighth block 1358: the first, third, fifth and eighth eighths.
            for n in [0, 2, 4, 7] { horizontalEighth(n, m, &c) }
        case 0x1FB82: block(.upperCenter, 1, 0.25)
        case 0x1FB83: block(.upperCenter, 1, 0.375)
        case 0x1FB84: block(.upperCenter, 1, 0.625)
        case 0x1FB85: block(.upperCenter, 1, 0.75)
        case 0x1FB86: block(.upperCenter, 1, 0.875)
        case 0x1FB87: block(.middleRight, 0.25, 1)
        case 0x1FB88: block(.middleRight, 0.375, 1)
        case 0x1FB89: block(.middleRight, 0.625, 1)
        case 0x1FB8A: block(.middleRight, 0.75, 1)
        case 0x1FB8B: block(.middleRight, 0.875, 1)
        case 0x1FB8C: block(.middleLeft, 0.5, 1, .medium)
        case 0x1FB8D: block(.middleRight, 0.5, 1, .medium)
        case 0x1FB8E: block(.upperCenter, 1, 0.5, .medium)
        case 0x1FB8F: block(.lowerCenter, 1, 0.5, .medium)
        case 0x1FB90: VTSpriteBlock.full(m, &c, .medium)
        case 0x1FB91: VTSpriteBlock.full(m, &c, .medium); block(.upperCenter, 1, 0.5)
        case 0x1FB92: VTSpriteBlock.full(m, &c, .medium); block(.lowerCenter, 1, 0.5)
        case 0x1FB93: break // Not allocated: an empty glyph, as libghostty draws it.
        case 0x1FB94: VTSpriteBlock.full(m, &c, .medium); block(.middleRight, 0.5, 1)
        case 0x1FB95: checkerboard(m, &c, parity: 0)
        case 0x1FB96: checkerboard(m, &c, parity: 1)
        case 0x1FB97:
            // Over the canvas's size (both cells of a wide one), as libghostty's `width` and `height`.
            c.box(0, c.height / 4, c.width, 2 * c.height / 4)
            c.box(0, 3 * c.height / 4, c.width, c.height)
        case 0x1FB98: diagonalFill(m, &c, fromUpperLeft: true)
        case 0x1FB99: diagonalFill(m, &c, fromUpperLeft: false)
        case 0x1FB9A: edgeTriangles(.top, .bottom)
        case 0x1FB9B: edgeTriangles(.left, .right)
        case 0x1FB9C: cornerTriangle(m, &c, .tl, .medium)
        case 0x1FB9D: cornerTriangle(m, &c, .tr, .medium)
        case 0x1FB9E: cornerTriangle(m, &c, .br, .medium)
        case 0x1FB9F: cornerTriangle(m, &c, .bl, .medium)
        case 0x1FBA0: corners(.tl)
        case 0x1FBA1: corners(.tr)
        case 0x1FBA2: corners(.bl)
        case 0x1FBA3: corners(.br)
        case 0x1FBA4: corners([.tl, .bl])
        case 0x1FBA5: corners([.tr, .br])
        case 0x1FBA6: corners([.bl, .br])
        case 0x1FBA7: corners([.tl, .tr])
        case 0x1FBA8: corners([.tl, .br])
        case 0x1FBA9: corners([.tr, .bl])
        case 0x1FBAA: corners([.tr, .bl, .br])
        case 0x1FBAB: corners([.tl, .bl, .br])
        case 0x1FBAC: corners([.tl, .tr, .br])
        case 0x1FBAD: corners([.tl, .tr, .bl])
        case 0x1FBAE: corners([.tl, .tr, .bl, .br])
        case 0x1FBAF:
            VTSpriteBox.linesChar(m, &c, VTSpriteBox.Lines(up: .heavy, right: .light, down: .heavy, left: .light))
        case 0x1FBBD:
            VTSpriteBox.diagonal(m, &c, fromUpperRight: true)
            VTSpriteBox.diagonal(m, &c, fromUpperRight: false)
            c.invert()
            c.clipToCell()
        case 0x1FBBE: corners(.br); c.invert(); c.clipToCell()
        case 0x1FBBF: corners([.tl, .tr, .bl, .br]); c.invert(); c.clipToCell()
        case 0x1FBCE: block(.middleLeft, 2.0 / 3.0, 1)
        case 0x1FBCF: block(.middleLeft, 1.0 / 3.0, 1)
        case 0x1FBD0: diagonals(.middleRight, .lowerLeft)
        case 0x1FBD1: diagonals(.upperRight, .middleLeft)
        case 0x1FBD2: diagonals(.upperLeft, .middleRight)
        case 0x1FBD3: diagonals(.middleLeft, .lowerRight)
        case 0x1FBD4: diagonals(.upperLeft, .lowerCenter)
        case 0x1FBD5: diagonals(.upperCenter, .lowerRight)
        case 0x1FBD6: diagonals(.upperRight, .lowerCenter)
        case 0x1FBD7: diagonals(.upperCenter, .lowerLeft)
        case 0x1FBD8: diagonals(.upperLeft, .middleCenter, .upperRight)
        case 0x1FBD9: diagonals(.upperRight, .middleCenter, .lowerRight)
        case 0x1FBDA: diagonals(.lowerLeft, .middleCenter, .lowerRight)
        case 0x1FBDB: diagonals(.upperLeft, .middleCenter, .lowerLeft)
        case 0x1FBDC: diagonals(.upperLeft, .lowerCenter, .upperRight)
        case 0x1FBDD: diagonals(.upperRight, .middleLeft, .lowerRight)
        case 0x1FBDE: diagonals(.lowerLeft, .upperCenter, .lowerRight)
        case 0x1FBDF: diagonals(.upperLeft, .middleRight, .lowerLeft)
        case 0x1FBE0: circle(m, &c, .upperCenter, filled: false)
        case 0x1FBE1: circle(m, &c, .middleRight, filled: false)
        case 0x1FBE2: circle(m, &c, .lowerCenter, filled: false)
        case 0x1FBE3: circle(m, &c, .middleLeft, filled: false)
        case 0x1FBE4: block(.upperCenter, 0.5, 0.5)
        case 0x1FBE5: block(.lowerCenter, 0.5, 0.5)
        case 0x1FBE6: block(.middleLeft, 0.5, 0.5)
        case 0x1FBE7: block(.middleRight, 0.5, 0.5)
        case 0x1FBE8: circle(m, &c, .upperCenter, filled: true)
        case 0x1FBE9: circle(m, &c, .middleRight, filled: true)
        case 0x1FBEA: circle(m, &c, .lowerCenter, filled: true)
        case 0x1FBEB: circle(m, &c, .middleLeft, filled: true)
        case 0x1FBEC: circle(m, &c, .upperRight, filled: true)
        case 0x1FBED: circle(m, &c, .lowerLeft, filled: true)
        case 0x1FBEE: circle(m, &c, .lowerRight, filled: true)
        case 0x1FBEF: circle(m, &c, .upperLeft, filled: true)
        default: break
        }
    }

    /// Sextants: the cell in two columns of three rows, the pattern counted from 1 with the two that are the left
    /// and right half blocks (U+258C, U+2590) left out.
    static func sextants(_ cp: UInt32, _ m: VTFontMetrics, _ c: inout VTSpriteCanvas) {
        let index = cp - 0x1FB00
        let bits = index + index / 0x14 + 1
        let third = 1.0 / 3.0, twoThirds = 2.0 / 3.0
        if bits & 1 != 0 { c.fill(m, 0, 0.5, 0, third) }
        if bits & 2 != 0 { c.fill(m, 0.5, 1, 0, third) }
        if bits & 4 != 0 { c.fill(m, 0, 0.5, third, twoThirds) }
        if bits & 8 != 0 { c.fill(m, 0.5, 1, third, twoThirds) }
        if bits & 16 != 0 { c.fill(m, 0, 0.5, twoThirds, 1) }
        if bits & 32 != 0 { c.fill(m, 0.5, 1, twoThirds, 1) }
    }

    /// The eighth `n` (from 0) of the cell's height, across the whole width.
    static func horizontalEighth(_ n: Int, _ m: VTFontMetrics, _ c: inout VTSpriteCanvas) {
        c.fill(m, 0, 1, Double(n) / 8, Double(n + 1) / 8)
    }

    /// The smooth mosaics as libghostty's hand-written table draws them: three columns of four rows, `#` filled.
    /// Rows are separated by `|` (at the same places as the newlines there).
    static let mosaics: [UInt32: String] = [
        0x1FB3C: "...|...|#..|##.", 0x1FB3D: "...|...|#\\.|###", 0x1FB3E: "...|#..|#\\.|##.",
        0x1FB3F: "...|#..|##.|###", 0x1FB40: "#..|#..|##.|##.",
        0x1FB41: "/##|###|###|###", 0x1FB42: "./#|###|###|###", 0x1FB43: ".##|.##|###|###",
        0x1FB44: "..#|.##|###|###", 0x1FB45: ".##|.##|.##|###", 0x1FB46: "...|./#|###|###",
        0x1FB47: "...|...|..#|.##", 0x1FB48: "...|...|./#|###", 0x1FB49: "...|..#|./#|.##",
        0x1FB4A: "...|..#|.##|###", 0x1FB4B: "..#|..#|.##|.##",
        0x1FB4C: "##\\|###|###|###", 0x1FB4D: "#\\.|###|###|###", 0x1FB4E: "##.|##.|###|###",
        0x1FB4F: "#..|##.|###|###", 0x1FB50: "##.|##.|##.|###", 0x1FB51: "...|#\\.|###|###",
        0x1FB52: "###|###|###|\\##", 0x1FB53: "###|###|###|.\\#", 0x1FB54: "###|###|.##|.##",
        0x1FB55: "###|###|.##|..#", 0x1FB56: "###|.##|.##|.##",
        0x1FB57: "##.|#..|...|...", 0x1FB58: "###|#/.|...|...", 0x1FB59: "##.|#/.|#..|...",
        0x1FB5A: "###|##.|#..|...", 0x1FB5B: "##.|##.|#..|#..",
        0x1FB5C: "###|###|#/.|...", 0x1FB5D: "###|###|###|##/", 0x1FB5E: "###|###|###|#/.",
        0x1FB5F: "###|###|##.|##.", 0x1FB60: "###|###|##.|#..", 0x1FB61: "###|##.|##.|##.",
        0x1FB62: ".##|..#|...|...", 0x1FB63: "###|.\\#|...|...", 0x1FB64: ".##|.\\#|..#|...",
        0x1FB65: "###|.##|..#|...", 0x1FB66: ".##|.##|..#|..#", 0x1FB67: "###|###|.\\#|...",
    ]

    /// The outline through the corners and edge points the pattern keeps (`SmoothMosaic.from`), anticlockwise from
    /// the top-left corner, filled.
    // swiftlint:disable:next cyclomatic_complexity
    static func smoothMosaic(_ cp: UInt32, _ m: VTFontMetrics, _ c: inout VTSpriteCanvas) {
        guard let pattern = mosaics[cp].map(Array.init) else { return }
        func on(_ index: Int) -> Bool { pattern[index] == "#" }
        let top = 0.0, upper = (1.0 / 3.0) * Double(m.cellHeight), lower = (2.0 / 3.0) * Double(m.cellHeight)
        let bottom = Double(m.cellHeight)
        let left = 0.0, center = 0.5 * Double(m.cellWidth), right = Double(m.cellWidth)
        var points: [CGPoint] = []
        if on(0) { points.append(CGPoint(x: left, y: top)) }
        if on(4) && (!on(0) || !on(8)) { points.append(CGPoint(x: left, y: upper)) }
        if on(8) && (!on(4) || !on(12)) { points.append(CGPoint(x: left, y: lower)) }
        if on(12) { points.append(CGPoint(x: left, y: bottom)) }
        if on(13) && (!on(12) || !on(14)) { points.append(CGPoint(x: center, y: bottom)) }
        if on(14) { points.append(CGPoint(x: right, y: bottom)) }
        if on(10) && (!on(14) || !on(6)) { points.append(CGPoint(x: right, y: lower)) }
        if on(6) && (!on(10) || !on(2)) { points.append(CGPoint(x: right, y: upper)) }
        if on(2) { points.append(CGPoint(x: right, y: top)) }
        if on(1) && (!on(2) || !on(0)) { points.append(CGPoint(x: center, y: top)) }
        guard !points.isEmpty else { return }
        c.fill { path in path.addLines(between: points); path.closeSubpath() }
    }

    /// A triangle from the middle of the cell (rounded to whole pixels) to the two corners of `edge`.
    static func edgeTriangle(_ m: VTFontMetrics, _ c: inout VTSpriteCanvas, _ edge: Edge) {
        let upper = 0.0, middle = (Double(m.cellHeight) / 2).rounded(), lower = Double(m.cellHeight)
        let left = 0.0, center = (Double(m.cellWidth) / 2).rounded(), right = Double(m.cellWidth)
        let ends: (CGPoint, CGPoint)
        switch edge {
        case .top: ends = (CGPoint(x: right, y: upper), CGPoint(x: left, y: upper))
        case .left: ends = (CGPoint(x: left, y: upper), CGPoint(x: left, y: lower))
        case .bottom: ends = (CGPoint(x: left, y: lower), CGPoint(x: right, y: lower))
        case .right: ends = (CGPoint(x: right, y: lower), CGPoint(x: right, y: upper))
        }
        c.fill { path in
            path.addLines(between: [CGPoint(x: center, y: middle), ends.0, ends.1])
            path.closeSubpath()
        }
    }

    /// Half of a cell cut corner to corner, in a shade (`geometric_shapes.cornerTriangleShade`).
    static func cornerTriangle(_ m: VTFontMetrics, _ c: inout VTSpriteCanvas, _ corner: VTSpriteBox.Corner,
                               _ shade: VTSpriteShade) {
        let points = VTSpriteGeometric.triangle(m, corner)
        c.fill(value: shade.rawValue) { path in path.addLines(between: points); path.closeSubpath() }
    }

    /// Light lines from the middle of the top or bottom edge to the middle of the left or right one, the middles
    /// rounded up to whole pixels.
    static func cornerDiagonalLines(_ m: VTFontMetrics, _ c: inout VTSpriteCanvas, _ corners: Quads) {
        let width = Double(m.cellWidth), height = Double(m.cellHeight)
        let thick = Double(VTSpriteThickness.light.pixels(m.boxThickness))
        let cx = Double(m.cellWidth / 2 + m.cellWidth % 2), cy = Double(m.cellHeight / 2 + m.cellHeight % 2)
        if corners.contains(.tl) { c.line(from: CGPoint(x: cx, y: 0), to: CGPoint(x: 0, y: cy), width: thick) }
        if corners.contains(.tr) { c.line(from: CGPoint(x: cx, y: 0), to: CGPoint(x: width, y: cy), width: thick) }
        if corners.contains(.bl) { c.line(from: CGPoint(x: cx, y: height), to: CGPoint(x: 0, y: cy), width: thick) }
        if corners.contains(.br) {
            c.line(from: CGPoint(x: cx, y: height), to: CGPoint(x: width, y: cy), width: thick)
        }
    }

    static func point(_ m: VTFontMetrics, _ a: Alignment) -> CGPoint {
        let width = Double(m.cellWidth), height = Double(m.cellHeight)
        let x: Double
        switch a.horizontal {
        case .left: x = 0
        case .right: x = width
        case .center: x = width / 2
        }
        let y: Double
        switch a.vertical {
        case .top: y = 0
        case .bottom: y = height
        case .middle: y = height / 2
        }
        return CGPoint(x: x, y: y)
    }

    /// A light line between two points of the cell.
    static func cellDiagonal(_ m: VTFontMetrics, _ c: inout VTSpriteCanvas, _ from: Alignment, _ to: Alignment) {
        c.line(from: point(m, from), to: point(m, to),
               width: Double(VTSpriteThickness.light.pixels(m.boxThickness)))
    }

    /// The cell as four columns and about as many squares down as fit, every other one filled.
    static func checkerboard(_ m: VTFontMetrics, _ c: inout VTSpriteCanvas, parity: Int) {
        // libghostty divides by the width as a float; a cell of no width would make no squares there either.
        guard m.cellWidth > 0 else { return }
        let ySize = Int((4 * (Double(m.cellHeight) / Double(m.cellWidth))).rounded())
        let xSize = 4
        for x in 0..<xSize {
            let x0 = (m.cellWidth * x) / xSize, x1 = (m.cellWidth * (x + 1)) / xSize
            for y in 0..<max(ySize, 0) {
                let y0 = (m.cellHeight * y) / ySize, y1 = (m.cellHeight * (y + 1)) / ySize
                // Rows below the bitmap draw nothing (and only more follow).
                if y0 >= c.height + c.paddingY { break }
                if (x + y) % 2 == parity {
                    c.rect(x: x0, y: y0, width: max(x1 - x0, 0), height: max(y1 - y0, 0))
                }
            }
        }
    }

    /// Parallel light diagonals a whole number of pixels apart across the cell, kept inside it: from the upper left
    /// to the lower right (U+1FB98) or the other way (U+1FB99).
    static func diagonalFill(_ m: VTFontMetrics, _ c: inout VTSpriteCanvas, fromUpperLeft: Bool) {
        let thickPx = VTSpriteThickness.light.pixels(m.boxThickness)
        // libghostty divides by the thickness (a thickness of 0 would trap there); with no line to space, its
        // spacing is not a number and nothing is drawn.
        guard thickPx > 0 else { return }
        let lineCount = m.cellWidth / (2 * thickPx)
        guard lineCount > 0 else { return }
        let width = Double(m.cellWidth), height = Double(m.cellHeight), thick = Double(thickPx)
        let stride = (width / Double(lineCount)).rounded()
        // Only the lines that reach the visible part of the cell are stroked, at most a few thousand: the same
        // pixels for any cell that fits the canvas.
        let visible = Double(min(m.cellWidth, c.width))
        var drawn = 0
        for index in 0..<(lineCount * 2 + 1) {
            let i = Double(index - lineCount)
            let x0 = fromUpperLeft ? i * stride : width + i * stride
            let x1 = fromUpperLeft ? width + i * stride : i * stride
            if max(x0, x1) < -thick || min(x0, x1) > visible + thick { continue }
            c.line(from: CGPoint(x: x0, y: 0), to: CGPoint(x: x1, y: height), width: thick)
            drawn += 1
            if drawn >= 8192 { break }
        }
        c.clipToCell()
    }

    /// A circle of the cell's smaller side across, centred on a point of the cell, filled or as a light outline
    /// inside that size, kept inside the cell.
    static func circle(_ m: VTFontMetrics, _ c: inout VTSpriteCanvas, _ position: Alignment, filled: Bool) {
        let center = point(m, position)
        let r = 0.5 * min(Double(m.cellWidth), Double(m.cellHeight))
        let thick = Double(VTSpriteThickness.light.pixels(m.boxThickness))
        if filled {
            if r > 0 {
                c.fill { path in
                    path.addArc(center: center, radius: r, startAngle: 0, endAngle: 2 * .pi, clockwise: false)
                    path.closeSubpath()
                }
            }
        } else {
            // z2d draws a negative radius as the same circle from the opposite side.
            let radius = abs(r - thick / 2)
            if radius > 0, radius.isFinite {
                c.stroke(width: thick) { path in
                    path.addArc(center: center, radius: radius, startAngle: 0, endAngle: 2 * .pi, clockwise: false)
                    path.closeSubpath()
                }
            }
        }
        c.clipToCell()
    }
}
