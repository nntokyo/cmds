import CoreGraphics
import Foundation

/// Symbols for Legacy Computing Supplement, U+1CC00–1CEBF, as libghostty's
/// `font/sprite/draw/symbols_for_legacy_computing_supplement.zig` draws them: the box drawing pieces
/// U+1CC1B–1CC1E and U+1CE16–1CE19, separated block quadrants (U+1CC21–1CC2F) and sextants (U+1CE51–1CE8F), twelfth
/// and quarter circle pieces (U+1CC30–1CC3F), octants (U+1CD00–1CDE5), the white circle halves and ellipse halves
/// (U+1CE00, U+1CE01, U+1CE0B, U+1CE0C) and sixteenth blocks (U+1CE90–1CEAF). Everything else comes from the font,
/// as there.
enum VTSpriteLegacySupplement {
    static let codepoints: Set<UInt32> = Set(UInt32(0x1CC1B)...0x1CC1E)
        .union(UInt32(0x1CC21)...0x1CC3F)
        .union(UInt32(0x1CD00)...0x1CDE5)
        .union([0x1CE00, 0x1CE01, 0x1CE0B, 0x1CE0C])
        .union(UInt32(0x1CE16)...0x1CE19)
        .union(UInt32(0x1CE51)...0x1CEAF)

