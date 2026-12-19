import CoreGraphics
import Foundation

/// An 8-bit coverage bitmap of one cell with room around it (#1047 stage 4 step 3), as libghostty's
/// `font/sprite/canvas.zig`: drawing coordinates start at the cell's top-left corner, inside a padding of a quarter
/// of the cell on each side that glyphs may draw into. Rectangles set whole pixels; lines and curves are
/// antialiased (Core Graphics here, z2d there).
public struct VTSpriteCanvas: Equatable {
    public let width: Int
    public let height: Int
    public let paddingX: Int
    public let paddingY: Int
    /// Row-major, `(width + 2 * paddingX) × (height + 2 * paddingY)`, top row first; 0 is empty, 255 full.
    public internal(set) var pixels: [UInt8]

    public var stride: Int { width + 2 * paddingX }
    public var rows: Int { height + 2 * paddingY }

    /// Sizes below 0 count as 0; above 4096 pixels a side as 4096 (no cell is that large).
    public init(width: Int, height: Int, paddingX: Int, paddingY: Int) {
        func clamp(_ value: Int) -> Int { min(max(value, 0), 4096) }
        self.width = clamp(width)
        self.height = clamp(height)
        self.paddingX = clamp(paddingX)
        self.paddingY = clamp(paddingY)
        pixels = [UInt8](repeating: 0, count: (self.width + 2 * self.paddingX) * (self.height + 2 * self.paddingY))
    }

    /// The pixel at cell coordinates (negative and past the cell reach the padding); outside the bitmap ignored.
    mutating func pixel(_ x: Int, _ y: Int, _ value: UInt8) {
        let px = x + paddingX, py = y + paddingY
        guard px >= 0, py >= 0, px < stride, py < rows else { return }
        pixels[py * stride + px] = value
    }

    func value(_ x: Int, _ y: Int) -> UInt8 {
        let px = x + paddingX, py = y + paddingY
        guard px >= 0, py >= 0, px < stride, py < rows else { return 0 }
        return pixels[py * stride + px]
    }

    /// Only the part inside the bitmap is visited, however large the rectangle.
    mutating func rect(x: Int, y: Int, width: Int, height: Int, _ value: UInt8 = 255) {
        guard width > 0, height > 0 else { return }
        let x0 = max(x, -paddingX), y0 = max(y, -paddingY)
        let x1 = min(x.addingReportingOverflow(width).overflow ? Int.max : x + width, self.width + paddingX)
        let y1 = min(y.addingReportingOverflow(height).overflow ? Int.max : y + height, self.height + paddingY)
        guard x0 < x1, y0 < y1 else { return }
        for row in y0..<y1 {
            for column in x0..<x1 { pixels[(row + paddingY) * stride + column + paddingX] = value }
        }
    }

    /// The rectangle between two corners, in either order.
    mutating func box(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int, _ value: UInt8 = 255) {
        rect(x: min(x0, x1), y: min(y0, y1), width: abs(x1 - x0), height: abs(y1 - y0), value)
    }

    /// Strokes a path (cell coordinates, y down) with butt caps, antialiased, painting full coverage over what is
    /// there (z2d's opaque pattern with the `.over` operator on an alpha surface).
    mutating func stroke(width lineWidth: Double, cap: CGLineCap = .butt, _ build: (CGMutablePath) -> Void) {
        // Nothing for a width of 0 or less.
        guard lineWidth > 0, lineWidth.isFinite else { return }
        let path = CGMutablePath()
        build(path)
        // The outline filled (non-zero), as z2d fills the stroke's polygon; Core Graphics' own stroking leaves out
        // the thin tip of a sharp mitred corner.
        let outline = path.copy(strokingWithWidth: lineWidth, lineCap: cap, lineJoin: .miter, miterLimit: 10)
        draw { context in
            context.addPath(outline)
            context.fillPath(using: .winding)
        }
    }

