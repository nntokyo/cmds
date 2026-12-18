import Foundation

/// A colour as the program set it (#1047).
public enum VTColor: Equatable, Hashable, Sendable {
    case `default`
    /// 0–255: the 16 ANSI colours, the 6×6×6 cube and the grey ramp.
    case indexed(UInt8)
    case rgb(UInt8, UInt8, UInt8)
}

/// A cell's attributes (SGR).
public struct VTStyle: Equatable, Hashable, Sendable {
    public enum Underline: UInt8, Sendable { case none, single, double, curly, dotted, dashed }
    public var foreground: VTColor = .default
    public var background: VTColor = .default
    public var underlineColor: VTColor = .default
    public var bold = false
    public var faint = false
    public var italic = false
    public var underline: Underline = .none
    public var blink = false
    public var inverse = false
    public var invisible = false
    public var strikethrough = false
    public var overline = false
    public init() {}
}

/// One cell of the grid. A wide character fills its cell and leaves `wideTail` in the next one.
public struct VTCell: Equatable, Sendable {
    /// The grapheme drawn here ("" for an empty cell or a wide tail).
    public var text: String
    public var style: VTStyle
    public var width: UInt8
    /// OSC 8 link id (index into `VTScreen.links`), 0: none.
    public var link: Int32
    public static let blank = VTCell(text: "", style: VTStyle(), width: 1, link: 0)
    public var isWideTail: Bool { width == 0 }
}

/// A row: its cells and whether it continues on the next row (a soft wrap).
public struct VTRow: Equatable, Sendable {
    public var cells: [VTCell]
    public var wrapped = false
    init(columns: Int, style: VTStyle = VTStyle()) {
        var blank = VTCell.blank
        blank.style.background = style.background
        cells = Array(repeating: blank, count: columns)
    }
    /// The row's text, wide tails skipped, trailing blanks trimmed.
    public var text: String {
        var out = ""
        for cell in cells where !cell.isWideTail { out += cell.text.isEmpty ? " " : cell.text }
        while out.hasSuffix(" ") { out.removeLast() }
        return out
    }
}

/// The terminal's screen: a grid of styled cells, the cursor, modes, scroll region, the alternate screen and a
/// bounded scrollback. `VTTerminal` drives it from `VTParser`'s actions.
public struct VTScreen: Sendable {
    public private(set) var rows: Int
    public private(set) var columns: Int
    public internal(set) var grid: [VTRow]
    /// Rows scrolled off the top of the primary screen, oldest first.
    public internal(set) var scrollback: [VTRow] = []
    public var scrollbackLimit: Int
    public internal(set) var cursorRow = 0
    public internal(set) var cursorColumn = 0
    /// The last column was written: the next character wraps first (DEC's pending wrap).
    var pendingWrap = false
    public internal(set) var style = VTStyle()
    var scrollTop = 0
    var scrollBottom: Int
    public internal(set) var autowrap = true
    public internal(set) var originMode = false
    public internal(set) var insertMode = false
    public internal(set) var cursorVisible = true
    public internal(set) var onAlternateScreen = false
    var tabStops: Set<Int>
    var saved: (row: Int, column: Int, style: VTStyle, origin: Bool, wrap: Bool)?
    var primary: (grid: [VTRow], cursorRow: Int, cursorColumn: Int, saved: (row: Int, column: Int, style: VTStyle, origin: Bool, wrap: Bool)?)?
    var link: Int32 = 0
    public internal(set) var links: [String] = []
    /// The last printed grapheme, for REP (CSI b).
    var lastPrinted: String?

    public init(rows: Int, columns: Int, scrollbackLimit: Int = 10_000) {
        self.rows = max(1, rows)
        self.columns = max(1, columns)
        self.scrollbackLimit = scrollbackLimit
        grid = Array(repeating: VTRow(columns: max(1, columns)), count: max(1, rows))
        scrollBottom = max(1, rows) - 1
        tabStops = Set(stride(from: 8, to: max(1, columns), by: 8))
    }