    /// Drawn with paths (antialiased); the rest are whole-pixel rectangles.
    static let antialiased: Set<UInt32> = Set(UInt32(0x1CC30)...0x1CC3F)
        .union([0x1CE00, 0x1CE01, 0x1CE0B, 0x1CE0C])

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func draw(_ cp: UInt32, _ c: inout VTSpriteCanvas, _ metrics: VTFontMetrics) {
        let m = VTSpriteLegacy.clamped(metrics)
        // libghostty's `width` and `height`: the canvas's size (both cells of a wide one).
        let w = c.width, h = c.height, t = m.boxThickness
        let quarters = [0, 0.25, 0.5, 0.75, 1]
        func sixteenth(_ x0: Int, _ x1: Int, _ y0: Int, _ y1: Int) {
            c.fill(m, quarters[x0], quarters[x1], quarters[y0], quarters[y1])
        }
        let vertical = VTSpriteBox.Lines(up: .light, down: .light)
        switch cp {
        // Box drawings: light horizontal and upper right, and lower right; light top and upper left; light bottom
        // and lower left.
        case 0x1CC1B:
            VTSpriteBox.linesChar(m, &c, VTSpriteBox.Lines(right: .light, left: .light))
            c.box(w - t, 0, w, floorDiv(h, 2))
        case 0x1CC1C:
            VTSpriteBox.linesChar(m, &c, VTSpriteBox.Lines(right: .light, left: .light))
            c.box(w - t, floorDiv(h, 2), w, h)
        case 0x1CC1D:
            c.box(0, 0, w, t)
            c.box(0, 0, t, floorDiv(h, 2))
        case 0x1CC1E:
            c.box(0, h - t, w, h)
            c.box(0, floorDiv(h, 2), t, h)
        case 0x1CC21...0x1CC2F: separatedQuadrants(cp, &c)
        case 0x1CC30: circlePiece(&c, m, 0, 0, 2, 2, .tl)
        case 0x1CC31: circlePiece(&c, m, 1, 0, 2, 2, .tl)
        case 0x1CC32: circlePiece(&c, m, 2, 0, 2, 2, .tr)
        case 0x1CC33: circlePiece(&c, m, 3, 0, 2, 2, .tr)
        case 0x1CC34: circlePiece(&c, m, 0, 1, 2, 2, .tl)
        case 0x1CC35: circlePiece(&c, m, 0, 0, 1, 1, .tl)
        case 0x1CC36: circlePiece(&c, m, 1, 0, 1, 1, .tr)
        case 0x1CC37: circlePiece(&c, m, 3, 1, 2, 2, .tr)
        case 0x1CC38: circlePiece(&c, m, 0, 2, 2, 2, .bl)
        case 0x1CC39: circlePiece(&c, m, 0, 1, 1, 1, .bl)
        case 0x1CC3A: circlePiece(&c, m, 1, 1, 1, 1, .br)
        case 0x1CC3B: circlePiece(&c, m, 3, 2, 2, 2, .br)
        case 0x1CC3C: circlePiece(&c, m, 0, 3, 2, 2, .bl)
        case 0x1CC3D: circlePiece(&c, m, 1, 3, 2, 2, .bl)
        case 0x1CC3E: circlePiece(&c, m, 2, 3, 2, 2, .br)
        case 0x1CC3F: circlePiece(&c, m, 3, 3, 2, 2, .br)
        case 0x1CD00...0x1CDE5: octant(cp, m, &c)
        case 0x1CE00:
            VTSpriteLegacy.circle(m, &c, .middleLeft, filled: false)
            VTSpriteLegacy.circle(m, &c, .middleRight, filled: false)
        case 0x1CE01:
            VTSpriteLegacy.circle(m, &c, .upperCenter, filled: false)
            VTSpriteLegacy.circle(m, &c, .lowerCenter, filled: false)
        case 0x1CE0B:
            circlePiece(&c, m, 0, 0, 1, 0.5, .tl)
            circlePiece(&c, m, 0, 0, 1, 0.5, .bl)
        case 0x1CE0C:
            circlePiece(&c, m, 1, 0, 1, 0.5, .tr)
            circlePiece(&c, m, 1, 0, 1, 0.5, .br)
        // Box drawings: light vertical and top right, bottom right, top left, bottom left.
        case 0x1CE16: VTSpriteBox.linesChar(m, &c, vertical); c.box(floorDiv(w, 2), 0, w, t)
        case 0x1CE17: VTSpriteBox.linesChar(m, &c, vertical); c.box(floorDiv(w, 2), h - t, w, h)
        case 0x1CE18: VTSpriteBox.linesChar(m, &c, vertical); c.box(0, 0, floorDiv(w, 2), t)
        case 0x1CE19: VTSpriteBox.linesChar(m, &c, vertical); c.box(0, h - t, floorDiv(w, 2), h)
        case 0x1CE51...0x1CE8F: separatedSextants(cp, &c)
        // One sixteenth blocks, four by four from the upper left.
        case 0x1CE90...0x1CE9F:
            let n = Int(cp) - 0x1CE90, x = n % 4, y = n / 4
            sixteenth(x, x + 1, y, y + 1)
        case 0x1CEA0: sixteenth(2, 4, 3, 4)
        case 0x1CEA1: sixteenth(1, 4, 3, 4)
        case 0x1CEA2: sixteenth(0, 3, 3, 4)
        case 0x1CEA3: sixteenth(0, 2, 3, 4)
        case 0x1CEA4: sixteenth(0, 1, 2, 4)
        case 0x1CEA5: sixteenth(0, 1, 1, 4)
        case 0x1CEA6: sixteenth(0, 1, 0, 3)
        case 0x1CEA7: sixteenth(0, 1, 0, 2)
        case 0x1CEA8: sixteenth(0, 2, 0, 1)
        case 0x1CEA9: sixteenth(0, 3, 0, 1)
        case 0x1CEAA: sixteenth(1, 4, 0, 1)
        case 0x1CEAB: sixteenth(2, 4, 0, 1)
        case 0x1CEAC: sixteenth(3, 4, 0, 2)
        case 0x1CEAD: sixteenth(3, 4, 0, 3)
        case 0x1CEAE: sixteenth(3, 4, 1, 4)
        case 0x1CEAF: sixteenth(3, 4, 2, 4)
        default: break
        }
    }

    /// Zig's `@divFloor`.
    private static func floorDiv(_ a: Int, _ b: Int) -> Int {
        let q = a / b
        return (a % b != 0 && (a < 0) != (b < 0)) ? q - 1 : q
    }

