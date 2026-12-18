import Foundation

/// Resizing (#1047, stage 2 PR 6). Both screens take the new size together, so switching screens afterwards never
/// shows a grid of the old size. The primary screen is reflowed (soft-wrapped lines are wrapped again at the new
/// width, wide characters kept whole, the cursor and saved cursor moved with their text); the alternate screen is
/// cut or padded without reflow, as full-screen programs redraw it.
extension VTScreen {
    /// A cursor position in the grid (row, column).
    typealias Position = (row: Int, column: Int)

    public mutating func resize(rows newRows: Int, columns newColumns: Int) {
        let newRows = max(1, newRows), newColumns = max(1, newColumns)
        guard newRows != rows || newColumns != columns else { return }
        cluster = nil
        pendingWrap = false
        let cursor: Position = (cursorRow, cursorColumn)

        if onAlternateScreen {
            // Shown: the alternate screen with the cursor. Kept aside: the primary screen, anchored on its saved
            // cursor (where 1049 returns to) or else on the shared cursor.
            let alternate = Self.cut(grid: grid, cursor: cursor, saved: saved, rows: newRows, columns: newColumns)
            grid = alternate.grid
            (cursorRow, cursorColumn) = alternate.cursor
            saved = alternate.saved
            let anchor = inactive.saved.map { ($0.row, $0.column) } ?? cursor
            let primary = reflow(grid: inactive.grid, cursor: anchor, saved: inactive.saved, rows: newRows,
                                 columns: newColumns)
            inactive.grid = primary.grid
            inactive.saved = primary.saved
        } else {
            let primary = reflow(grid: grid, cursor: cursor, saved: saved, rows: newRows, columns: newColumns)
            grid = primary.grid
            (cursorRow, cursorColumn) = primary.cursor
            saved = primary.saved
            let alternate = Self.cut(grid: inactive.grid, cursor: cursor, saved: inactive.saved, rows: newRows,
                                     columns: newColumns)
            inactive.grid = alternate.grid
            inactive.saved = alternate.saved
        }
        rows = newRows
        columns = newColumns
        // Margins go back to the whole screen on both; tab stops to every 8 columns.
        scrollTop = 0
        scrollBottom = newRows - 1
        inactive.scrollTop = 0
        inactive.scrollBottom = newRows - 1
        tabStops = Array(stride(from: 8, to: newColumns, by: 8))
        cursorRow = min(max(cursorRow, 0), newRows - 1)
        cursorColumn = min(max(cursorColumn, 0), newColumns - 1)
    }

    // MARK: Alternate screen: cut or pad

    /// Rows and columns cut or padded. Shrinking drops blank rows below the cursor first, then rows from the top
    /// (the alternate screen keeps no scrollback); the cursor's row stays.
    static func cut(grid: [VTRow], cursor: Position, saved: SavedCursor?, rows newRows: Int, columns newColumns: Int)
        -> (grid: [VTRow], cursor: Position, saved: SavedCursor?) {
        var grid = grid.map { resized($0, to: newColumns) }
        var cursor = cursor
        var saved = saved
        while grid.count > newRows, grid.count - 1 > cursor.row, isBlank(grid[grid.count - 1]) { grid.removeLast() }
        if grid.count > newRows {
            let extra = grid.count - newRows
            grid.removeFirst(extra)
            cursor.row -= extra
            saved?.row -= extra
        }
        while grid.count < newRows { grid.append(VTRow(columns: newColumns)) }
        cursor = (min(max(cursor.row, 0), newRows - 1), min(cursor.column, newColumns - 1))
        if var s = saved {
            s.row = min(max(s.row, 0), newRows - 1)
            s.column = min(s.column, newColumns - 1)
            s.wrap = false
            saved = s
        }
        return (grid, cursor, saved)
    }

    /// A row cut or padded to `columns`, without half a wide character at the new edge.
    static func resized(_ row: VTRow, to columns: Int) -> VTRow {
        var row = row
        if row.cells.count > columns {
            row.cells.removeLast(row.cells.count - columns)
            row.wrapped = false
        } else if row.cells.count < columns {
            row.cells += Array(repeating: VTCell.blank, count: columns - row.cells.count)
        }
        if let last = row.cells.last, last.width == 2 {
            // A head left at the edge without its tail.
            if columns == 1 { row.cells[0].width = 1 } else { row.cells[columns - 1] = .blank }
        }
        if let first = row.cells.first, first.isWideTail { row.cells[0] = .blank }
        return row
    }

    static func isBlank(_ row: VTRow) -> Bool {
        !row.wrapped && row.cells.allSatisfy { $0.text.isEmpty && $0.style.background == .default && $0.link == 0 }
    }

