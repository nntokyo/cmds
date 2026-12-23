import CoreGraphics
import Foundation

/// What one row looks like, ready for the GPU (#1047 stage 4 step 4; libghostty `renderer/cell.zig` `Contents`): a
/// background a cell, then glyphs over them in order.
public struct VTRowDrawing: Equatable, Sendable {
    public typealias RGB = VTColorScheme.RGB

    public struct Background: Equatable, Sendable {
        public var color: RGB
        /// 0: the screen's own background shows.
        public var alpha: UInt8
    }

    public struct Glyph: Equatable, Sendable {
        public var column: Int
        /// Its place in the atlas and in the cell at `column`, shaping included.
        public var glyph: VTGlyph
        /// Not used by glyphs with colours of their own.
        public var color: RGB
        public var alpha: UInt8
        /// Lines and areas (box drawing, Powerline): their colour is not changed for contrast.
        public var keepsColor = false
    }

    public var backgrounds: [Background] = []
    public var glyphs: [Glyph] = []
}

/// The cursor over its row (`addCursor`).
public struct VTCursorDrawing: Equatable, Sendable {
    public var glyph: VTRowDrawing.Glyph
    /// Under a block: how the glyphs of the cells it covers are drawn.
    public var text: Text?

    public struct Text: Equatable, Sendable {
        public var columns: ClosedRange<Int>
        public var color: VTColorScheme.RGB
    }
}

/// How the cursor looks (`renderer/cursor.zig`).
public enum VTCursorStyle: Sendable {
    case block, hollowBlock, bar, underline
    /// At a password prompt.
    case lock

    /// The style for DECSCUSR's `shape` (0: `standard`), nil when it is not drawn. At a password prompt it is the lock,
    /// also when the program hides the cursor. Not focused it is always the outline; `isBlinkOn` is whether a blinking cursor is in its visible half. No cursor is drawn while an input
    /// method composes at it (`Row.compose`): the caller leaves it out then.
    public init?(shape: Int, standard: VTCursorStyle = .block, isVisible: Bool, isBlinking: Bool, isFocused: Bool,
                 isBlinkOn: Bool, readsPassword: Bool = false) {
        if readsPassword { self = .lock; return }
        guard isVisible else { return nil }
        guard isFocused else { self = .hollowBlock; return }
        if isBlinking, !isBlinkOn { return nil }
        switch shape {
        case 1, 2: self = .block
        case 3, 4: self = .underline
        case 5, 6: self = .bar
        default: self = standard
        }
    }

    /// Nil for the lock, which is a character.
    var sprite: VTSpecialSprite? {
        switch self {
        case .block: .cursorRect
        case .hollowBlock: .cursorHollowRect
        case .bar: .cursorBar
        case .underline: .cursorUnderline
        case .lock: nil
        }
    }
}

/// Turns rows of cells into colours and glyphs, as `renderer/generic.zig` `rebuildRow` does. Not thread-safe: it
/// asks the glyph cache and the shaper, which belong to one renderer.
public final class VTRowBuilder {
    /// A row and what lies over it. One builder draws equal rows with equal colours alike, so a drawing can be kept
    /// until the row changes. Another builder (another font or scale) has another atlas: drop the drawings then.
    public struct Row: Equatable, Sendable {
        public var cells: [VTCell]
        /// Selected columns.
        public var selection: ClosedRange<Int>?
        /// Search hits; where they overlap the selected one counts.
        public var hits: [Hit] = []
        /// The columns of the link under the pointer.
        public var link: ClosedRange<Int>?
        /// The cursor's column while it is in the viewport, drawn or not: no ligature runs over it (unless
        /// `font-shaping-break` is `no-cursor`), so none joins and splits as it blinks.
        public var cursor: Int?
        /// It is part of a prompt (`VTRowPrompt`).
        public var isPrompt = false
        /// Columns of text being composed: no selection, hit or link shows there.
        private(set) var composed: Range<Int>?
        /// The terminal's own cells, while text is composed over them.
        fileprivate var terminalCells: [VTCell]?

        public struct Hit: Equatable, Sendable {
            public var columns: Range<Int>
            public var isSelected: Bool
            public init(columns: Range<Int>, isSelected: Bool) {
                self.columns = columns
                self.isSelected = isSelected
            }
        }

        public init(cells: [VTCell]) { self.cells = cells }

