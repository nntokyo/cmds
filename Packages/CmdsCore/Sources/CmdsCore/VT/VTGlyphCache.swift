import CoreGraphics
import CoreText
import Foundation

/// A glyph in an atlas and where it goes in its cell (libghostty `font/Glyph.zig`).
public struct VTGlyph: Equatable, Sendable {
    public var region: VTGlyphAtlas.Region
    /// From the cell's left edge to the bitmap's, in pixels.
    public var offsetX: Int
    /// From the cell's bottom edge up to the bitmap's top edge, in pixels.
    public var offsetY: Int
    /// In the colour atlas (an emoji), else in the grayscale one.
    public var isColor: Bool

    /// Nothing to draw (a space).
    public var isEmpty: Bool { region.width == 0 || region.height == 0 }

    static let empty = VTGlyph(region: .init(x: 0, y: 0, width: 0, height: 0), offsetX: 0, offsetY: 0,
                               isColor: false)
}

/// Rasterized glyphs for one font at one size and scale (#1047 stage 4 step 4), as `font/SharedGrid.zig` keeps them:
/// each is drawn once into the grayscale or the colour atlas, which doubles when full. The box drawing, block and
/// powerline characters come from `VTSprite` unless `font-codepoint-map` names a font, everything else from the font
/// `VTFontResolver` picks.
///
/// Not thread-safe: one renderer owns it and its resolver. Glyphs touch each other in the atlas, so the renderer reads
/// whole texels (libghostty's shader samples the nearest), and it divides by the atlas's size only after it has asked
/// for all of a frame's glyphs, as any of them may grow it. A glyph that finds no room at `VTGlyphAtlas.maximumSize`
/// stays missing; a new cache starts empty.
public final class VTGlyphCache {
    public let metrics: VTFontMetrics
    public private(set) var grayscale: VTGlyphAtlas
    public private(set) var color: VTGlyphAtlas
    private let resolver: VTFontResolver
    private var glyphs: [Key: VTGlyph?] = [:]
    /// What was asked for before, so a cell drawn again asks neither Core Text nor the resolver.
    private var characters: [Request: VTGlyph?] = [:]

    private struct Request: Hashable {
        let codepoint: UInt32
        let style: VTFontStyle
        let presentation: VTPresentation?
        let cells: Int
        let constraint: VTGlyphConstraint
        let room: Int
    }

    private enum Key: Hashable {
        case sprite(UInt32, cells: Int)
        case special(VTSpecialSprite, cells: Int)
        case glyph(CGGlyph, face: Int, constraint: VTGlyphConstraint, cells: Int)
    }

    public init(resolver: VTFontResolver, metrics: VTFontMetrics, atlasSize: Int = 512) {
        self.resolver = resolver
        self.metrics = metrics
        grayscale = VTGlyphAtlas(size: atlasSize, format: .grayscale)
        color = VTGlyphAtlas(size: atlasSize, format: .bgra)
    }

    /// The glyph of `codepoint` in a character `cells` wide. `constraint` (`VTSymbols` has a cell's) applies to text glyphs (emoji have their
    /// own), with room for `room` cells (`cells` when nil). Nil when no font has it or the atlas is at its limit; empty
    /// when there is nothing to draw, or when it is over 4096 pixels a side.
    public func glyph(for codepoint: UInt32, style: VTFontStyle = .regular, presentation: VTPresentation? = nil,
                      cells: Int = 1, constraint: VTGlyphConstraint = .none, room: Int? = nil) -> VTGlyph? {
        // A terminal character is one or two cells wide.
        let cells = min(max(cells, 1), 2)
        let key = Request(codepoint: codepoint, style: style, presentation: presentation, cells: cells,
                          constraint: constraint, room: Self.room(room ?? cells))
        if let known = characters[key] { return known }
        let made: VTGlyph?
        // `CodepointResolver.getIndex`: a sprite whatever presentation is asked for, unless the user wants a font's.
        if resolver.drawsSprite(codepoint) {
            made = cached(.sprite(codepoint, cells: cells)) { drawSprite(codepoint, cells: cells) }
        } else if let found = resolver.resolve(codepoint, style: style, presentation: presentation) {
            made = glyph(found.glyph, face: found.faceIndex, constraint: constraint, room: key.room)
        } else {
            made = nil
        }
        characters.updateValue(made, forKey: key)
        return made
    }