    // MARK: Reading

    /// The visible screen's text, rows joined by "\n" (as `TerminalSurface.visibleText`).
    public var text: String { grid.map(\.text).joined(separator: "\n") }

    // MARK: Printing

    mutating func print(_ grapheme: String, width: Int) {
        guard width > 0 else {
            // A combining mark or zero-width joiner: joins the previous cell's grapheme.
            appendToPrevious(grapheme)
            return
        }
        if pendingWrap, autowrap {
            grid[cursorRow].wrapped = true
            newLine()
            cursorColumn = 0
        }
        pendingWrap = false
        // A wide character that does not fit at the end of the row wraps first (or is placed at the last cell).
        if width == 2, cursorColumn == columns - 1 {
            if autowrap {
                grid[cursorRow].wrapped = true
                newLine()
                cursorColumn = 0
            } else {
                return
            }
        }
        if insertMode { insertBlanks(width) }
        clearWide(at: cursorColumn)
        if width == 2 { clearWide(at: cursorColumn + 1) }
        grid[cursorRow].cells[cursorColumn] = VTCell(text: grapheme, style: style, width: UInt8(width), link: link)
        if width == 2, cursorColumn + 1 < columns {
            grid[cursorRow].cells[cursorColumn + 1] = VTCell(text: "", style: style, width: 0, link: link)
        }
        lastPrinted = grapheme
        if cursorColumn + width >= columns {
            cursorColumn = columns - 1
            pendingWrap = true
        } else {
            cursorColumn += width
        }
    }

    private mutating func appendToPrevious(_ mark: String) {
        var row = cursorRow, column = pendingWrap ? cursorColumn : cursorColumn - 1
        if column < 0 {
            guard row > 0, grid[row - 1].wrapped else { return }
            row -= 1
            column = columns - 1
        }
        if grid[row].cells[column].isWideTail, column > 0 { column -= 1 }
        grid[row].cells[column].text += mark
    }

    /// Writing over half of a wide character blanks its other half.
    private mutating func clearWide(at column: Int) {
        guard column >= 0, column < columns else { return }
        let cell = grid[cursorRow].cells[column]
        if cell.isWideTail, column > 0 {
            grid[cursorRow].cells[column - 1] = blankCell()
        } else if cell.width == 2, column + 1 < columns {
            grid[cursorRow].cells[column + 1] = blankCell()
        }
    }

    func blankCell() -> VTCell {
        var cell = VTCell.blank
        cell.style.background = style.background // erase with the current background (BCE)
        return cell
    }

    // MARK: Lines and scrolling

    /// LF / IND: down a row, scrolling the region at its bottom.
    mutating func newLine() {
        pendingWrap = false
        if cursorRow == scrollBottom {
            scrollUp(1)
        } else if cursorRow < rows - 1 {
            cursorRow += 1
        }
    }

    /// RI: up a row, scrolling the region down at its top.
    mutating func reverseIndex() {
        pendingWrap = false
        if cursorRow == scrollTop { scrollDown(1) } else if cursorRow > 0 { cursorRow -= 1 }
    }

    mutating func scrollUp(_ count: Int) {
        let n = min(max(count, 1), scrollBottom - scrollTop + 1)
        for _ in 0..<n {
            let gone = grid.remove(at: scrollTop)
            // Only the full-screen region of the primary screen feeds the scrollback.
            if scrollTop == 0, !onAlternateScreen, scrollbackLimit > 0 {
                scrollback.append(gone)
                if scrollback.count > scrollbackLimit { scrollback.removeFirst(scrollback.count - scrollbackLimit) }
            }
            grid.insert(VTRow(columns: columns, style: style), at: scrollBottom)
        }
    }

    mutating func scrollDown(_ count: Int) {
        let n = min(max(count, 1), scrollBottom - scrollTop + 1)
        for _ in 0..<n {
            grid.remove(at: scrollBottom)
            grid.insert(VTRow(columns: columns, style: style), at: scrollTop)
        }
    }

