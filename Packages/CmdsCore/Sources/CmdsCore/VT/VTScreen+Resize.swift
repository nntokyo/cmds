import Foundation

/// Resizing (#1047, #1205) as libghostty does it (`Screen.resize`, `PageList.resize`). Both screens take the new size
/// together. With autowrap on the primary screen is reflowed: soft-wrapped lines are wrapped again at the new width,
/// wide characters kept whole. The alternate screen, and with autowrap off also the primary one, is cut or padded.
///
/// The screen is always the last rows of all there are, history and screen. So a screen that gets lower pushes rows into
/// the history, after the blank ones at its end are dropped, and one that gets higher takes rows back from it when the
/// cursor is on its last row. What points at text (the cursors, the selection, the viewport) moves with it. A prompt the
/// shell draws anew after a resize is blanked, so that it is not there twice.
extension VTScreen {
    /// A position in rows counted from the oldest history row.
    typealias Position = (row: Int, column: Int)

    /// Largest grid a resize takes (a bound on memory, about 2 million cells).
    public static let maxRows = 1024
    public static let maxColumns = 2048

    /// A new size for both screens, at least 2 columns (a wide character always fits) and 1 row, at most
    /// `maxColumns` × `maxRows`.
    public mutating func resize(rows newRows: Int, columns newColumns: Int) {
        let newRows = min(max(1, newRows), Self.maxRows), newColumns = min(max(2, newColumns), Self.maxColumns)
        guard newRows != rows || newColumns != columns else { return }
        let selected = selectionPoints ?? []
        let viewport = onAlternateScreen ? inactive.viewportRow : viewportScreenRow
        let shownCursor: Cursor = (cursorRow, cursorColumn, pendingWrap)
        // The images' cells; those above all rows are on their way out and stay so far above.
        let primaryImages = onAlternateScreen ? inactive.images : images, alternateImages = onAlternateScreen ? images : inactive.images
        let primaryBase = onAlternateScreen ? 0 : removedRows, alternateBase = onAlternateScreen ? removedRows : 0
        let primaryCells = Self.cells(of: primaryImages, base: primaryBase)
        let alternateCells = Self.cells(of: alternateImages, base: alternateBase)
        let primary = onAlternateScreen ? inactive : ScreenState(grid: grid, saved: saved, cursor: shownCursor, widest: widest, semantic: semantic)
        let alternate = onAlternateScreen ? ScreenState(grid: grid, saved: saved, cursor: shownCursor, widest: widest) : inactive

        // The history takes part as it is, packed. A limit for the new width lowers what is kept only bit by bit
        // (`VTScrollback.append`): a pane made large for a moment keeps its history.
        let limit = scrollbackLimits?.rows(columns: newColumns) ?? scrollback.limit
        var first = Resizing(history: scrollback.allPacked, state: primary, rows: rows, columns: columns,
                             points: (onAlternateScreen ? [] : selected) + (viewport.map { [($0, 0)] } ?? []) + primaryCells.map(\.at))
        first.resize(rows: newRows, columns: newColumns, reflows: autowrap)
        if primary.semantic != .output { first.clearPrompt(shellRedrawsPrompt) }
        var second = Resizing(history: [], state: alternate, rows: rows, columns: columns, points: (onAlternateScreen ? selected : []) + alternateCells.map(\.at))
        second.resize(rows: newRows, columns: newColumns, reflows: false)
        second.dropHistory()

        let kept = first.take(historyLimit: max(limit, scrollback.count), byteLimit: scrollback.byteLimit)
        scrollback.replace(with: kept.history, limit: limit)
        let shown = onAlternateScreen ? second.take(historyLimit: 0) : kept, other = onAlternateScreen ? kept : second.take(historyLimit: 0)
        (grid, saved) = (shown.grid, shown.saved)
        (cursorRow, cursorColumn, pendingWrap) = shown.cursor
        (inactive.grid, inactive.saved, inactive.cursor) = (other.grid, other.saved, other.cursor)

        // The alternate screen is made when it is first shown.
        (widest, inactive.widest) = onAlternateScreen ? (second.widest, first.widest)
            : (first.widest, inactive.widest == 0 ? 0 : second.widest)
        let widthChanged = columns != newColumns
        (rows, columns) = (newRows, newColumns)
        if widthChanged { resetTabStops() }
        // Margins go back to the whole screen.
        (scrollTop, scrollBottom, leftMargin, rightMargin) = (0, newRows - 1, 0, newColumns - 1)
        if !selected.isEmpty { restoreSelection(Array(shown.points.prefix(selected.count))) }
        if viewport != nil { restoreViewport(kept.points[onAlternateScreen ? 0 : selected.count]) }
        let movedPrimary = Self.moved(primaryImages, primaryCells, Array(kept.points.suffix(primaryCells.count)),
                                      base: primaryBase)
        let movedAlternate = Self.moved(alternateImages, alternateCells,
                                        Array((onAlternateScreen ? shown : other).points.suffix(alternateCells.count)),
                                        base: alternateBase)
        (images, inactive.images) = onAlternateScreen ? (movedAlternate, movedPrimary) : (movedPrimary, movedAlternate)
    }

