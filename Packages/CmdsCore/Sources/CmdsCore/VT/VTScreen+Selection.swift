import Foundation

/// Selection and copy on the screen (#1047 stage 4 item 6): libghostty's `Screen.select`, `selectWord`,
/// `selectWordBetween`, `selectLine`, `selectAll`, `selectionString` and `Selection.adjust`, over the screen's rows
/// (history then grid; `VTSelection` points).
///
/// The selection is kept in absolute rows: a row's screen row plus `removedRows`, the rows gone from the top so far.
/// A row scrolled into the history keeps its screen row, so the selection stays on its text without any work per
/// line of output; a row evicted from the history raises `removedRows`, and a point left on a row that is gone reads
/// as the top left cell, where libghostty moves the tracked pins of a pruned page. A resize maps the points through
/// the reflow (`VTScreen+Resize`); switching screens and a reset clear the selection, as in libghostty.
extension VTScreen {
    // MARK: Rows

    /// Rows of the history before the shown screen's rows (none on the alternate screen).
    var historyRowCount: Int { onAlternateScreen ? 0 : scrollback.count }

    /// The shown screen's rows: the history, then the grid.
    public var screenRowCount: Int { historyRowCount + rows }

    /// A screen row (0 = the oldest history row).
    func screenRow(_ index: Int) -> VTRow {
        let history = historyRowCount
        return index < history ? scrollback[index] : grid[index - history]
    }

    func rowIsWrapped(_ index: Int) -> Bool {
        let history = historyRowCount
        return index < history ? scrollback.packed(index).wrapped : grid[index - history].wrapped
    }

    func rowPrompt(_ index: Int) -> VTRowPrompt {
        let history = historyRowCount
        return index < history ? scrollback.packed(index).prompt : grid[index - history].prompt
    }

    private func cell(_ point: VTSelection.Point) -> VTCell {
        if point.row < historyRowCount { return scrollback.packed(point.row).cell(at: point.column) }
        let cells = screenRow(point.row).cells
        return point.column < cells.count ? cells[point.column] : .blank
    }

    private func hasText(_ point: VTSelection.Point) -> Bool { !cell(point).glyph.isEmpty }

    /// The cell's first scalar (libghostty's codepoint), nil when it holds no text.
    private static func codepoint(_ cell: VTCell) -> Unicode.Scalar? { cell.glyph.firstScalar }

    /// The next cell in reading order (to the next row's first cell at the end of a row), nil past the last.
    private func after(_ p: VTSelection.Point) -> VTSelection.Point? {
        if p.column + 1 < columns { return VTSelection.Point(row: p.row, column: p.column + 1) }
        return p.row + 1 < screenRowCount ? VTSelection.Point(row: p.row + 1, column: 0) : nil
    }

    /// The cell before in reading order (to the previous row's last cell), nil before the first.
    private func before(_ p: VTSelection.Point) -> VTSelection.Point? {
        if p.column > 0 { return VTSelection.Point(row: p.row, column: p.column - 1) }
        return p.row > 0 ? VTSelection.Point(row: p.row - 1, column: columns - 1) : nil
    }

    /// The point is the blank a wide character that did not fit left at the end of a wrapped row (a spacer head).
    private func isSpacerHead(_ p: VTSelection.Point) -> Bool {
        guard p.column == columns - 1, p.row + 1 < screenRowCount, rowIsWrapped(p.row) else { return false }
        return Self.endsInSpacerHead(screenRow(p.row), next: screenRow(p.row + 1))
    }

    // MARK: The selection

    /// The selection in screen rows; nil: none. A point whose row has left the top reads as the top left cell.
    public var selection: VTSelection? {
        get {
            guard let anchor = selectionAnchor else { return nil }
            return VTSelection(start: screenPoint(anchor.start), end: screenPoint(anchor.end),
                               rectangle: anchor.rectangle)
        }
        set {
            selectionAnchor = newValue.map {
                VTSelection(start: absolutePoint($0.start), end: absolutePoint($0.end), rectangle: $0.rectangle)
            }
        }
    }

    private func absolutePoint(_ p: VTSelection.Point) -> VTSelection.Point {
        VTSelection.Point(row: removedRows + min(max(p.row, 0), screenRowCount - 1),
                          column: min(max(p.column, 0), columns - 1))
    }

    /// `p` moved onto the screen (rows of history and grid, columns of a row).
    func clamped(_ p: VTSelection.Point) -> VTSelection.Point {
        VTSelection.Point(row: min(max(p.row, 0), max(screenRowCount - 1, 0)),
                          column: min(max(p.column, 0), columns - 1))
    }

