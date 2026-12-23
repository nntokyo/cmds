#if os(macOS)
import Foundation

/// What a frame shows of a session, read under one hold of its lock.
struct VTScreenContents {
    var columns: Int
    var rows: [VTRowBuilder.Row]
    /// Nil while the viewport is scrolled back past it.
    var cursor: (row: Int, column: Int)?
    var cursorShape: Int
    var cursorVisible: Bool
    var cursorBlinking: Bool
    var reverseColors: Bool
    var programColors: VTProgramColors
    var images: [VTImageDrawing]
    var state: VTSession.DrawingState
}

extension VTSession {
    /// Lets the animations on the screen go on to now; in how long the next frame is due, nil: none is. The terminal only counts as
    /// changed when one went on.
    func playImages() -> DispatchTimeInterval? {
        updateTerminalIfNeeded { terminal in
            guard !terminal.synchronizedOutput, terminal.screen.images.plays else { return nil }
            var screen = terminal.screen
            let delay = screen.playImages(at: DispatchTime.now().uptimeNanoseconds / 1_000_000)
            return (screen, delay)
        }.map { .milliseconds(Int(clamping: $0)) }
    }

    /// The viewport with its selection, search hits, the link at `pointer` underlined and the text an input method is
    /// composing at the cursor; nil while the program holds the screen (mode 2026).
    func screenContents(pointer: VTSelection.Point?, composing: String) -> VTScreenContents? {
        let (search, searches) = searchRunner.publishedAndCount
        return withTerminalState(searches: searches) { terminal, state -> VTScreenContents? in
            guard !terminal.synchronizedOutput else { return nil }
            let screen = terminal.screen, top = screen.viewportTop
            var rows = (0..<screen.rows).map { index -> VTRowBuilder.Row in
                let source = screen.screenRow(top + index)
                var cells = source.cells
                // A history row may be kept without the blanks at its end.
                if cells.count < screen.columns {
                    cells.append(contentsOf: repeatElement(.blank, count: screen.columns - cells.count))
                }
                var row = VTRowBuilder.Row(cells: cells)
                row.isPrompt = source.prompt != .none
                return row
            }
            for part in Self.selectionRows(of: screen) { rows[part.row].selection = part.columns }
            if let search, search.rowsAreValid(in: screen) {
                let hits = Self.rowHighlights(of: search, layout: (VTSearch.firstRow(of: screen), top, screen.rows,
                                                                   screen.columns))
                for hit in hits {
                    rows[hit.row].hits.append(.init(columns: hit.columns, isSelected: hit.selected))
                }
            }
            if let pointer, rows.indices.contains(pointer.row),
               let link = terminal.link(at: VTSelection.Point(row: top + pointer.row, column: pointer.column)) {
                for part in Self.selectionRows(link.selection, of: screen) { rows[part.row].link = part.columns }
            }
            let cursor = Self.viewportCursor(of: screen)
            if let cursor {
                rows[cursor.row].cursor = cursor.col
                rows[cursor.row].compose(composing, at: cursor.col)
            }
            return VTScreenContents(columns: screen.columns, rows: rows, cursor: cursor.map { ($0.row, $0.col) },
                                    cursorShape: terminal.cursorShape, cursorVisible: terminal.cursorVisible,
                                    cursorBlinking: terminal.cursorBlinking, reverseColors: terminal.reverseColors,
                                    programColors: terminal.programColors, images: screen.imageDrawings(), state: state)
        }
    }
}
#endif
