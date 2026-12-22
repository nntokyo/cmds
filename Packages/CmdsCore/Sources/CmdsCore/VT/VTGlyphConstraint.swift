import Foundation

/// How a glyph is sized and placed in its cells (#1047 stage 4 step 4), as libghostty's `font/Glyph.zig`
/// `RenderOptions.Constraint`: symbols are scaled down to fit, emoji scaled to cover two cells. Coordinates are in
/// pixels from the first cell's bottom left corner, y up.
public struct VTGlyphConstraint: Hashable, Sendable {
    public struct Box: Equatable, Sendable {
        public var width: Double
        public var height: Double
        public var x: Double
        public var y: Double

        public init(width: Double, height: Double, x: Double, y: Double) {
            self.width = width
            self.height = height
            self.x = x
            self.y = y
        }
    }

    public enum Size: Hashable, Sendable {
        case none
        /// Scaled down when it does not fit, keeping its proportions.
        case fit
        /// Scaled up or down to the bounds, keeping its proportions.
        case cover
        /// As `fit`, and scaled up when it does not cover one cell (Nerd Font icons).
        case fitCover1
        /// Stretched to the bounds both ways.
        case stretch
    }

    /// `center1` centres in the first cell, also with room for more.
    public enum Align: Hashable, Sendable {
        case none, start, end, center, center1
    }

    public enum Height: Hashable, Sendable {
        case cell, icon
    }

    public var size = Size.none
    public var alignVertical = Align.none
    public var alignHorizontal = Align.none
    /// Parts of the face's height and width left free.
    public var padTop = 0.0, padLeft = 0.0, padRight = 0.0, padBottom = 0.0
    /// The glyph within the box of the group of glyphs it is scaled with.
    public var relativeWidth = 1.0, relativeHeight = 1.0, relativeX = 0.0, relativeY = 0.0
    /// The widest a stretched glyph gets for its height.
    public var maxXYRatio: Double?
    /// At most this many cells are used (1 or 2).
    public var maxCells = 2
    public var height = Height.cell

    public init() {}

    public static let none = VTGlyphConstraint()

    /// A symbol without rules of its own.
    public static let symbol: VTGlyphConstraint = {
        var c = VTGlyphConstraint()
        c.size = .fit
        return c
    }()

    /// Every emoji (`SharedGrid.renderGlyph`): as large as its cells allow, centred, not quite touching their edges.
    public static let emoji: VTGlyphConstraint = {
        var c = VTGlyphConstraint()
        c.size = .cover
        c.alignHorizontal = .center
        c.alignVertical = .center
        c.padLeft = 0.025
        c.padRight = 0.025
        return c
    }()

    /// The glyph's box after the constraint, with room for `cells` cells.
    public func constrain(_ glyph: Box, metrics: VTFontMetrics, cells: Int) -> Box {
        guard size != .none || alignHorizontal != .none || alignVertical != .none else { return glyph }
        guard size == .stretch else { return inner(glyph, metrics, cells) }
        // Stretched glyphs meet their neighbours: they go by the cell, not the face, and never past it.
        var m = metrics, c = self
        m.faceWidth = Double(m.cellWidth)
        m.faceHeight = Double(m.cellHeight)
        m.faceY = 0
        c.padTop = max(0, padTop)
        c.padLeft = max(0, padLeft)
        c.padRight = max(0, padRight)
        c.padBottom = max(0, padBottom)
        return c.inner(glyph, m, cells)
    }

    private func inner(_ glyph: Box, _ metrics: VTFontMetrics, _ available: Int) -> Box {
        // A very wide face never stretches a glyph over two cells.
        let cells = size == .stretch && metrics.faceWidth > 0.9 * metrics.faceHeight
            ? 1 : max(min(maxCells, available, 2), 1)
        // The rules are worked out for the group's box, then applied to the glyph.
        let groupWidth = glyph.width / relativeWidth, groupHeight = glyph.height / relativeHeight
        var group = Box(width: groupWidth, height: groupHeight, x: glyph.x - groupWidth * relativeX,
                        y: glyph.y - groupHeight * relativeY)
        let factor = factors(group, metrics, cells)
        let centerX = group.x + group.width / 2, centerY = group.y + group.height / 2
        group.width *= factor.x
        group.height *= factor.y
        group.x = centerX - group.width / 2
        group.y = centerY - group.height / 2
        group.y = alignedY(group, metrics)
        group.x = alignedX(group, metrics, cells)
        return Box(width: factor.x * glyph.width, height: factor.y * glyph.height,
                   x: group.x + group.width * relativeX, y: group.y + group.height * relativeY)
    }

    private func factors(_ group: Box, _ metrics: VTFontMetrics, _ cells: Int) -> (x: Double, y: Double) {
        guard size != .none else { return (1, 1) }
        let targetWidth = (Double(cells) - (padLeft + padRight)) * metrics.faceWidth
        let fullHeight = height == .cell ? metrics.faceHeight
            : cells > 1 ? metrics.iconHeight : metrics.iconHeightSingle
        var x = targetWidth / group.width
        var y = (1 - (padBottom + padTop)) * fullHeight / group.height
        switch size {
        case .none, .stretch: break
        case .fit:
            y = min(1, x, y)
            x = y
        case .cover:
            y = min(x, y)
            x = y
        case .fitCover1:
            y = min(x, y)
            // The same size with room for two cells as with one.
            if cells > 1, y > 1 { y = max(1, factors(group, metrics, 1).y) }
            x = y
        }
        if let maxXYRatio, group.width * x > group.height * y * maxXYRatio {
            x = group.height * y * maxXYRatio / group.width
        }
        return (x, y)
    }

    private func alignedY(_ group: Box, _ metrics: VTFontMetrics) -> Double {
        if size == .none, alignVertical == .none { return group.y }
        // By the face, not the cell: the baseline sits on a whole pixel, so the face is not centred in the cell.
        let start = metrics.faceY + padBottom * metrics.faceHeight
        let end = metrics.faceY + metrics.faceHeight - group.height - padTop * metrics.faceHeight
        switch alignVertical {
        case .none: return end < start ? (start + end) / 2 : max(start, min(group.y, end))
        case .start: return start
        case .end: return end
        case .center, .center1: return (start + end) / 2
        }
    }

    private func alignedX(_ group: Box, _ metrics: VTFontMetrics, _ cells: Int) -> Double {
        if size == .none, alignHorizontal == .none { return group.x }
        let span = metrics.faceWidth + Double((cells - 1) * metrics.cellWidth)
        let start = padLeft * metrics.faceWidth, right = padRight * metrics.faceWidth
        let end = span - group.width - right
        switch alignHorizontal {
        case .none: return max(start, min(group.x, end))
        case .start: return start
        case .end: return max(start, end)
        case .center: return max(start, (start + end) / 2)
        case .center1: return max(start, (start + metrics.faceWidth - group.width - right) / 2)
        }
    }
}