    // MARK: Cursor

    mutating func moveTo(row: Int, column: Int) {
        pendingWrap = false
        let top = originMode ? scrollTop : 0, bottom = originMode ? scrollBottom : rows - 1
        cursorRow = min(max(row + top, top), bottom)
        cursorColumn = min(max(column, 0), columns - 1)
    }

    mutating func moveRelative(rows dr: Int, columns dc: Int) {
        pendingWrap = false
        // Up and down stop at the scroll region when the cursor is inside it.
        let inRegion = cursorRow >= scrollTop && cursorRow <= scrollBottom
        let top = inRegion ? scrollTop : 0, bottom = inRegion ? scrollBottom : rows - 1
        cursorRow = min(max(cursorRow + dr, top), bottom)
        cursorColumn = min(max(cursorColumn + dc, 0), columns - 1)
    }

    mutating func carriageReturn() {
        pendingWrap = false
        cursorColumn = 0
    }

    mutating func backspace() {
        if pendingWrap { pendingWrap = false; return }
        if cursorColumn > 0 { cursorColumn -= 1 }
    }

    mutating func tab(_ count: Int = 1) {
        for _ in 0..<max(count, 1) {
            cursorColumn = tabStops.filter { $0 > cursorColumn }.min() ?? columns - 1
        }
        cursorColumn = min(cursorColumn, columns - 1)
    }

    mutating func backTab(_ count: Int = 1) {
        for _ in 0..<max(count, 1) { cursorColumn = tabStops.filter { $0 < cursorColumn }.max() ?? 0 }
    }

    // MARK: Erasing and editing

    /// ED: 0 below, 1 above, 2 all, 3 the scrollback.
    mutating func eraseDisplay(_ mode: Int) {
        pendingWrap = false
        switch mode {
        case 0:
            eraseLine(0)
            for row in (cursorRow + 1)..<rows { grid[row] = VTRow(columns: columns, style: style) }
        case 1:
            eraseLine(1)
            for row in 0..<cursorRow { grid[row] = VTRow(columns: columns, style: style) }
        case 2:
            for row in 0..<rows { grid[row] = VTRow(columns: columns, style: style) }
        case 3:
            scrollback.removeAll()
        default: break
        }
    }

    /// EL: 0 right of the cursor, 1 left, 2 all.
    mutating func eraseLine(_ mode: Int) {
        pendingWrap = false
        let range: Range<Int>
        switch mode {
        case 0: range = cursorColumn..<columns
        case 1: range = 0..<(cursorColumn + 1)
        case 2: range = 0..<columns
        default: return
        }
        for column in range { grid[cursorRow].cells[column] = blankCell() }
        if mode != 1 { grid[cursorRow].wrapped = false }
    }

    /// ECH: `count` cells from the cursor blanked.
    mutating func eraseCharacters(_ count: Int) {
        pendingWrap = false
        for column in cursorColumn..<min(columns, cursorColumn + max(count, 1)) { grid[cursorRow].cells[column] = blankCell() }
    }

    /// ICH
    mutating func insertBlanks(_ count: Int) {
        let n = min(max(count, 1), columns - cursorColumn)
        var cells = grid[cursorRow].cells
        cells.insert(contentsOf: Array(repeating: blankCell(), count: n), at: cursorColumn)
        cells.removeLast(n)
        grid[cursorRow].cells = cells
    }

    /// DCH
    mutating func deleteCharacters(_ count: Int) {
        pendingWrap = false
        let n = min(max(count, 1), columns - cursorColumn)
        var cells = grid[cursorRow].cells
        cells.removeSubrange(cursorColumn..<(cursorColumn + n))
        cells.append(contentsOf: Array(repeating: blankCell(), count: n))
        grid[cursorRow].cells = cells
    }

