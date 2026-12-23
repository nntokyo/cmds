import Foundation

/// The screen read as `StyledRow`s, the form `TerminalSurface.visibleStyledRows` gives for libghostty (#1047): the
/// corpus compares the two engines in it, and the app can read the own engine the same way later.
extension VTScreen {
    /// The visible rows: each row's text (wide tails skipped, blank cells and spaces as spaces, trailing spaces kept
    /// only up to the last styled cell) and its style runs.
    public func styledRows() -> [StyledRow] {
        grid.map(Self.styled)
    }

    /// The last `maxRows` rows of the scrollback, oldest first, as `styledRows` reads the screen's.
    public func historyStyledRows(maxRows: Int) -> [StyledRow] {
        guard maxRows > 0 else { return [] }
        return scrollback.suffix(maxRows).map(Self.styled)
    }

    static func styled(_ row: VTRow) -> StyledRow {
        var text = ""
        var runs: [StyleRun] = []
        /// Length of `text` up to the last cell that is not a plain blank.
        var kept = 0
        var column = 0
        for cell in row.cells where !cell.isWideTail {
            let width = max(1, Int(cell.width))
            let style = terminalStyle(cell.style)
            text += cell.glyph.isEmpty ? " " : cell.text
            // A printed space with no style is a blank as libghostty's text reads it.
            if (!cell.glyph.isEmpty && cell.glyph != VTCellText(" ")) || !style.isPlain { kept = text.count }
            if !style.isPlain {
                if let last = runs.last, last.style == style, last.end == column {
                    runs[runs.count - 1].length += width
                } else {
                    runs.append(StyleRun(column: column, length: width, style: style))
                }
            }
            column += width
        }
        return (String(text.prefix(kept)), runs)
    }

    /// What `TerminalStyle` can say of a cell's style: underline of any kind is underline; blink, overline and the
    /// underline colour have no place in it.
    static func terminalStyle(_ style: VTStyle) -> TerminalStyle {
        var attributes: TerminalStyle.Attributes = []
        if style.bold { attributes.insert(.bold) }
        if style.faint { attributes.insert(.faint) }
        if style.italic { attributes.insert(.italic) }
        if style.underline != .none { attributes.insert(.underline) }
        if style.inverse { attributes.insert(.inverse) }
        if style.strikethrough { attributes.insert(.strikethrough) }
        if style.invisible { attributes.insert(.invisible) }
        return TerminalStyle(attributes: attributes, foreground: color(style.foreground),
                             background: color(style.background))
    }

    static func color(_ color: VTColor) -> TerminalColor? {
        switch color {
        case .default: return nil
        case .indexed(let index): return .palette(index)
        case .rgb(let r, let g, let b): return .rgb(r, g, b)
        }
    }
}