    /// The cells of a screen's images that are in its rows, counted from the oldest (`base`: its absolute number).
    private static func cells(of images: VTImageStore, base: Int) -> [(key: VTImageStore.Key, at: Position)] {
        images.placements.compactMap { key, placement in
            if case .cell(let row, let column) = placement.place, row >= base { (key, (row - base, column)) } else { nil }
        }
    }

    /// The images with those cells where the text went; one whose row is no longer kept goes.
    private static func moved(_ images: VTImageStore, _ cells: [(key: VTImageStore.Key, at: Position)], _ points: [Position?],
                              base: Int) -> VTImageStore {
        guard !cells.isEmpty else { return images }
        var images = images
        let places = Dictionary(uniqueKeysWithValues: zip(cells.map(\.key), points))
        images.movePlacements { key, placement, _, _ in
            guard let point = places[key] else { return placement }
            guard let point else { return nil }
            var placement = placement
            placement.place = .cell(row: base + point.row, column: point.column)
            return placement
        }
        return images
    }

    /// A cursor in the grid with its pending wrap.
    typealias Cursor = (row: Int, column: Int, wraps: Bool)

    /// What a shell does with its prompt after a resize (OSC 133;A;redraw=…, `osc.semantic_prompt.Redraw`): draws all of
    /// it anew, its last line only, or nothing.
    enum PromptRedraw: Sendable { case all, last, none }
}

/// One screen while its size changes: all its rows, the last `rows` of them the screen, and what points into them.
private struct Resizing {
    private var all: [VTPackedRow]
    private var rows: Int
    private var columns: Int
    /// The cursor, the saved one when there is one, then the points given.
    private var pins: [(row: Int, column: Int)?]
    private var wraps: Bool
    private var saved: VTScreen.SavedCursor?
    private var hasSaved: Bool { saved != nil }
    /// The cursor's row on the screen before; what follows depends on it.
    private let oldCursorRow: Int
    /// The most columns its rows have had since they were made (the capacity of libghostty's pages).
    private(set) var widest: Int

    init(history: [VTPackedRow], state: VTScreen.ScreenState, rows: Int, columns: Int, points: [VTScreen.Position]) {
        all = history + state.grid.map(VTPackedRow.init)
        (self.rows, self.columns) = (rows, columns)
        (saved, wraps, oldCursorRow) = (state.saved, state.cursor.wraps, state.cursor.row)
        widest = max(columns, state.widest)
        let base = history.count
        pins = [(base + state.cursor.row, state.cursor.column)]
        if let saved { pins.append((base + saved.row, saved.column)) }
        pins += points
    }

    private var top: Int { all.count - rows }

    mutating func resize(rows newRows: Int, columns newColumns: Int, reflows: Bool) {
        if !reflows {
            cut(to: newColumns)
            setRows(newRows)
        } else if newColumns < columns {
            setRows(newRows)
            reflow(to: newColumns)
        } else {
            if newColumns > columns { reflow(to: newColumns) }
            setRows(newRows)
        }
        finishCursors()
    }

    /// `resizeWithoutReflow`, the rows.
    private mutating func setRows(_ newRows: Int) {
        if newRows < rows {
            // Blank rows at the end go first, down to one something points at.
            var left = rows - newRows
            while left > 0, let last = all.last, !last.hasText, !pins.contains(where: { $0?.row == all.count - 1 }) {
                all.removeLast()
                left -= 1
            }
            rows = newRows
        } else if newRows > rows {
            // Rows come back from the history only when the cursor is on the last one.
            if oldCursorRow >= rows - 1 { append(blanks: newRows - all.count) } else { append(blanks: newRows - rows) }
            rows = newRows
        }
    }

    private mutating func append(blanks count: Int) {
        if count > 0 { all += Array(repeating: VTPackedRow(VTRow(columns: columns)), count: count) }
    }