    /// IL: only inside the scroll region.
    mutating func insertLines(_ count: Int) {
        guard cursorRow >= scrollTop, cursorRow <= scrollBottom else { return }
        let n = min(max(count, 1), scrollBottom - cursorRow + 1)
        for _ in 0..<n {
            grid.remove(at: scrollBottom)
            grid.insert(VTRow(columns: columns, style: style), at: cursorRow)
        }
        cursorColumn = 0
        pendingWrap = false
    }

    /// DL: only inside the scroll region.
    mutating func deleteLines(_ count: Int) {
        guard cursorRow >= scrollTop, cursorRow <= scrollBottom else { return }
        let n = min(max(count, 1), scrollBottom - cursorRow + 1)
        for _ in 0..<n {
            grid.remove(at: cursorRow)
            grid.insert(VTRow(columns: columns, style: style), at: scrollBottom)
        }
        cursorColumn = 0
        pendingWrap = false
    }

    /// DECSTBM (1-based, inclusive); the cursor goes home.
    mutating func setScrollRegion(top: Int, bottom: Int) {
        let t = max(top, 1) - 1, b = min(bottom <= 0 ? rows : bottom, rows) - 1
        guard t < b else { return }
        scrollTop = t
        scrollBottom = b
        moveTo(row: 0, column: 0)
    }

    // MARK: Modes and saved state

    mutating func saveCursor() {
        saved = (cursorRow, cursorColumn, style, originMode, pendingWrap)
    }

    mutating func restoreCursor() {
        guard let saved else {
            moveTo(row: 0, column: 0)
            style = VTStyle()
            return
        }
        cursorRow = min(saved.row, rows - 1)
        cursorColumn = min(saved.column, columns - 1)
        style = saved.style
        originMode = saved.origin
        pendingWrap = saved.wrap
    }

    /// 1049: the cursor saved, the alternate screen cleared and shown; off: the primary screen back as it was.
    mutating func setAlternateScreen(_ on: Bool) {
        guard on != onAlternateScreen else { return }
        if on {
            primary = (grid, cursorRow, cursorColumn, saved)
            saveCursor()
            grid = Array(repeating: VTRow(columns: columns), count: rows)
            onAlternateScreen = true
        } else if let primary {
            grid = primary.grid
            onAlternateScreen = false
            saved = primary.saved
            cursorRow = primary.cursorRow
            cursorColumn = primary.cursorColumn
            self.primary = nil
            restoreCursorIfSaved()
        }
        pendingWrap = false
    }

    private mutating func restoreCursorIfSaved() {
        if saved != nil { restoreCursor() }
    }

    mutating func setOrigin(_ on: Bool) { originMode = on; moveTo(row: 0, column: 0) }
    mutating func setAutowrap(_ on: Bool) { autowrap = on; if !on { pendingWrap = false } }
    mutating func setInsert(_ on: Bool) { insertMode = on }
    mutating func setCursorVisible(_ on: Bool) { cursorVisible = on }
    mutating func setTabStop() { tabStops.insert(cursorColumn) }
    mutating func clearTabStops(all: Bool) { if all { tabStops.removeAll() } else { tabStops.remove(cursorColumn) } }

    mutating func setLink(_ uri: String?) {
        guard let uri, !uri.isEmpty else { link = 0; return }
        if let index = links.firstIndex(of: uri) { link = Int32(index + 1); return }
        links.append(uri)
        link = Int32(links.count)
    }

    /// RIS
    mutating func reset() {
        self = VTScreen(rows: rows, columns: columns, scrollbackLimit: scrollbackLimit)
    }

    // MARK: Resize

