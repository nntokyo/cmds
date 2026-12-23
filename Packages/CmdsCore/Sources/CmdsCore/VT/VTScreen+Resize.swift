import Foundation

/// Resizing (#1047, stage 2 PR 6). Both screens take the new size together, so switching screens afterwards never
/// shows a grid of the old size. The primary screen is reflowed (soft-wrapped lines are wrapped again at the new
/// width, wide characters kept whole, the cursor and saved cursor moved with their text); the alternate screen is
/// cut or padded without reflow, as full-screen programs redraw it. The selection moves with its text, as libghostty's
/// tracked pins do through `PageList.resize`; a point whose row is no longer kept goes to the top left cell.
extension VTScreen {
    /// A cursor position in the grid (row, column).
    typealias Position = (row: Int, column: Int)

    /// Largest grid a resize takes (a bound on memory, about 2 million cells).
    public static let maxRows = 1024
    public static let maxColumns = 2048

    /// A new size for both screens, at least 2 columns (a wide character always fits) and 1 row, at most
    /// `maxColumns` × `maxRows`. A pending wrap moves with the cursor: the next character goes after the last one.
    public mutating func resize(rows newRows: Int, columns newColumns: Int) {
        let newRows = min(max(1, newRows), Self.maxRows), newColumns = min(max(2, newColumns), Self.maxColumns)
        guard newRows != rows || newColumns != columns else { return }
        cluster = nil
        let cursor: Mark = (cursorRow, cursorColumn, pendingWrap)
        // The selection's points as screen rows (the shown screen's history, then its grid).
        let selected = selectionPoints ?? []
        var movedSelection: [Position?] = []
        // The primary screen's viewport top moves with its row's text too (libghostty's viewport pin is tracked).
        let viewport: Position? = onAlternateScreen ? inactive.viewportRow.map { ($0, 0) } : viewportScreenRow.map { ($0, 0) }
        var movedViewport: Position?

        if onAlternateScreen {
            // Shown: the alternate screen with the cursor. Kept aside: the primary screen, anchored on its last
            // line with text or its saved cursor, whichever is lower, so shrinking pushes its top into the scrollback.
            let alternate = Self.cut(grid: grid, cursor: cursor, saved: saved, rows: newRows, columns: newColumns,
                                     extra: selected)
            movedSelection = alternate.extra
            grid = alternate.grid
            (cursorRow, cursorColumn, pendingWrap) = alternate.cursor
            saved = alternate.saved
            let lastText = inactive.grid.lastIndex { !Self.isBlank($0) } ?? 0
            let anchor: Mark = if let s = inactive.saved, s.row >= lastText { (s.row, s.column, s.wrap) } else { (lastText, 0, false) }
            let primary = reflow(grid: inactive.grid, cursor: anchor, saved: inactive.saved, rows: newRows,
                                 columns: newColumns, extra: viewport.map { [$0] } ?? [])
            inactive.grid = primary.grid
            inactive.saved = primary.saved
            movedViewport = primary.extra.first ?? nil
        } else {
            let primary = reflow(grid: grid, cursor: cursor, saved: saved, rows: newRows, columns: newColumns,
                                 extra: selected + (viewport.map { [$0] } ?? []))
            movedSelection = Array(primary.extra.prefix(selected.count))
            movedViewport = viewport == nil ? nil : primary.extra.last ?? nil
            grid = primary.grid
            (cursorRow, cursorColumn, pendingWrap) = primary.cursor
            saved = primary.saved
            let alternate = Self.cut(grid: inactive.grid, cursor: cursor, saved: inactive.saved, rows: newRows,
                                     columns: newColumns)
            inactive.grid = alternate.grid
            inactive.saved = alternate.saved
        }
        let oldColumns = columns
        rows = newRows
        columns = newColumns
        // Margins go back to the whole screen on both. Tab stops are kept; new columns get one every 8.
        scrollTop = 0
        scrollBottom = newRows - 1
        inactive.scrollTop = 0
        inactive.scrollBottom = newRows - 1
        leftMargin = 0
        rightMargin = newColumns - 1
        tabStops = tabStops.filter { $0 < min(oldColumns, newColumns) }
            + stride(from: (oldColumns + 7) / 8 * 8, to: newColumns, by: 8).filter { $0 >= oldColumns }
        cursorRow = min(max(cursorRow, 0), newRows - 1)
        cursorColumn = min(max(cursorColumn, 0), newColumns - 1)
        if !autowrap || cursorColumn != newColumns - 1 { pendingWrap = false }
        restoreSelection(movedSelection)
        if viewport != nil { restoreViewport(movedViewport) }
    }