    /// Without reflow, the columns: a wide character cut in half goes.
    private mutating func cut(to newColumns: Int) {
        guard newColumns != columns else { return }
        // Rows made wider than they ever were are copied, and then no longer go on in the next.
        let copies = newColumns > columns && (newColumns > widest || all.contains { $0.wrapped && $0.row.hasEdge })
        if copies { widest = newColumns }
        for i in all.indices {
            if all[i].storedCells <= newColumns, !all[i].wrapped, !all[i].continues {
                all[i].columns = newColumns
                continue
            }
            var row = all[i].row
            row.hasEdge = false
            if newColumns > columns {
                row.cells += Array(repeating: .blank, count: newColumns - columns)
                if copies { (row.wrapped, row.continues) = (false, false) }
                all[i] = VTPackedRow(row)
                continue
            }
            row.cells.removeLast(columns - newColumns)
            if row.cells[newColumns - 1].width == 2 { row.cells[newColumns - 1] = .blank }
            all[i] = VTPackedRow(row)
        }
        for i in pins.indices { if let pin = pins[i], pin.column >= newColumns { pins[i]?.column = newColumns - 1 } }
        columns = newColumns
    }

    /// `resizeCols`: the rows wrapped again, and the cursor kept as far from the end of the screen as it was when that
    /// needs no rows of text.
    private mutating func reflow(to newColumns: Int) {
        let remaining = max(0, rows - (oldCursorRow + 1)), wrapped = wrappedRowsToCursor()
        wrap(at: newColumns)
        columns = newColumns
        widest = newColumns
        append(blanks: rows - all.count)
        guard let cursor = pins[0], cursor.row >= top else { return }
        let more = max(0, wrappedRowsToCursor() - wrapped), below = rows - (cursor.row - top + 1)
        append(blanks: max(0, max(0, remaining - more) - below))
    }

    /// The rows from the screen's first to the cursor's that go on from the row before.
    private func wrappedRowsToCursor() -> Int {
        guard let cursor = pins[0], cursor.row >= top else { return 0 }
        return (top...cursor.row).filter { all[$0].continues }.count
    }

    /// `ReflowCursor.reflowRow` for each row.
    private mutating func wrap(at newColumns: Int) {
        var made = Reflowed(columns: newColumns)
        made.done.reserveCapacity(all.count)
        var pinned: [Int: [Int]] = [:]
        for (i, pin) in pins.enumerated() { if let pin { pinned[pin.row, default: []].append(i) } }
        let firstPinned = pinned.keys.min() ?? all.count
        for index in all.indices {
            let row = all[index], pointsHere = index < firstPinned ? nil : pinned[index]
            // Most lines are a row that fits: only its width changes.
            if pointsHere == nil, made.isAtLineStart {
                switch row.fit(newColumns) {
                case .whole:
                    made.add(row)
                    continue
                case .blank:
                    made.newRows += 1
                    continue
                case .no: break
                }
            }
            let points = pointsHere ?? []
            let source = row.row
            var length = columns
            if !source.wrapped {
                while length > 0, source.cells[length - 1].isUnused { length -= 1 }
                if length == 0, source.prompt != .none { length = 1 }
            }
            // What points past the text keeps its place as far as the new row has it.
            for i in points where i != 0 {
                guard var pin = pins[i] else { continue }
                if pin.column >= length { pin.column = min(pin.column, newColumns - 1 - made.startColumn) }
                pins[i] = pin
                length = max(length, pin.column + 1)
            }
            if points.contains(0), let cursor = pins[0] { length = max(length, cursor.column + 1) }
            // A blank row is only made once a row with something in it follows.
            guard length > 0 else {
                // Unlike in libghostty one that goes on from the row before ends that line, or the next would be joined to it
                // (the cursor's row after text as wide as the screen, then a line feed).
                if source.continues { made.newRows = max(made.newRows, 1) } else { made.newRows += 1 }
                continue
            }
            for move in made.add(source, length, points.compactMap { i in pins[i].map { (i, $0.column) } }) {
                pins[move.pin] = (move.row, move.column)
            }
        }
        all = made.finished()
    }

    /// The cursors after it: one whose row went into the history goes home, and a pending wrap that is no longer at the
    /// edge is the next cell.
    private mutating func finishCursors() {
        func finished(_ pin: (row: Int, column: Int)?, _ wraps: Bool) -> VTScreen.Cursor {
            var place = (row: top, column: 0)
            if let pin, pin.row >= top { place = pin }
            return wraps && place.column != columns - 1 ? (place.row, place.column + 1, false) : (place.row, place.column, wraps)
        }
        let cursor = finished(pins[0], wraps)
        (pins[0], wraps) = ((cursor.row, cursor.column), cursor.wraps)
        if hasSaved {
            let isKept = (pins[1]?.row ?? -1) >= top, place = finished(pins[1], isKept && saved?.wrap == true)
            pins[1] = (place.row, place.column)
            saved?.wrap = place.wraps
        }
    }