    /// A cursor over a character `cells` wide, or a line over one cell: as in libghostty, lines are drawn cell by cell,
    /// under both cells of a wide character, so waves and dashes keep their size. Nil when the atlas is at its limit.
    public func glyph(for sprite: VTSpecialSprite, cells: Int = 1) -> VTGlyph? {
        let cells = sprite.isCursor ? min(max(cells, 1), 2) : 1
        return cached(.special(sprite, cells: cells)) {
            store(VTSprite.render(sprite, metrics: metrics, cells: cells))
        }
    }

    /// A glyph of one of the resolver's faces (what shaping gives).
    public func glyph(_ glyph: CGGlyph, face index: Int, constraint: VTGlyphConstraint = .none,
                      room: Int = 1) -> VTGlyph? {
        guard resolver.faces.indices.contains(index) else { return nil }
        let face = resolver.faces[index]
        let constraint = face.isColorGlyph(glyph) ? .emoji : constraint
        // Without a constraint the room changes nothing: drawn once.
        let room = constraint == .none ? 1 : Self.room(room)
        return cached(.glyph(glyph, face: index, constraint: constraint, cells: room)) {
            draw(glyph, face, constraint, room: room)
        }
    }

    /// libghostty's `constraint_width` holds 1 or 2.
    private static func room(_ cells: Int) -> Int { min(max(cells, 1), 2) }

    private func cached(_ key: Key, _ make: () -> VTGlyph?) -> VTGlyph? {
        if let known = glyphs[key] { return known }
        let made = make()
        glyphs.updateValue(made, forKey: key)
        return made
    }

    // MARK: Drawing

    /// Room in an atlas, doubled as often as needed.
    private static func store(_ pixels: [UInt8], sourceWidth: Int, x: Int, y: Int, width: Int, height: Int,
                              in atlas: inout VTGlyphAtlas) -> VTGlyphAtlas.Region? {
        while true {
            if let region = atlas.reserve(width: width, height: height) {
                atlas.set(region, from: pixels, sourceWidth: sourceWidth, sourceX: x, sourceY: y)
                return region
            }
            guard atlas.size < VTGlyphAtlas.maximumSize else { return nil }
            atlas.grow(to: atlas.size * 2)
        }
    }

    private func drawSprite(_ codepoint: UInt32, cells: Int) -> VTGlyph? {
        VTSprite.render(codepoint, metrics: metrics, cells: cells).flatMap(store)
    }

    /// `sprite/Face.zig` `renderGlyph` with `canvas.zig`'s trim: only the rows and columns with something in them. A
    /// canvas not as tall as the cell is centred in it.
    private func store(_ canvas: VTSpriteCanvas) -> VTGlyph? {
        let stride = canvas.stride
        var left = stride, right = -1, top = canvas.rows, bottom = -1
        for y in 0..<canvas.rows {
            for x in 0..<stride where canvas.pixels[y * stride + x] != 0 {
                left = min(left, x)
                right = max(right, x)
                top = min(top, y)
                bottom = y
            }
        }
        guard right >= left, bottom >= top else { return .empty }
        guard let region = Self.store(canvas.pixels, sourceWidth: stride, x: left, y: top, width: right - left + 1,
                                      height: bottom - top + 1, in: &grayscale) else { return nil }
        return VTGlyph(region: region, offsetX: left - canvas.paddingX,
                       offsetY: canvas.height + canvas.paddingY - top + (metrics.cellHeight - canvas.height) / 2,
                       isColor: false)
    }