    /// The octants' cells as bits (bit 0 the upper left, bit 1 the upper right, down to bit 7 the lower right) in
    /// codepoint order, as libghostty's `octants.txt` lists them: every pattern but those other blocks already draw.
    static let octants: [UInt8] = [
        0x04, 0x06, 0x07, 0x08, 0x09, 0x0B, 0x0C, 0x0D, 0x0E, 0x10, 0x11, 0x12, 0x13, 0x15, 0x16, 0x17,
        0x18, 0x19, 0x1A, 0x1B, 0x1C, 0x1D, 0x1E, 0x1F, 0x20, 0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27,
        0x29, 0x2A, 0x2B, 0x2C, 0x2D, 0x2E, 0x2F, 0x30, 0x31, 0x32, 0x33, 0x34, 0x35, 0x36, 0x37, 0x38,
        0x39, 0x3A, 0x3B, 0x3C, 0x3D, 0x3E, 0x41, 0x42, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49, 0x4A,
        0x4B, 0x4C, 0x4D, 0x4E, 0x4F, 0x51, 0x52, 0x53, 0x54, 0x56, 0x57, 0x58, 0x59, 0x5B, 0x5C, 0x5D,
        0x5E, 0x60, 0x61, 0x62, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69, 0x6A, 0x6B, 0x6C, 0x6D, 0x6E,
        0x6F, 0x70, 0x71, 0x72, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7A, 0x7B, 0x7C, 0x7D, 0x7E,
        0x7F, 0x81, 0x82, 0x83, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89, 0x8A, 0x8B, 0x8C, 0x8D, 0x8E, 0x8F,
        0x90, 0x91, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9A, 0x9B, 0x9C, 0x9D, 0x9E, 0x9F,
        0xA1, 0xA2, 0xA3, 0xA4, 0xA6, 0xA7, 0xA8, 0xA9, 0xAB, 0xAC, 0xAD, 0xAE, 0xB0, 0xB1, 0xB2, 0xB3,
        0xB4, 0xB5, 0xB6, 0xB7, 0xB8, 0xB9, 0xBA, 0xBB, 0xBC, 0xBD, 0xBE, 0xBF, 0xC1, 0xC2, 0xC3, 0xC4,
        0xC5, 0xC6, 0xC7, 0xC8, 0xC9, 0xCA, 0xCB, 0xCC, 0xCD, 0xCE, 0xCF, 0xD0, 0xD1, 0xD2, 0xD3, 0xD4,
        0xD5, 0xD6, 0xD7, 0xD8, 0xD9, 0xDA, 0xDB, 0xDC, 0xDD, 0xDE, 0xDF, 0xE0, 0xE1, 0xE2, 0xE3, 0xE4,
        0xE5, 0xE6, 0xE7, 0xE8, 0xE9, 0xEA, 0xEB, 0xEC, 0xED, 0xEE, 0xEF, 0xF1, 0xF2, 0xF3, 0xF4, 0xF6,
        0xF7, 0xF8, 0xF9, 0xFB, 0xFD, 0xFE,
    ]

    /// The cell in two columns of four rows.
    static func octant(_ cp: UInt32, _ m: VTFontMetrics, _ c: inout VTSpriteCanvas) {
        let index = Int(cp) - 0x1CD00
        guard octants.indices.contains(index) else { return }
        let bits = octants[index]
        for row in 0..<4 {
            let y0 = Double(row) / 4, y1 = Double(row + 1) / 4
            if bits & (1 << (2 * row)) != 0 { c.fill(m, 0, 0.5, y0, y1) }
            if bits & (1 << (2 * row + 1)) != 0 { c.fill(m, 0.5, 1, y0, y1) }
        }
    }