    /// A new size: rows that do not fit go to the scrollback (primary screen), and soft-wrapped lines are reflowed to
    /// the new width; the cursor stays on the same character.
    public mutating func resize(rows newRows: Int, columns newColumns: Int) {
        let newRows = max(1, newRows), newColumns = max(1, newColumns)
        if newColumns != columns, !onAlternateScreen {
            reflow(to: newColumns)
        } else if newColumns != columns {
            grid = grid.map { row in
                var row = row
                if newColumns > columns { row.cells += Array(repeating: VTCell.blank, count: newColumns - columns) } else { row.cells.removeLast(columns - newColumns) }
                return row
            }
            columns = newColumns
            cursorColumn = min(cursorColumn, columns - 1)
        }
        if newRows < rows {
            // Rows below the cursor go first, then the top ones into the scrollback.
            var extra = rows - newRows
            while extra > 0, grid.count - 1 > cursorRow, grid.last?.text.isEmpty == true {
                grid.removeLast()
                extra -= 1
            }
            if extra > 0 {
                let top = grid.prefix(extra)
                if !onAlternateScreen { scrollback.append(contentsOf: top) }
                grid.removeFirst(extra)
                cursorRow = max(0, cursorRow - extra)
            }
            grid = Array(grid.prefix(newRows))
        } else if newRows > rows {
            // Rows come back from the scrollback first (primary screen), else blank rows at the bottom.
            var add = newRows - rows
            while add > 0, !onAlternateScreen, let last = scrollback.popLast() {
                grid.insert(last, at: 0)
                cursorRow += 1
                add -= 1
            }
            grid += Array(repeating: VTRow(columns: columns), count: add)
        }
        rows = newRows
        if scrollback.count > scrollbackLimit { scrollback.removeFirst(scrollback.count - scrollbackLimit) }
        scrollTop = 0
        scrollBottom = rows - 1
        cursorRow = min(cursorRow, rows - 1)
        tabStops = Set(stride(from: 8, to: columns, by: 8))
        pendingWrap = false
    }

    /// Joins soft-wrapped rows of scrollback and screen into lines and wraps them again at `newColumns`.
    private mutating func reflow(to newColumns: Int) {
        let all = scrollback + grid
        let cursorIndex = scrollback.count + cursorRow
        var lines: [[VTCell]] = []
        var current: [VTCell] = []
        var cursorLine = 0, cursorOffset = 0
        for (index, row) in all.enumerated() {
            if index == cursorIndex {
                cursorLine = lines.count
                cursorOffset = current.count + cursorColumn
            }
            var cells = row.cells
            if !row.wrapped {
                // Trailing blanks are not part of the line (the cursor's own row keeps up to the cursor).
                let keep = index == cursorIndex ? cursorColumn + 1 : 0
                while cells.count > keep, let last = cells.last, last.text.isEmpty, !last.isWideTail,
                      last.style.background == .default { cells.removeLast() }
            }
            current += cells
            if !row.wrapped {
                lines.append(current)
                current = []
            }
        }
        if !current.isEmpty { lines.append(current) }
        var out: [VTRow] = []
        var newCursorRow = 0, newCursorColumn = 0
        for (lineIndex, line) in lines.enumerated() {
            var start = 0
            repeat {
                var end = min(start + newColumns, line.count)
                // A wide character is not split across rows.
                if end < line.count, end > start, line[end].isWideTail { end -= 1 }
                var row = VTRow(columns: newColumns)
                for (i, cell) in line[start..<end].enumerated() { row.cells[i] = cell }
                row.wrapped = end < line.count
                if lineIndex == cursorLine, cursorOffset >= start, cursorOffset < max(end, start + 1) || end >= line.count {
                    newCursorRow = out.count
                    newCursorColumn = min(cursorOffset - start, newColumns - 1)
                }
                out.append(row)
                start = max(end, start + 1)
            } while start < line.count
        }
        columns = newColumns
        // The screen is the last `rows` rows, moved up when the cursor would be above it; blank rows fill below.
        var top = max(0, out.count - rows)
        if newCursorRow < top { top = newCursorRow }
        while out.count < top + rows { out.append(VTRow(columns: newColumns)) }
        scrollback = Array(out[0..<top])
        grid = Array(out[top..<(top + rows)])
        cursorRow = min(max(newCursorRow - top, 0), rows - 1)
        cursorColumn = newCursorColumn
    }
}