    private func screenPoint(_ p: VTSelection.Point) -> VTSelection.Point {
        let row = p.row - removedRows
        guard row >= 0 else { return VTSelection.Point(row: 0, column: 0) }
        return VTSelection.Point(row: min(row, screenRowCount - 1), column: min(p.column, columns - 1))
    }

    /// Moves the selection's points on grid rows `rows` by `delta` rows (a line feed in a smaller scroll region).
    mutating func moveSelection(rows: ClosedRange<Int>, by delta: Int) {
        guard var anchor = selectionAnchor else { return }
        let base = removedRows + historyRowCount
        let range = (base + rows.lowerBound)...(base + rows.upperBound)
        if range.contains(anchor.start.row) { anchor.start.row += delta }
        if range.contains(anchor.end.row) { anchor.end.row += delta }
        selectionAnchor = anchor
    }

    /// The selection's points as screen rows for a resize (nil: none).
    var selectionPoints: [Position]? {
        selection.map { [($0.start.row, $0.start.column), ($0.end.row, $0.end.column)] }
    }

    /// The selection after a resize: its points at their new screen rows (nil: the row is gone, the top left cell).
    mutating func restoreSelection(_ points: [Position?]) {
        guard let anchor = selectionAnchor, points.count == 2 else { return }
        func point(_ p: Position?) -> VTSelection.Point {
            guard let p, p.row >= 0 else { return VTSelection.Point(row: 0, column: 0) }
            return VTSelection.Point(row: p.row, column: p.column)
        }
        selection = VTSelection(start: point(points[0]), end: point(points[1]), rectangle: anchor.rectangle)
    }

    // MARK: Word, line and all

    /// The codepoint a word selection reads at `p`: a wide character's tail reads its head, a spacer head the wide
    /// character on the next row; nil for a cell with no text.
    private func wordCodepoint(_ p: VTSelection.Point) -> Unicode.Scalar? {
        let here = cell(p)
        if here.isWideTail {
            return p.column > 0 ? Self.codepoint(cell(VTSelection.Point(row: p.row, column: p.column - 1))) : nil
        }
        if isSpacerHead(p) {
            let owner = cell(VTSelection.Point(row: p.row + 1, column: 0))
            return owner.width == 2 ? Self.codepoint(owner) : nil
        }
        return Self.codepoint(here)
    }

    /// The word at `point`: the run of cells around it that are all boundaries or all not (`boundaries`), across
    /// soft wraps but not hard line ends; nil on a cell with no text.
    public func selectWord(at point: VTSelection.Point,
                           boundaries: Set<Unicode.Scalar> = VTSelection.defaultWordBoundaries) -> VTSelection? {
        guard point.row >= 0, point.row < screenRowCount, point.column >= 0, point.column < columns,
              let first = wordCodepoint(point) else { return nil }
        let expectBoundary = boundaries.contains(first)

        var end = point
        while let next = after(end) {
            // A row is only left for the next when it wraps.
            if end.column == columns - 1, !rowIsWrapped(end.row) { break }
            guard let codepoint = wordCodepoint(next), boundaries.contains(codepoint) == expectBoundary else { break }
            end = next
        }

        var start = point
        while let previous = before(start) {
            if previous.column == columns - 1, !rowIsWrapped(previous.row) { break }
            guard let codepoint = wordCodepoint(previous), boundaries.contains(codepoint) == expectBoundary else {
                break
            }
            start = previous
        }
        return VTSelection(start: start, end: end)
    }

    /// The word nearest `start` between `start` and `end` (inclusive, either order): the first cell from `start`
    /// towards `end` that has a word.
    public func selectWordBetween(_ start: VTSelection.Point, _ end: VTSelection.Point,
                                  boundaries: Set<Unicode.Scalar> = VTSelection.defaultWordBoundaries)
        -> VTSelection? {
        let forward = start < end
        var current: VTSelection.Point? = start
        while let point = current {
            if forward ? end < point : point < end { return nil }
            if let word = selectWord(at: point, boundaries: boundaries) { return word }
            current = forward ? after(point) : before(point)
        }
        return nil
    }