    /// Fills a path (non-zero winding), antialiased, at `value` (a shade; 255 is full).
    mutating func fill(value: UInt8 = 255, _ build: (CGMutablePath) -> Void) {
        let path = CGMutablePath()
        build(path)
        draw { context in
            context.setFillColor(gray: 0, alpha: CGFloat(value) / 255)
            context.addPath(path)
            context.fillPath()
        }
    }

    /// Every pixel of the bitmap, padding included, turned to its opposite (`Canvas.invert`).
    mutating func invert() {
        for index in pixels.indices { pixels[index] = 255 - pixels[index] }
    }

    /// Empties the padding: what libghostty's glyphs that set their clip to the padding leave out
    /// (`clip_left = padding_x` and so on, which the atlas and the reference images drop).
    mutating func clipToCell() {
        for row in 0..<rows {
            for column in 0..<stride
            where row < paddingY || row >= paddingY + height || column < paddingX || column >= paddingX + width {
                pixels[row * stride + column] = 0
            }
        }
    }

    /// Mirrors the whole bitmap left to right (padding included, which is the same on both sides).
    mutating func flipHorizontal() {
        for row in 0..<rows {
            let start = row * stride
            pixels[start..<(start + stride)].reverse()
        }
    }

    mutating func line(from p0: CGPoint, to p1: CGPoint, width lineWidth: Double) {
        stroke(width: lineWidth) { path in
            path.move(to: p0)
            path.addLine(to: p1)
        }
    }

    /// Draws into the bitmap through an alpha-only Core Graphics context with y pointing down and the origin at the
    /// cell's top-left corner.
    private mutating func draw(_ body: (CGContext) -> Void) {
        let stride = self.stride, rows = self.rows, paddingX = self.paddingX, paddingY = self.paddingY
        pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: stride, height: rows, bitsPerComponent: 8,
                                          bytesPerRow: stride, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return }
            context.translateBy(x: 0, y: CGFloat(rows))
            context.scaleBy(x: 1, y: -1)
            context.translateBy(x: CGFloat(paddingX), y: CGFloat(paddingY))
            context.setShouldAntialias(true)
            context.setAllowsAntialiasing(true)
            context.setFillColor(gray: 0, alpha: 1)
            context.setStrokeColor(gray: 0, alpha: 1)
            body(context)
        }
    }
}

/// Characters libghostty draws itself instead of taking them from the font (`font/sprite/Face.zig`), so lines
/// join across cells whatever the font. Ported so far: box drawing (U+2500–257F), block elements (U+2580–259F), the
/// corner triangles of the geometric shapes, braille patterns (U+2800–28FF), the powerline symbols and branch
/// drawing (U+F5D0–F60D), the symbols for legacy computing (U+1FB00–1FBEF) and their supplement (U+1CC00–1CEBF).
public enum VTSprite {
    /// Whether `codepoint` is drawn here.
    public static func draws(_ codepoint: UInt32) -> Bool {
        (0x2500...0x259F).contains(codepoint) || (0x2800...0x28FF).contains(codepoint)
            || VTSpriteGeometric.codepoints.contains(codepoint) || VTSpritePowerline.codepoints.contains(codepoint)
            || (0xF5D0...0xF60D).contains(codepoint) || VTSpriteLegacy.codepoints.contains(codepoint)
            || VTSpriteLegacySupplement.codepoints.contains(codepoint)
    }

    /// The glyph for `codepoint` drawn over `cells` cells of `metrics` (2 for a wide character), with a padding of a
    /// quarter of that on each side; nil when not drawn here. As `Face.renderGlyph`: the box drawing and blocks keep
    /// to the first cell's size, braille spreads over the whole width.
    public static func render(_ codepoint: UInt32, metrics: VTFontMetrics, cells: Int = 1) -> VTSpriteCanvas? {
        guard draws(codepoint) else { return nil }
        // At most 4096 pixels a side (the canvas's limit), so the padding is a quarter of what is drawn.
        let width = min(max(metrics.cellWidth, 0) * min(max(cells, 1), 16), 4096)
        let height = min(max(metrics.cellHeight, 0), 4096)
        var canvas = VTSpriteCanvas(width: width, height: height, paddingX: width / 4, paddingY: height / 4)
        draw(codepoint, on: &canvas, metrics: metrics)
        return canvas
    }

