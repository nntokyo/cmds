import Foundation

/// The link under a cell (#1047 stage 4 step 7), libghostty's `Surface.linkAtPos`: an OSC 8 hyperlink on the cell
/// first (its URI; the selection is that one cell, as libghostty's `_open_osc8` link is), else a detected URL or path
/// on the cell's logical line (`linkAtPin` over `selectLine`; `VTLinkDetector`).
public struct VTLinkHit: Equatable, Sendable {
    /// The OSC 8 URI, or the detected link's text.
    public var text: String
    public var osc8: Bool
    /// The cells of the link, in screen rows (0 = the oldest history row).
    public var selection: VTSelection

    public init(text: String, osc8: Bool, selection: VTSelection) {
        self.text = text
        self.osc8 = osc8
        self.selection = selection
    }
}

extension VTTerminal {
    /// Rows of a logical line looked at on each side of the cell (a line wrapped over more rows is cut there).
    static let linkLineRows = 64

    /// The link at screen point `point` (0 = the oldest history row), nil when there is none.
    public func link(at point: VTSelection.Point) -> VTLinkHit? {
        let screen = self.screen
        guard point.row >= 0, point.row < screen.screenRowCount else { return nil }
        let row = screen.screenRow(point.row)
        guard row.cells.indices.contains(point.column) else { return nil }
        let cell = row.cells[point.column]
        if cell.link != 0, let uri = links[cell.link] {
            return VTLinkHit(text: uri, osc8: true, selection: VTSelection(start: point, end: point))
        }
        // The logical line around the cell, as far as `linkLineRows` each way.
        var top = point.row
        while top > 0, point.row - top < Self.linkLineRows, screen.screenRow(top - 1).wrapped { top -= 1 }
        var bottom = point.row
        while bottom < screen.screenRowCount - 1, bottom - point.row < Self.linkLineRows,
              screen.screenRow(bottom).wrapped { bottom += 1 }
        let rows = (top...bottom).map { screen.screenRow($0) }
        guard let match = VTLinkDetector.link(in: rows, row: point.row - top, column: point.column) else { return nil }
        return VTLinkHit(text: match.text, osc8: false,
                         selection: VTSelection(start: VTSelection.Point(row: match.startRow + top, column: match.startColumn),
                                                end: VTSelection.Point(row: match.endRow + top, column: match.endColumn)))
    }
}

#if os(macOS)
extension VTSession {
    /// The link at a viewport cell (`linkAtPos`), nil when there is none.
    public func link(atViewport point: VTSelection.Point) -> VTLinkHit? {
        withTerminal { terminal in
            terminal.link(at: VTSelection.Point(row: terminal.screen.viewportTop + point.row, column: point.column))
        }
    }

    /// A right click with ⌘ (`right-click-action = context-menu` with the link modifiers): the link at the cell is
    /// selected, unless the selection already contains the cell. Returns whether the selection changed; nil when
    /// there is no link there (the caller selects the word instead).
    public func selectLinkUnlessSelected(viewport: VTSelection.Point) -> Bool? {
        updateTerminal { terminal in
            let point = VTSelection.Point(row: terminal.screen.viewportTop + viewport.row, column: viewport.column)
            if terminal.screen.selection?.contains(point) == true { return false }
            guard let link = terminal.link(at: point) else { return nil }
            let old = terminal.screen.selection
            terminal.screen.selection = link.selection
            return terminal.screen.selection != old
        }
    }
}
#endif