    /// `face/coretext.zig` `renderGlyph`.
    private func draw(_ glyph: CGGlyph, _ face: VTFontResolver.Face, _ constraint: VTGlyphConstraint,
                      room: Int) -> VTGlyph? {
        var glyph = glyph
        var rect = CTFontGetBoundingRectsForGlyphs(face.font, .horizontal, &glyph, nil, 1)
        let isColor = face.isColorGlyph(glyph)
        // The stroke of a made bold adds half its width on each edge; bitmaps are not stroked, and there is none
        // around nothing (libghostty stores a blank bitmap for a made bold space).
        let stroke = rect.isEmpty || isColor && face.hasBitmapGlyphs ? nil : face.syntheticBold
        if let stroke { rect = rect.insetBy(dx: -stroke / 2, dy: -stroke / 2) }
        // No outline, or one too small to show.
        guard rect.width >= 0.25, rect.height >= 0.25, rect.width.isFinite, rect.height.isFinite else { return .empty }
        var box = constraint.constrain(.init(width: rect.width, height: rect.height, x: rect.minX,
                                             y: rect.minY + Double(metrics.cellBaseline)),
                                       metrics: metrics, cells: room)
        if constraint.size != .stretch {
            // Centred in a cell rounded wider than the face; in one rounded narrower only the fraction counts.
            let dx = (Double(metrics.cellWidth) - metrics.faceWidth) / 2
            box.x += dx < 0 ? dx - dx.rounded(.towardZero) : dx
        }
        if isColor, face.hasBitmapGlyphs {
            // Bitmaps are drawn on whole pixels.
            let cellWidth = Double(metrics.cellWidth), cellHeight = Double(metrics.cellHeight)
            box.width = cellWidth - (cellWidth - box.width - box.x).rounded() - box.x.rounded()
            box.height = cellHeight - (cellHeight - box.height - box.y).rounded() - box.y.rounded()
            box.x = box.x.rounded()
            box.y = box.y.rounded()
        }
        // Smoothing makes the text up to a pixel thicker on each side; bitmaps stay as they are.
        let look = resolver.look, edge = look.thickens && !(isColor && face.hasBitmapGlyphs) ? 1.0 : 0
        let left = box.x.rounded(.down) - edge, bottom = box.y.rounded(.down) - edge
        let width = (box.width + (box.x - left)).rounded(.up) + edge, height = (box.height + (box.y - bottom)).rounded(.up) + edge
        guard width >= 1, height >= 1, width <= 4096, height <= 4096, abs(left) < 1e6, abs(bottom) < 1e6 else {
            return .empty
        }
        let columns = Int(width), rows = Int(height), depth = isColor ? 4 : 1
        var pixels = [UInt8](repeating: 0, count: columns * rows * depth)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            let space = CGColorSpace(name: isColor ? CGColorSpace.displayP3 : CGColorSpace.linearGray)
            let info = isColor ? CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
                : CGImageAlphaInfo.alphaOnly.rawValue
            guard let space, let context = CGContext(data: buffer.baseAddress, width: columns, height: rows,
                                                     bitsPerComponent: 8, bytesPerRow: columns * depth, space: space,
                                                     bitmapInfo: info) else { return false }
            context.setAllowsFontSmoothing(true)
            context.setShouldSmoothFonts(look.thickens)
            context.setAllowsFontSubpixelPositioning(true)
            context.setShouldSubpixelPositionFonts(true)
            // The position is worked out here to a fraction of a pixel: not rounded again.
            context.setAllowsFontSubpixelQuantization(false)
            context.setShouldSubpixelQuantizeFonts(false)
            context.setAllowsAntialiasing(true)
            context.setShouldAntialias(true)
            if isColor {
                context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
                context.setStrokeColor(red: 1, green: 1, blue: 1, alpha: 1)
            } else {
                // How dark the text is said to be decides how much smoothing thickens it.
                let gray = CGFloat(look.strength) / 255
                context.setFillColor(gray: gray, alpha: 1)
                context.setStrokeColor(gray: gray, alpha: 1)
            }
            if let stroke {
                context.setTextDrawingMode(.fillStroke)
                context.setLineWidth(stroke)
            }
            context.translateBy(x: box.x - left, y: box.y - bottom)
            context.scaleBy(x: box.width / rect.width, y: box.height / rect.height)
            var position = CGPoint(x: -rect.minX, y: -rect.minY)
            CTFontDrawGlyphs(face.font, &glyph, &position, 1, context)
            return true
        }
        guard drawn else { return nil }
        let region = isColor
            ? Self.store(pixels, sourceWidth: columns, x: 0, y: 0, width: columns, height: rows, in: &color)
            : Self.store(pixels, sourceWidth: columns, x: 0, y: 0, width: columns, height: rows, in: &grayscale)
        guard let region else { return nil }
        return VTGlyph(region: region, offsetX: Int(left), offsetY: Int(bottom) + rows, isColor: isColor)
    }
}