    /// Blanks the prompt the cursor is in, for the shell draws it anew (`clearPromptForRedraw`).
    mutating func clearPrompt(_ redraw: VTScreen.PromptRedraw) {
        guard let cursor = pins[0] else { return }
        let start: Int
        switch redraw {
        case .none: return
        case .last: start = cursor.row
        case .all:
            // The prompt at or above the cursor, from its first row.
            var row = cursor.row
            while row >= 0, all[row].prompt == .none { row -= 1 }
            guard row >= 0 else { return }
            var first = row
            while first > 0, all[first].prompt == .continuation, all[first - 1].prompt != .none { first -= 1 }
            // A prompt whose first row is no longer there is blanked from the cursor's row on only, as there.
            start = first == 0 && all[first].prompt == .continuation ? row : first
        }
        for i in start..<(redraw == .last ? start + 1 : all.count) {
            all[i] = VTPackedRow(VTRow(cells: Array(repeating: .blank, count: columns), used: 0, wrapped: all[i].wrapped, hasEdge: false,
                                        continues: all[i].continues, prompt: all[i].prompt))
        }
    }

    /// The alternate screen keeps none; what points there goes to the top left.
    mutating func dropHistory() {
        let gone = top
        all.removeFirst(gone)
        for i in pins.indices { if let pin = pins[i] { pins[i] = pin.row < gone ? (0, 0) : (pin.row - gone, pin.column) } }
    }

    /// The result, with at most `historyLimit` rows of history, no more of them than fill `byteLimit`; a point in rows
    /// dropped for that is nil.
    func take(historyLimit: Int, byteLimit: Int = .max)
        -> (history: [VTPackedRow], grid: [VTRow], cursor: VTScreen.Cursor, saved: VTScreen.SavedCursor?, points: [VTScreen.Position?]) {
        var dropped = max(0, top - historyLimit)
        if byteLimit < .max {
            var bytes = 0, first = top
            while first > dropped, bytes < byteLimit {
                first -= 1
                bytes += all[first].size
            }
            dropped = first
        }
        var saved = saved
        if hasSaved, let place = pins[1] {
            saved?.row = place.row - top
            saved?.column = place.column
        }
        let points = pins.dropFirst(hasSaved ? 2 : 1).map { pin -> VTScreen.Position? in
            pin.flatMap { $0.row >= dropped ? ($0.row - dropped, $0.column) : nil }
        }
        return (Array(all[dropped..<top]), all[top...].map(\.row), ((pins[0]?.row ?? top) - top, pins[0]?.column ?? 0, wraps), saved, points)
    }

    /// The rows made so far, and the one being written.
    private struct Reflowed {
        var done: [VTPackedRow] = []
        /// Rows to begin before the next text.
        var newRows = 0
        private let columns: Int
        /// Nil: the last of `done`, which is whole.
        private var current: VTRow?
        private var x = 0

        init(columns: Int) {
            self.columns = columns
            current = VTRow(columns: columns)
        }

        var isAtLineStart: Bool { newRows > 0 || (done.isEmpty && x == 0) }
        /// Where the next source row's text begins.
        var startColumn: Int { newRows > 0 || x == columns ? 0 : x }

        private mutating func nextRow() {
            if let current { done.append(VTPackedRow(current)) }
            (current, x) = (VTRow(columns: columns), 0)
        }

        private mutating func beginRows() {
            while newRows > 0 {
                nextRow()
                newRows -= 1
            }
        }

        /// A row as it is but for its width.
        mutating func add(_ row: VTPackedRow) {
            if newRows > 0 {
                // It takes the place of the row to begin.
                if let current { done.append(VTPackedRow(current)) }
                if newRows > 1 { done += Array(repeating: VTPackedRow(VTRow(columns: columns)), count: newRows - 1) }
            }
            done.append(row)
            done[done.count - 1].columns = columns
            (current, newRows) = (nil, 1)
        }

        /// The first `length` cells of `source`; gives back where its cells at the `points` went.
        mutating func add(_ source: VTRow, _ length: Int, _ points: [(pin: Int, column: Int)]) -> [(pin: Int, row: Int, column: Int)] {
            beginRows()
            var moved: [(pin: Int, row: Int, column: Int)] = []
            current?.prompt = source.prompt
            for i in 0..<length {
                let cell = source.cells[i]
                if x == columns { wrap(source.prompt) }
                for point in points where point.column == i { moved.append((point.pin, done.count, x)) }
                // The cell a wide character had no room in is no part of the line.
                if source.hasEdge, i == source.cells.count - 1 { continue }
                if cell.width == 2, x == columns - 1 {
                    current?.hasEdge = true
                    wrap(source.prompt) // what points at the character stays at the edge
                }
                current?.cells[x] = cell
                x += 1
            }
            if !source.wrapped { newRows += 1 }
            return moved
        }

        private mutating func wrap(_ prompt: VTRowPrompt) {
            current?.wrapped = true
            nextRow()
            current?.prompt = prompt
            current?.continues = true
        }

        func finished() -> [VTPackedRow] { current.map { done + [VTPackedRow($0)] } ?? done }
    }
}