    /// Four blocks with a gap of a twelfth of the width (at least a pixel) around and twice that between them;
    /// the codepoint's low four bits are the upper left, upper right, lower left and lower right.
    static func separatedQuadrants(_ cp: UInt32, _ c: inout VTSpriteCanvas) {
        let quad = (Int(cp) - 0x1CC20) & 0xF
        let width = c.width, height = c.height
        let gap = max(1, width / 12)
        let midGapX = gap * 2 + width % 2, midGapY = gap * 2 + height % 2
        // Even by construction (`@divExact` there).
        let w = (width - gap * 2 - midGapX) / 2, h = (height - gap * 2 - midGapY) / 2
        let right = gap + w + midGapX, lower = gap + h + midGapY
        if quad & 1 != 0 { c.box(gap, gap, gap + w, gap + h) }
        if quad & 2 != 0 { c.box(right, gap, right + w, gap + h) }
        if quad & 4 != 0 { c.box(gap, lower, gap + w, lower + h) }
        if quad & 8 != 0 { c.box(right, lower, right + w, lower + h) }
    }

    /// Six blocks in two columns of three rows, separated as the quadrants, the leftover height in the middle row;
    /// the codepoint's low six bits are the blocks from the upper left, row by row.
    static func separatedSextants(_ cp: UInt32, _ c: inout VTSpriteCanvas) {
        let sex = (Int(cp) - 0x1CE50) & 0x3F
        let width = c.width, height = c.height
        let gap = max(1, width / 12)
        let midGapX = gap * 2 + width % 2
        let midGapY = gap * 2 + (height % 3) / 2
        let w = (width - gap * 2 - midGapX) / 2
        let h = floorDiv(height - gap * 2 - midGapY * 2, 3)
        let hm = height - gap * 2 - midGapY * 2 - h * 2
        let right = gap + w + midGapX
        let middle = gap + h + midGapY, lower = middle + hm + midGapY
        if sex & 1 != 0 { c.box(gap, gap, gap + w, gap + h) }
        if sex & 2 != 0 { c.box(right, gap, right + w, gap + h) }
        if sex & 4 != 0 { c.box(gap, middle, gap + w, middle + hm) }
        if sex & 8 != 0 { c.box(right, middle, right + w, middle + hm) }
        if sex & 16 != 0 { c.box(gap, lower, gap + w, lower + h) }
        if sex & 32 != 0 { c.box(right, lower, right + w, lower + h) }
    }

    /// A quarter of an ellipse `w` × `h` cells in radius, stroked at the line thickness inside its bounds, its
    /// `corner` quarter seen from the cell (`x`, `y`) of the ellipse's bounding box; kept inside the cell.
    // swiftlint:disable:next function_parameter_count
    static func circlePiece(_ c: inout VTSpriteCanvas, _ m: VTFontMetrics, _ x: Double, _ y: Double, _ w: Double,
                            _ h: Double, _ corner: VTSpriteBox.Corner) {
        let width = Double(c.width), height = Double(c.height)
        let wdth = width * w, hght = height * h
        let xp = width * x, yp = height * y
        // Coefficient for approximating a circular arc with a cubic curve.
        let k = (2.0.squareRoot() - 1) * 4 / 3
        let cw = k * wdth, ch = k * hght
        let thick = Double(m.boxThickness), ht = thick / 2
        func p(_ px: Double, _ py: Double) -> CGPoint { CGPoint(x: px - xp, y: py - yp) }
        c.stroke(width: thick) { path in
            switch corner {
            case .tl:
                path.move(to: p(wdth, ht))
                path.addCurve(to: p(ht, hght), control1: p(wdth - cw, ht), control2: p(ht, hght - ch))
            case .tr:
                path.move(to: p(wdth, ht))
                path.addCurve(to: p(wdth * 2 - ht, hght), control1: p(wdth + cw, ht),
                              control2: p(wdth * 2 - ht, hght - ch))
            case .bl:
                path.move(to: p(ht, hght))
                path.addCurve(to: p(wdth, hght * 2 - ht), control1: p(ht, hght + ch),
                              control2: p(wdth - cw, hght * 2 - ht))
            case .br:
                path.move(to: p(wdth * 2 - ht, hght))
                path.addCurve(to: p(wdth, hght * 2 - ht), control1: p(wdth * 2 - ht, hght + ch),
                              control2: p(wdth + cw, hght * 2 - ht))
            }
        }
        c.clipToCell()
    }
}