    /// A cursor in the grid with its pending wrap.
    typealias Mark = (row: Int, column: Int, wrap: Bool)

    /// Where a cursor ends up on a row of `columns` cells after the text it follows moved to `column` (its pending
    /// wrap counted as one more cell): past the edge, it waits on the last column with a pending wrap.
    static func place(_ column: Int, wrap: Bool, columns: Int) -> (column: Int, wrap: Bool) {
        let logical = column + (wrap ? 1 : 0)
        return logical >= columns ? (columns - 1, wrap) : (logical, false)
    }

    // MARK: Alternate screen: cut or pad

    /// Rows and columns cut or padded. Shrinking drops blank rows below the cursor first, then rows from the top
    /// down to the cursor's row (the alternate screen keeps no scrollback), then rows from the bottom; the cursor's
    /// row stays. `extra` points (grid rows) move with their rows: nil when the row was cut from the top, the last
    /// row when it was cut from the bottom.
    static func cut(grid: [VTRow], cursor: Mark, saved: SavedCursor?, rows newRows: Int, columns newColumns: Int,
                    extra: [Position] = []) -> (grid: [VTRow], cursor: Mark, saved: SavedCursor?, extra: [Position?]) {
        var grid = grid.map { resized($0, to: newColumns) }
        var cursor = cursor
        var saved = saved
        var extraRows = extra.map(\.row)
        while grid.count > newRows, grid.count - 1 > cursor.row, isBlank(grid[grid.count - 1]) { grid.removeLast() }
        if grid.count > newRows {
            let fromTop = min(grid.count - newRows, max(0, cursor.row - (newRows - 1)))
            grid.removeFirst(fromTop)
            cursor.row -= fromTop
            saved?.row -= fromTop
            extraRows = extraRows.map { $0 - fromTop }
            if grid.count > newRows { grid.removeLast(grid.count - newRows) }
        }
        while grid.count < newRows { grid.append(VTRow(columns: newColumns)) }
        let placed = place(cursor.column, wrap: cursor.wrap, columns: newColumns)
        cursor = (min(max(cursor.row, 0), newRows - 1), placed.column, placed.wrap)
        if var s = saved {
            s.row = min(max(s.row, 0), newRows - 1)
            (s.column, s.wrap) = place(s.column, wrap: s.wrap, columns: newColumns)
            saved = s
        }
        let moved: [Position?] = zip(extra, extraRows).map { point, row in
            row < 0 ? nil : (min(row, newRows - 1), min(point.column, newColumns - 1))
        }
        return (grid, cursor, saved, moved)
    }

    /// A row cut or padded to `columns` (at least 2), without half a wide character at the new edge. A row of
    /// another width no longer continues on the next one.
    static func resized(_ row: VTRow, to columns: Int) -> VTRow {
        var row = row
        if row.cells.count > columns {
            row.cells.removeLast(row.cells.count - columns)
            row.wrapped = false
        } else if row.cells.count < columns {
            row.cells += Array(repeating: VTCell.blank, count: columns - row.cells.count)
            row.wrapped = false
        }
        // A head left at the edge without its tail.
        if let last = row.cells.last, last.width == 2 { row.cells[columns - 1] = .blank }
        if let first = row.cells.first, first.isWideTail { row.cells[0] = .blank }
        return row
    }

    static func isBlank(_ row: VTRow) -> Bool {
        !row.wrapped && row.cells.allSatisfy(isPlainBlank)
    }

    static func isPlainBlank(_ cell: VTCell) -> Bool {
        cell.glyph.isEmpty && !cell.isWideTail && cell.style.background == .default && cell.link == 0
    }

    // MARK: Primary screen: reflow