        /// Puts the text an input method is composing at `column`, underlined, over the cells there; returns the
        /// columns it takes. It moves left when it would pass the row's end, and loses its start when it is wider
        /// than the row. Call it once `cells` is as it will be drawn. (libghostty keeps it right of the cursor, so near
        /// the edge only its end shows.)
        @discardableResult
        public mutating func compose(_ text: String, at column: Int) -> Range<Int>? {
            guard !cells.isEmpty, !text.isEmpty else { return nil }
            var style = VTStyle()
            style.underline = .single
            var composed: [VTCell] = []
            var start = text.endIndex
            // From the end, so what does not fit is the start.
            while start > text.startIndex {
                let previous = text.index(before: start)
                let character = text[previous]
                let width = min(max(VTWidth.width(of: Array(character.unicodeScalars)), 1), 2)
                guard composed.count + width <= cells.count else { break }
                if width == 2 { composed.append(VTCell(text: "", style: style, width: 0, link: 0)) }
                composed.append(VTCell(text: String(character), style: style, width: UInt8(width), link: 0))
                start = previous
            }
            guard !composed.isEmpty else { return nil }
            let first = min(max(column, 0), cells.count - composed.count)
            let range = first..<first + composed.count, original = cells
            // No half of a wide character beside it.
            func blank(_ column: Int) {
                var blank = VTCell.blank
                blank.style.background = cells[column].style.background
                cells[column] = blank
            }
            if first > 0, cells[first].isWideTail { blank(first - 1) }
            if range.upperBound < cells.count, cells[range.upperBound].isWideTail { blank(range.upperBound) }
            cells.replaceSubrange(range, with: composed.reversed())
            terminalCells = original
            self.composed = range
            return range
        }
    }

    private let shaper: VTShaper
    /// Where the glyphs of its drawings are.
    public let glyphs: VTGlyphCache

    public init(resolver: VTFontResolver, metrics: VTFontMetrics) {
        shaper = VTShaper(resolver: resolver)
        glyphs = VTGlyphCache(resolver: resolver, metrics: metrics)
    }

    /// Whether the padding above or below the grid may have the colours of `row` beside it (`renderer/row.zig`
    /// `neverExtendBg`): not when a cell has the terminal's background, nor for a prompt or a row with Powerline shapes.
    static func extends(_ row: Row, _ colors: VTColorScheme) -> Bool {
        !row.isPrompt && (row.terminalCells ?? row.cells).allSatisfy { cell in
            switch cell.glyph.firstScalar?.value ?? 0 {
            case 0xE0B0...0xE0C8, 0xE0CA, 0xE0CC...0xE0D2, 0xE0D4: false
            default: colors.explicit(cell.style.background).map { $0 != colors.background } ?? false
            }
        }
    }

    private enum Mark { case none, selection, hit, selectedHit }

    public func draw(_ row: Row, colors: VTColorScheme) -> VTRowDrawing {
        let cells = row.cells
        var drawing = VTRowDrawing()
        drawing.backgrounds.reserveCapacity(cells.count)
        var text = shaper.runs(in: cells, selection: row.selection, cursor: row.cursor).lazy.flatMap { [shaper] run in
            shaper.shape(run).lazy.map { (column: run.column + $0.cell, glyph: $0, face: run.face) }
        }.makeIterator()
        var next = text.next()
        for column in cells.indices {
            let cell = cells[column], style = cell.style
            // Both halves of a wide character are marked as its first is.
            let mark = Self.mark(cell.isWideTail && column > 0 ? column - 1 : column, row)
            let codepoint = cell.glyph.firstScalar?.value ?? 0
            let (foreground, background) = Self.colors(style, codepoint, mark, colors)
            drawing.backgrounds.append(background)
            var line: [(column: Int, glyph: VTShapedGlyph, face: VTTextRun.Face)] = []
            while let found = next, found.column <= column {
                if found.column == column { line.append(found) }
                next = text.next()
            }
            // Nothing of an invisible cell is drawn, its lines neither.
            if style.invisible { continue }
            let alpha = style.faint ? colors.faintAlpha : 255
            func add(_ sprite: VTSpecialSprite, _ color: VTColorScheme.RGB) {
                guard let glyph = glyphs.glyph(for: sprite), !glyph.isEmpty else { return }
                drawing.glyphs.append(.init(column: column, glyph: glyph, color: color, alpha: alpha))
            }
            // A link under the pointer is underlined, twice when it is underlined already.
            let isLink = row.link?.contains(column) ?? false && !(row.composed?.contains(column) ?? false)
            let underline = isLink ? (style.underline == .single ? .double : .single) : style.underline
            // Under the text, so a coloured line does not cross the letters.
            if let sprite = VTSpecialSprite(underline) {
                add(sprite, colors.explicit(style.underlineColor) ?? foreground)
            }
            if style.overline { add(.overline, foreground) }
            for shaped in line {
                guard var glyph = glyph(shaped.glyph, shaped.face, codepoint, cells, column), !glyph.isEmpty else {
                    continue
                }
                glyph.offsetX += shaped.glyph.offsetX
                glyph.offsetY += shaped.glyph.offsetY
                drawing.glyphs.append(.init(column: column, glyph: glyph, color: foreground, alpha: alpha,
                                            keepsColor: VTSymbols.isGraphics(codepoint)))
            }
            if style.strikethrough { add(.strikethrough, foreground) }
        }
        return drawing
    }