    static func draw(_ codepoint: UInt32, on canvas: inout VTSpriteCanvas, metrics: VTFontMetrics) {
        switch codepoint {
        case 0x2500...0x257F: VTSpriteBox.draw(codepoint, &canvas, metrics)
        case 0x2580...0x259F: VTSpriteBlock.draw(codepoint, &canvas, metrics)
        case 0x25E2...0x25FF: VTSpriteGeometric.draw(codepoint, &canvas, metrics)
        case 0x2800...0x28FF:
            VTSpriteBraille.draw(codepoint, &canvas, width: canvas.width, height: canvas.height)
        case 0xE0B0...0xE0D4: VTSpritePowerline.draw(codepoint, &canvas, metrics)
        case 0xF5D0...0xF60D: VTSpriteBranch.draw(codepoint, &canvas, metrics)
        case 0x1CC00...0x1CEBF: VTSpriteLegacySupplement.draw(codepoint, &canvas, metrics)
        case 0x1FB00...0x1FBEF: VTSpriteLegacy.draw(codepoint, &canvas, metrics)
        default: break
        }
    }
}

// MARK: Shared (draw/common.zig)

enum VTSpriteThickness {
    case superLight, light, heavy

    func pixels(_ base: Int) -> Int {
        switch self {
        case .superLight: return max(base / 2, 1)
        case .light: return base
        case .heavy: return base * 2
        }
    }
}

/// Shades of a block (`Shade`).
enum VTSpriteShade: UInt8 {
    case off = 0x00, light = 0x40, medium = 0x80, dark = 0xC0, on = 0xFF
}

/// A fraction of the cell (`Fraction`): `min` rounds from the far edge, `max` from the near one, so two fills that
/// meet at the same fraction share no pixel and leave none out.
enum VTSpriteFraction {
    static func min(_ fraction: Double, _ size: Int) -> Int {
        let s = Double(size)
        return Int(s - ((1 - fraction) * s).rounded())
    }

    static func max(_ fraction: Double, _ size: Int) -> Int {
        Int((fraction * Double(size)).rounded())
    }
}

extension VTSpriteCanvas {
    /// `common.fill`: the part of the cell between fractions.
    mutating func fill(_ metrics: VTFontMetrics, _ x0: Double, _ x1: Double, _ y0: Double, _ y1: Double) {
        box(VTSpriteFraction.min(x0, metrics.cellWidth), VTSpriteFraction.min(y0, metrics.cellHeight),
            VTSpriteFraction.max(x1, metrics.cellWidth), VTSpriteFraction.max(y1, metrics.cellHeight))
    }

    mutating func hlineMiddle(_ metrics: VTFontMetrics, _ thickness: VTSpriteThickness) {
        let px = thickness.pixels(metrics.boxThickness)
        hline(0, metrics.cellWidth, Swift.max(metrics.cellHeight - px, 0) / 2, px)
    }

    mutating func vlineMiddle(_ metrics: VTFontMetrics, _ thickness: VTSpriteThickness) {
        let px = thickness.pixels(metrics.boxThickness)
        vline(0, metrics.cellHeight, Swift.max(metrics.cellWidth - px, 0) / 2, px)
    }

    mutating func hline(_ x1: Int, _ x2: Int, _ y: Int, _ thickness: Int) {
        box(x1, y, x2, y + thickness)
    }

    mutating func vline(_ y1: Int, _ y2: Int, _ x: Int, _ thickness: Int) {
        box(x, y1, x + thickness, y2)
    }
}