    /// The line at `point` across soft wraps, without the `whitespace` at its ends (nil: kept). With
    /// `semanticPromptBoundary` it stops where the shell integration's marks change (prompt, command line, output),
    /// so a triple click on output does not take in the prompt that follows it. Nil when the line has nothing but
    /// whitespace.
    public func selectLine(at point: VTSelection.Point,
                           whitespace: Set<Unicode.Scalar>? = VTSelection.defaultLineWhitespace,
                           semanticPromptBoundary: Bool = true) -> VTSelection? {
        guard point.row >= 0, point.row < screenRowCount, point.column >= 0, point.column < columns else { return nil }
        typealias Point = VTSelection.Point
        let semantic: VTSemantic? = semanticPromptBoundary ? cell(point).semantic : nil
        func cells(_ row: Int) -> [VTCell] { screenRow(row).cells }

        // The start: back to the first row of the soft-wrapped line, or where the marks change.
        let startPin: Point = {
            if let semantic {
                let rowCells = cells(point.row)
                for x in stride(from: point.column, through: 0, by: -1) where rowCells[x].semantic != semantic {
                    return Point(row: point.row, column: x + 1)
                }
            }
            var previous = Point(row: point.row, column: 0)
            var row = point.row - 1
            while row >= 0 {
                guard rowIsWrapped(row) else { return Point(row: previous.row, column: 0) }
                if let semantic {
                    let rowCells = cells(row)
                    for x in stride(from: rowCells.count - 1, through: 0, by: -1) {
                        if rowCells[x].semantic != semantic { return previous }
                        previous = Point(row: row, column: x)
                    }
                } else {
                    previous = Point(row: row, column: 0)
                }
                row -= 1
            }
            return Point(row: previous.row, column: 0)
        }()

        // The end: on to the last row of the soft-wrapped line, or before where the marks change.
        var endPin: Point?
        rows: for row in point.row..<screenRowCount {
            let rowCells = cells(row)
            if let semantic {
                let from = row == point.row ? point.column : 0
                if from == 0, rowCells[0].semantic != semantic {
                    endPin = Point(row: row - 1, column: columns - 1)
                    break rows
                }
                for x in from..<rowCells.count where rowCells[x].semantic != semantic {
                    endPin = Point(row: row, column: x - 1)
                    break rows
                }
            }
            if !rowIsWrapped(row) {
                endPin = Point(row: row, column: columns - 1)
                break rows
            }
        }
        guard let endPin else { return nil }

        func isWhitespace(_ p: Point, _ set: Set<Unicode.Scalar>) -> Bool {
            guard let codepoint = Self.codepoint(cell(p)) else { return true }
            return set.contains(codepoint)
        }
        var start = startPin
        if let whitespace {
            var current: Point? = startPin
            while true {
                guard let p = current, p.row <= endPin.row, !(endPin < p) else { return nil }
                if !isWhitespace(p, whitespace) {
                    start = p
                    break
                }
                current = after(p)
            }
        }
        var end = endPin
        if let whitespace {
            var current: Point? = endPin
            while true {
                guard let p = current, p.row >= startPin.row else { return nil }
                if !isWhitespace(p, whitespace) {
                    end = p
                    break
                }
                current = before(p)
            }
        }
        return VTSelection(start: start, end: end)
    }

    /// Everything on the screen and in the history, without the whitespace around it; nil when there is no text.
    public func selectAll() -> VTSelection? {
        let whitespace: Set<Unicode.Scalar> = ["\u{0}", " ", "\t"]
        func isText(_ p: VTSelection.Point) -> Bool {
            guard let codepoint = Self.codepoint(cell(p)) else { return false }
            return !whitespace.contains(codepoint)
        }
        var current: VTSelection.Point? = VTSelection.Point(row: 0, column: 0)
        var start: VTSelection.Point?
        while let p = current {
            if isText(p) {
                start = p
                break
            }
            current = after(p)
        }
        guard let start else { return nil }
        current = VTSelection.Point(row: screenRowCount - 1, column: columns - 1)
        while let p = current {
            if isText(p) { return VTSelection(start: start, end: p) }
            current = before(p)
        }
        return nil
    }

    // MARK: Adjusting