    /// The cursor at `column` of `row`, over both cells of a wide character; nil past the row.
    public func cursor(_ style: VTCursorStyle, at column: Int, in row: Row, colors: VTColorScheme) -> VTCursorDrawing? {
        guard row.cells.indices.contains(column) else { return nil }
        let first = row.cells[column].isWideTail && column > 0 ? column - 1 : column
        let cell = row.cells[first], isWide = cell.width == 2
        // The lock is Nerd Fonts' (the built-in fonts have it).
        guard let glyph = style.sprite.map({ glyphs.glyph(for: $0, cells: isWide ? 2 : 1) })
            ?? glyphs.glyph(for: 0xF023, presentation: .text, cells: isWide ? 2 : 1) else { return nil }
        let color = colors.cursor.map { colors.resolve($0, cell.style) } ?? colors.foreground
        var drawing = VTCursorDrawing(glyph: .init(column: first, glyph: glyph, color: color, alpha: 255))
        if style == .block {
            drawing.text = .init(columns: first...(isWide ? first + 1 : first),
                                 color: colors.cursorText.map { colors.resolve($0, cell.style) } ?? colors.background)
        }
        return drawing
    }

    private func glyph(_ shaped: VTShapedGlyph, _ face: VTTextRun.Face, _ codepoint: UInt32, _ cells: [VTCell],
                       _ column: Int) -> VTGlyph? {
        switch face {
        case .sprite:
            return glyphs.glyph(for: shaped.glyph, cells: Int(cells[column].width))
        case .font(let index):
            return glyphs.glyph(CGGlyph(truncatingIfNeeded: shaped.glyph), face: index,
                                constraint: VTSymbols.constraint(for: codepoint),
                                room: VTSymbols.room(in: cells, at: column))
        }
    }

    private static func mark(_ column: Int, _ row: Row) -> Mark {
        if row.composed?.contains(column) ?? false { return .none }
        if row.selection?.contains(column) ?? false { return .selection }
        var mark = Mark.none
        for hit in row.hits where hit.columns.contains(column) {
            if hit.isSelected { return .selectedHit }
            mark = .hit
        }
        return mark
    }

    private static func colors(_ style: VTStyle, _ codepoint: UInt32, _ mark: Mark, _ colors: VTColorScheme)
        -> (foreground: VTColorScheme.RGB, background: VTRowDrawing.Background) {
        let text = colors.foreground(style), own = colors.explicit(style.background)
        switch mark {
        case .none:
            // A full block's background is its colour too: next to the edge it may be carried into the padding.
            let isSwapped = style.inverse != (codepoint == 0x2588)
            return (style.inverse ? own ?? colors.background : text,
                    .init(color: isSwapped ? text : own ?? colors.background,
                          alpha: style.inverse || own != nil ? 255 : 0))
        case .selection:
            return (colors.selectionForeground.map { colors.resolve($0, style) } ?? colors.background,
                    .init(color: colors.selectionBackground.map { colors.resolve($0, style) } ?? colors.foreground,
                          alpha: 255))
        case .hit:
            return (colors.resolve(colors.searchForeground, style),
                    .init(color: colors.resolve(colors.searchBackground, style), alpha: 255))
        case .selectedHit:
            return (colors.resolve(colors.searchSelectedForeground, style),
                    .init(color: colors.resolve(colors.searchSelectedBackground, style), alpha: 255))
        }
    }
}