    // MARK: Primary screen: reflow

    /// The scrollback and `grid` joined into lines (soft wraps followed), wrapped again at `columns`, and the screen
    /// taken from the end. The work is bounded by the scrollback limit plus the screen.
    mutating func reflow(grid: [VTRow], cursor: Position, saved: SavedCursor?, rows newRows: Int, columns newColumns: Int)
        -> (grid: [VTRow], cursor: Position, saved: SavedCursor?) {
        let all = Array(scrollback) + grid
        let base = scrollback.count
        // Absolute rows of the points that move with their text.
        let marks: [Position] = [(base + cursor.row, cursor.column)] + (saved.map { [(base + $0.row, $0.column)] } ?? [])

        // 1. Lines: soft-wrapped rows joined; trailing blanks of a hard line dropped (not past a mark).
        var lines: [[VTCell]] = []
        var current: [VTCell] = []
        var markLine = Array(repeating: 0, count: marks.count), markOffset = Array(repeating: 0, count: marks.count)
        var screenStartLine = 0, screenStartOffset = 0
        for (index, row) in all.enumerated() {
            if index == base { (screenStartLine, screenStartOffset) = (lines.count, current.count) }
            var cells = row.cells
            // The blank left at the edge when a wide character did not fit is not part of the line.
            if row.wrapped, index + 1 < all.count, all[index + 1].cells.first?.width == 2, let last = cells.last,
               last.text.isEmpty, last.width == 1, !marks.contains(where: { $0.row == index && $0.column >= cells.count - 1 }) {
                cells.removeLast()
            }
            for (m, mark) in marks.enumerated() where mark.row == index {
                (markLine[m], markOffset[m]) = (lines.count, current.count + min(mark.column, cells.count - 1))
            }
            if !row.wrapped {
                var keep = 0
                for (m, mark) in marks.enumerated() where mark.row == index { keep = max(keep, markOffset[m] - current.count + 1) }
                while cells.count > keep, let last = cells.last, last.text.isEmpty, !last.isWideTail,
                      last.style.background == .default, last.link == 0 { cells.removeLast() }
            }
            current += cells
            if !row.wrapped {
                lines.append(current)
                current = []
            }
        }
        if !current.isEmpty { lines.append(current) }

        // 2. Lines wrapped at the new width.
        var out: [VTRow] = []
        var markOut = marks.map { _ in (row: 0, column: 0) }
        var screenStartRow = 0
        for (lineIndex, original) in lines.enumerated() {
            var line = original
            if newColumns == 1 {
                // No room for a wide character: it takes the one column.
                line = line.filter { !$0.isWideTail }.map { var c = $0; c.width = min(c.width, 1); return c }
            }
            if lineIndex == screenStartLine { screenStartRow = out.count }
            var start = 0
            repeat {
                var end = min(start + newColumns, line.count)
                // A wide character is not split: its head moves to the next row.
                if end < line.count, end > start + 1, line[end].isWideTail { end -= 1 }
                var row = VTRow(columns: newColumns)
                for (i, cell) in line[start..<end].enumerated() { row.cells[i] = cell }
                row.wrapped = end < line.count
                for m in marks.indices where markLine[m] == lineIndex {
                    let offset = markOffset[m]
                    if offset >= start, offset < end || end >= line.count {
                        markOut[m] = (out.count, min(max(offset - start, 0), newColumns - 1))
                    }
                }
                if lineIndex == screenStartLine, screenStartOffset >= start, screenStartOffset < max(end, start + 1) {
                    screenStartRow = out.count
                }
                out.append(row)
                start = max(end, start + 1)
            } while start < line.count
        }
        if out.isEmpty { out.append(VTRow(columns: newColumns)) }

        // 3. The screen: blank rows below the cursor are dropped first; the old screen's top stays at the top
        // unless the text no longer fits; the cursor's row is never pushed out.
        let cursorOut = markOut[0].row
        var end = out.count
        while end - 1 > cursorOut, Self.isBlank(out[end - 1]) { end -= 1 }
        var top = end - screenStartRow > newRows ? end - newRows : screenStartRow
        top = min(max(top, cursorOut - newRows + 1, 0), cursorOut)
        var screen = Array(out[top..<min(out.count, top + newRows)])
        while screen.count < newRows { screen.append(VTRow(columns: newColumns)) }
        scrollback.replace(with: Array(out[0..<top]))

        var newSaved = saved
        if var s = saved {
            s.row = min(max(markOut[1].row - top, 0), newRows - 1)
            s.column = markOut[1].column
            s.wrap = false
            newSaved = s
        }
        return (screen, (cursorOut - top, markOut[0].column), newSaved)
    }
}