    /// The selection with its end moved by a key (`Selection.adjust`): left and right to the previous or next cell
    /// with text, up and down a row (down to the next row with text), a page of rows, the top left, the last row
    /// with text, or the start or end of the row.
    public func adjusted(_ selection: VTSelection, _ adjustment: VTSelection.Adjustment) -> VTSelection {
        // A selection kept by a caller across a resize or a cleared history can be off the screen: clamped first.
        var selection = VTSelection(start: clamped(selection.start), end: clamped(selection.end),
                                    rectangle: selection.rectangle)
        var end = selection.end
        let last = columns - 1
        func rowHasText(_ row: Int) -> Bool { screenRow(row).cells.contains { !$0.glyph.isEmpty } }
        switch adjustment {
        case .up:
            if end.row > 0 { end.row -= 1 } else { end.column = 0 }
        case .down:
            if let row = (end.row + 1..<screenRowCount).first(where: rowHasText) {
                end.row = row
            } else {
                end.column = last
            }
        case .left:
            var current = before(end)
            while let p = current {
                if hasText(p) {
                    end = p
                    break
                }
                current = before(p)
            }
        case .right:
            var current = after(end)
            while let p = current {
                if hasText(p) {
                    end = p
                    break
                }
                current = after(p)
            }
        case .pageUp:
            if end.row - rows >= 0 { end.row -= rows } else { end = VTSelection.Point(row: 0, column: 0) }
        case .pageDown:
            if end.row + rows < screenRowCount {
                end.row += rows
            } else {
                return adjusted(selection, .end)
            }
        case .home:
            end = VTSelection.Point(row: 0, column: 0)
        case .end:
            if let row = (0..<screenRowCount).reversed().first(where: rowHasText) {
                end = VTSelection.Point(row: row, column: last)
            }
        case .beginningOfLine:
            end.column = 0
        case .endOfLine:
            end.column = last
        }
        selection.end = end
        return selection
    }

    /// Moves the end of the selection by a key (`adjusted`); nothing without a selection.
    public mutating func adjustSelection(_ adjustment: VTSelection.Adjustment) {
        guard let current = selection else { return }
        selection = adjusted(current, adjustment)
    }

    // MARK: Copy

    /// The selection's text as libghostty copies it (`selectionString`: `formatter.zig`'s plain output with
    /// `unwrap`): soft-wrapped rows joined, a wide character whole when either half is selected, blank cells written
    /// as spaces only before text on the same line, blank rows only before a row with text. With `trim`, spaces at
    /// the end of each line are dropped too. A rectangle takes its columns from every row.
    public func selectionString(_ selection: VTSelection, trim: Bool = true) -> String {
        let count = screenRowCount
        let tl = selection.topLeft
        var br = selection.bottomRight
        guard tl.row >= 0, tl.row < count, br.row >= tl.row else { return "" }
        br.row = min(br.row, count - 1)
        // An end on a spacer head goes on to the wide character on the next row.
        if !selection.rectangle, isSpacerHead(br) { br = VTSelection.Point(row: br.row + 1, column: 0) }
        let startX = max(tl.column, 0), endX = min(br.column, columns - 1)
        guard startX < columns, tl.row != br.row || startX <= endX else { return "" }

        var out = ""
        // Line breaks owed: each row not wrapped ends with one, written once a row with text follows.
        var blankRows = 0
        // Blank cells owed: written as spaces once text follows on the same line.
        var blankCells = 0
        for r in tl.row...br.row {
            let row = screenRow(r)
            let spacerHead = row.wrapped && r + 1 < count && Self.endsInSpacerHead(row, next: screenRow(r + 1))
            let rowEnd = min(selection.rectangle || r == br.row ? endX + 1 : columns, row.cells.count)
            var rowStart = 0
            if startX > 0, selection.rectangle || r == tl.row, startX < row.cells.count {
                // A start on a wide character's tail takes in its head; on a spacer head the row has nothing.
                if row.cells[startX].isWideTail {
                    rowStart = startX - 1
                } else if spacerHead, startX == columns - 1 {
                    continue
                } else {
                    rowStart = startX
                }
            }
            guard rowStart < rowEnd else {
                blankRows += 1
                continue
            }
            let cells = row.cells[rowStart..<rowEnd]
            guard cells.contains(where: { !$0.glyph.isEmpty }) else {
                blankRows += 1
                continue
            }
            if blankRows > 0 {
                out += String(repeating: "\n", count: blankRows)
                blankRows = 0
            }
            if !row.wrapped { blankRows += 1 }
            // Blanks carried over from the row this one continues are only kept across a soft wrap.
            if r == 0 || !rowIsWrapped(r - 1) { blankCells = 0 }
            for x in cells.indices {
                let cell = cells[x]
                if cell.isWideTail || (spacerHead && x == columns - 1) { continue }
                if cell.glyph.isEmpty || (trim && Self.codepoint(cell) == " ") {
                    blankCells += 1
                    continue
                }
                if blankCells > 0 {
                    out += String(repeating: " ", count: blankCells)
                    blankCells = 0
                }
                out += cell.text
            }
        }
        return out
    }

    /// The current selection's text (`selectionString`); nil without a selection.
    public func selectionText(trim: Bool = true) -> String? {
        selection.map { selectionString($0, trim: trim) }
    }
}