    /// The scrollback and `grid` joined into lines (soft wraps followed), wrapped again at `columns`, and the screen
    /// taken from the end. `extra` points (rows counted from the oldest history row) move with their text too; nil when
    /// their row is no longer kept.
    ///
    /// The lines on the screen are wrapped together. Those above it are done one by one from the newest until the
    /// scrollback is full, and most of them fit in the new width and stay packed.
    mutating func reflow(grid: [VTRow], cursor: Mark, saved: SavedCursor?, rows newRows: Int, columns newColumns: Int,
                         extra: [Position] = [])
        -> (grid: [VTRow], cursor: Mark, saved: SavedCursor?, extra: [Position?]) {
        // A wider screen has room for fewer rows, but a resize drops none for that (`VTScrollback.append` does, bit by
        // bit): a pane made large for a moment keeps its history.
        let base = scrollback.count, newLimit = scrollbackLimits?.rows(columns: newColumns) ?? scrollback.limit
        let limit = max(newLimit, base)
        /// The first row of the line that row `end - 1` of the history ends.
        func lineStart(_ end: Int) -> Int {
            var start = end - 1
            while start > 0, scrollback.packed(start - 1).wrapped { start -= 1 }
            return start
        }
        // Where the line on the screen's first row starts.
        let split = base > 0 && scrollback.packed(base - 1).wrapped ? lineStart(base) : base
        let below = (split..<base).map { scrollback[$0] } + grid

        // Rows of the points that move with their text; a pending wrap counts as one cell more.
        var marks: [Mark] = [(base - split + cursor.row, cursor.column, cursor.wrap)]
        if let s = saved { marks.append((base - split + s.row, s.column, s.wrap)) }
        let firstExtra = marks.count, extraBelow = extra.indices.filter { extra[$0].row >= split }
        marks += extraBelow.map { (extra[$0].row - split, extra[$0].column, false) }
        let wrapped = Self.wrap(below, base: base - split, marks: marks, columns: newColumns,
                                keepRows: limit < .max / 4 ? limit + newRows : .max / 4)
        let (out, dropped, markOut, screenStartRow) = (wrapped.rows, wrapped.dropped, wrapped.marks, wrapped.screenStartRow)

        // The screen: blank rows below the cursor are dropped first; the old screen's top stays at the top
        // unless the text no longer fits; the cursor's row is never pushed out. Rows numbered past `dropped`.
        let cursorOut = markOut[0].row - dropped
        var end = out.count
        while end - 1 > cursorOut, Self.isBlank(out[end - 1]) { end -= 1 }
        let startRow = max(screenStartRow - dropped, 0)
        var top = end - startRow > newRows ? end - newRows : startRow
        top = min(max(top, cursorOut - newRows + 1, 0), max(cursorOut, 0))
        var screen = Array(out[top..<min(out.count, top + newRows)])
        while screen.count < newRows { screen.append(VTRow(columns: newColumns)) }
        let historyStart = max(0, top - limit)
        let newest = out[historyStart..<top].map(VTPackedRow.init)

        // The lines above, newest first; `above` is their rows from the last to the first.
        var above: [VTPackedRow] = []
        let room = dropped > 0 ? 0 : limit - newest.count
        /// Extra points above, as rows counted from the last of `above`.
        var extraAbove: [Int: Position] = [:]
        let marked = extra.indices.filter { extra[$0].row < split }
        above.reserveCapacity(min(room, split))
        var next = split
        var bytes = newest.reduce(0) { $0 + $1.size }
        while next > 0, above.count < room, bytes < scrollback.byteLimit {
            let start = lineStart(next), points = marked.filter { (start..<next).contains(extra[$0].row) }
            var first = scrollback.packed(start)
            if points.isEmpty, next - start == 1, first.fits(newColumns) {
                first.columns = newColumns
                above.append(first)
                bytes += first.size
            } else {
                let line = Self.wrap((start..<next).map { scrollback[$0] }, base: next - start,
                                     marks: points.map { (extra[$0].row - start, extra[$0].column, false) },
                                     columns: newColumns, keepRows: .max / 4)
                for (point, mark) in zip(points, line.marks) {
                    extraAbove[point] = (above.count + line.rows.count - 1 - mark.row, mark.column)
                }
                let packed = line.rows.reversed().map(VTPackedRow.init)
                above += packed
                bytes += packed.reduce(0) { $0 + $1.size }
            }
            next = start
        }
        let kept = min(above.count, room)
        scrollback.replace(with: above[..<kept].reversed() + newest, limit: newLimit)
        // The extra points as rows of the new history and screen.
        var movedExtra: [Position?] = Array(repeating: nil, count: extra.count)
        for (point, position) in extraAbove where position.row < kept {
            movedExtra[point] = (kept - 1 - position.row, position.column)
        }
        for (point, mark) in zip(extraBelow, markOut[firstExtra...]) {
            let row = mark.row - dropped - historyStart
            if row >= 0 { movedExtra[point] = (min(kept + row, scrollback.count + newRows - 1), mark.column) }
        }

        var newSaved = saved
        if var s = saved {
            s.row = min(max(markOut[1].row - dropped - top, 0), newRows - 1)
            (s.column, s.wrap) = (markOut[1].column, markOut[1].wrap)
            newSaved = s
        }
        return (screen, (cursorOut - top, markOut[0].column, markOut[0].wrap), newSaved, movedExtra)
    }

    /// `all` joined into lines and wrapped at `newColumns`. `base`: the screen's first row in it; `marks` move with their
    /// text. Before the line of the first mark, rows older than the last `keepRows` are dropped as they are made (counted
    /// in `dropped`), so the work and memory stay bounded; the marks and `screenStartRow` count them.
    private static func wrap(_ all: [VTRow], base: Int, marks: [Mark], columns newColumns: Int, keepRows: Int)
        -> (rows: [VTRow], dropped: Int, marks: [Mark], screenStartRow: Int) {
        // 1. Lines: soft-wrapped rows joined; plain blanks at the end of a line dropped. A mark keeps its offset
        // in the line even past its text.
        var lines: [[VTCell]] = []
        var current: [VTCell] = []
        // Each source row's prompt mark from the offset of its first cell in the line: a new row takes the mark of
        // the row its first cell came from (libghostty's reflow copies the row metadata so).
        var linePrompts: [[(offset: Int, prompt: VTRowPrompt)]] = []
        var currentPrompts: [(offset: Int, prompt: VTRowPrompt)] = []
        var markLine = Array(repeating: 0, count: marks.count), markOffset = Array(repeating: 0, count: marks.count)
        var screenStartLine = 0, screenStartOffset = 0
        for (index, row) in all.enumerated() {
            if index == base { (screenStartLine, screenStartOffset) = (lines.count, current.count) }
            var cells = row.cells
            // The blank left at the edge when a wide character did not fit is not part of the line.
            if row.wrapped, index + 1 < all.count, all[index + 1].cells.first?.width == 2, let last = cells.last,
               Self.isPlainBlank(last) {
                cells.removeLast()
            }
            for (m, mark) in marks.enumerated() where mark.row == index {
                (markLine[m], markOffset[m]) = (lines.count, current.count + mark.column + (mark.wrap ? 1 : 0))
            }
            if !row.wrapped {
                while let last = cells.last, Self.isPlainBlank(last) { cells.removeLast() }
            }
            currentPrompts.append((current.count, row.prompt))
            current += cells
            if !row.wrapped {
                lines.append(current)
                linePrompts.append(currentPrompts)
                current = []
                currentPrompts = []
            }
        }
        if !current.isEmpty {
            lines.append(current)
            linePrompts.append(currentPrompts)
        }

        // 2. Lines wrapped at the new width. `out` keeps the newest rows only: once a line before the cursor's ends,
        // rows that can be neither on the screen nor in the scrollback are dropped (`dropped` counts them).
        var out: [VTRow] = []
        var dropped = 0
        var markOut = marks.map { _ in (row: 0, column: 0, wrap: false) }
        var screenStartRow = 0
        for (lineIndex, line) in lines.enumerated() {
            if lineIndex == screenStartLine { screenStartRow = dropped + out.count }
            var start = 0
            let prompts = linePrompts[lineIndex]
            var prompt = 0
            repeat {
                var end = min(start + newColumns, line.count)
                // A wide character is not split: its head moves to the next row.
                if end < line.count, end > start + 1, line[end].isWideTail { end -= 1 }
                var row = VTRow(columns: newColumns)
                for (i, cell) in line[start..<end].enumerated() { row.cells[i] = cell }
                row.wrapped = end < line.count
                while prompt + 1 < prompts.count, prompts[prompt + 1].offset <= start { prompt += 1 }
                row.prompt = prompts.isEmpty ? .none : prompts[prompt].prompt
                let last = end >= line.count
                for m in marks.indices where markLine[m] == lineIndex {
                    let offset = markOffset[m]
                    if offset >= start, offset < end || last {
                        let placed = Self.place(offset - start - (marks[m].wrap ? 1 : 0), wrap: marks[m].wrap,
                                                columns: newColumns)
                        markOut[m] = (dropped + out.count, placed.column, placed.wrap)
                    }
                }
                if lineIndex == screenStartLine, screenStartOffset >= start, screenStartOffset < end {
                    screenStartRow = dropped + out.count
                }
                out.append(row)
                start = max(end, start + 1)
            } while start < line.count
            // The screen began after this line's text (its first row was erased into the line it continued).
            if lineIndex == screenStartLine, screenStartOffset > 0, screenStartOffset >= line.count {
                screenStartRow = dropped + out.count
            }
            if let first = markLine.first, lineIndex < first, out.count > 2 * keepRows {
                let extra = out.count - keepRows
                out.removeFirst(extra)
                dropped += extra
            }
        }
        if out.isEmpty { out.append(VTRow(columns: newColumns)) }
        return (out, dropped, markOut, screenStartRow)
    }
}
