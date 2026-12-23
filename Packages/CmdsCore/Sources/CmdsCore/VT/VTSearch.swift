import Foundation

/// A cell of a search hit. Rows are absolute so a hit keeps naming the same text while output scrolls it up: on the
/// primary screen `scrollback.pruned` plus the screen row (0 = the oldest history row), on the alternate screen the
/// grid row. `VTSearch.screenRow(_:in:)` turns one back into a screen row.
public struct VTSearchPoint: Hashable, Comparable, Sendable {
    public var row: Int
    public var column: Int
    public init(row: Int, column: Int) {
        self.row = row
        self.column = column
    }
    public static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.row, lhs.column) < (rhs.row, rhs.column)
    }
}

/// One hit: its first and last cell (inclusive), possibly on different rows of a soft-wrapped line. A wide character
/// is covered whole: when the hit ends on one, `end` is its tail column.
public struct VTSearchMatch: Hashable, Sendable {
    public var start: VTSearchPoint
    public var end: VTSearchPoint
    public init(start: VTSearchPoint, end: VTSearchPoint) {
        self.start = start
        self.end = end
    }
}

/// The find bar's search over the history and the screen (#1047, docs/internals/terminal-engine.md stage 4 step 7),
/// as libghostty's `terminal/search` does it:
/// - The text searched is the screen's plain text with soft-wrapped rows joined (`PageFormatter` with `.plain` and
///   `unwrap`): blank cells inside a line are spaces, blanks at the end of a line are dropped, wide tails and the
///   blank left at the edge before a wrapped wide character are skipped, lines end with "\n".
/// - The needle is compared byte for byte in UTF-8, ASCII letters without case (`std.ascii.findIgnoreCase`); other
///   characters exactly. Every start position counts, so hits may overlap ("aa" twice in "aaa").
/// - Hits are ordered newest first (`ScreenSearch.matches`): index 0 is the hit that starts last, at the bottom.
/// - Nothing is selected at first. `select(.next)` goes to an older hit and from none to index 0, `select(.previous)`
///   to a newer one and from none to the oldest; both wrap around (`ScreenSearch.select`).
/// - `update` follows new output as `reloadActive` and `feed` do: rows that are history and were already searched
///   are not searched again (history does not change); the screen and the rows that scrolled into history since the
///   last update are. Hits on rows that fell off the scrollback are dropped. The selected hit is found again by its
///   cells; if it fell off, the selection is dropped (libghostty's pruned history hit); if its cells no longer hold
///   it, the newest hit is selected (libghostty's `select(.next)` after a changed active area).
/// - A resize, a cleared scrollback, a lower scrollback limit, a full reset or a switch between the primary and the
///   alternate screen search everything again with nothing selected (libghostty does that on a resize).
///
/// Pure: it reads a `VTScreen` given to it and keeps no reference to it.
public struct VTSearch: Sendable {
    public enum Direction: Sendable {
        /// Towards older hits (up), as libghostty's `navigate_search:next`.
        case next
        /// Towards newer hits (down), as libghostty's `navigate_search:previous`.
        case previous
    }

    /// The text searched for ("": nothing is found).
    public let needle: String
    /// The needle's UTF-8 with ASCII letters lowercased.
    private let pattern: [UInt8]
    /// Every hit, newest first.
    public private(set) var matches: [VTSearchMatch] = []
    /// Index into `matches` of the selected hit (0: the newest), nil when none is.
    public private(set) var selectedIndex: Int?
    /// The selected hit's cells, to find it again after an update.
    private var selection: VTSearchMatch?
    /// What absolute rows meant at the last update; a change searches everything again.
    private var layout: Layout?
    /// The absolute row of the screen's first grid row at the last update: rows above it are history and searched.
    private var searchedTop = 0
    /// Changes whenever `matches` or the rows they are in change meaning (a new layout), so a reader can tell
    /// without comparing every hit.
    public private(set) var revision = 0
    /// How many rows below its first row a hit reaches at most (an upper bound over the hits kept).
    public private(set) var maxRowSpan = 0

    private struct Layout: Equatable {
        var rows: Int
        var columns: Int
        var alternate: Bool
        var generation: UInt64
        init(_ screen: VTScreen) {
            rows = screen.rows
            columns = screen.columns
            alternate = screen.onAlternateScreen
            generation = screen.scrollback.generation
        }
    }

    public init(needle: String) {
        self.needle = needle
        pattern = needle.utf8.map(Self.fold)
    }

    /// How many hits there are.
    public var total: Int { matches.count }

    /// Whether `other`'s absolute rows mean the same rows as this search's (both updated with the same layout).
    public func hasSameLayout(as other: VTSearch) -> Bool {
        layout == other.layout
    }

    private static func maxRowSpan(of matches: [VTSearchMatch]) -> Int {
        matches.reduce(0) { max($0, $1.end.row - $1.start.row) }
    }

    /// The selected hit, if any.
    public var selectedMatch: VTSearchMatch? {
        selectedIndex.map { matches[$0] }
    }

    /// Whether the absolute rows of the hits still mean the same rows of `screen` (no resize, cleared scrollback,
    /// new limit, full reset or screen switch since the last update). The cells may have changed.
    public func rowsAreValid(in screen: VTScreen) -> Bool {
        layout == Layout(screen)
    }

    /// Whether `other` searches for the same text (libghostty keeps a running search when only ASCII case differs).
    public func hasSameNeedle(as other: String) -> Bool {
        Array(other.utf8.map(Self.fold)) == pattern
    }

    // MARK: Updating and selecting

    /// Brings the hits up to date with `screen`, searching only what may have changed since the last call.
    public mutating func update(_ screen: VTScreen) {
        let first = Self.firstRow(of: screen)
        let count = Self.rowCount(of: screen)
        let gridTop = first + count - screen.rows
        let newLayout = Layout(screen)
        guard layout == newLayout else {
            layout = newLayout
            matches = pattern.isEmpty ? [] : Self.find(pattern, in: screen, rows: first..<first + count).reversed()
            maxRowSpan = Self.maxRowSpan(of: matches)
            selectedIndex = nil
            selection = nil
            searchedTop = gridTop
            revision += 1
            return
        }
        guard !pattern.isEmpty else { return }

        // The rows to search again: from the line holding the old screen's first row (a line can start in the
        // history), and as many lines before it as the needle has line breaks, so no hit can cross into it.
        var start = max(first, min(searchedTop, gridTop))
        start = Self.lineStart(start, in: screen, first: first)
        for _ in 0..<pattern.lazy.filter({ $0 == 0x0A }).count where start > first {
            start = Self.lineStart(start - 1, in: screen, first: first)
        }
        let kept = matches.filter { $0.start.row >= first && $0.start.row < start }
        let fresh = Array(Self.find(pattern, in: screen, rows: start..<first + count).reversed())
        // Newest first, so the hits searched again were a prefix: compare only those and the count kept.
        let searchedAgain = matches.prefix { $0.start.row >= start }
        if kept.count != matches.count - searchedAgain.count || !searchedAgain.elementsEqual(fresh) {
            revision += 1
        }
        matches = fresh + kept
        maxRowSpan = max(maxRowSpan, Self.maxRowSpan(of: fresh))
        searchedTop = gridTop

        guard let selected = selection else { return }
        if let index = matches.firstIndex(of: selected) {
            selectedIndex = index
        } else if selected.start.row < first || matches.isEmpty {
            // It fell off the scrollback (or nothing is left): no selection.
            selectedIndex = nil
            selection = nil
        } else {
            // Its cells changed: the newest hit.
            selectedIndex = 0
            selection = matches[0]
        }
    }

    /// Updates with `screen`, then selects the next or previous hit, wrapping around; false when there is none.
    @discardableResult
    public mutating func select(_ direction: Direction, in screen: VTScreen) -> Bool {
        update(screen)
        guard !matches.isEmpty else {
            selectedIndex = nil
            selection = nil
            return false
        }
        let index: Int
        switch (direction, selectedIndex) {
        case (.next, nil): index = 0
        case (.next, let current?): index = current + 1 >= matches.count ? 0 : current + 1
        case (.previous, nil): index = matches.count - 1
        case (.previous, let current?): index = current == 0 ? matches.count - 1 : current - 1
        }
        selectedIndex = index
        selection = matches[index]
        return true
    }

    // MARK: Rows

    /// The absolute row of `screen`'s first screen row (the oldest history row, or the first grid row of the
    /// alternate screen).
    public static func firstRow(of screen: VTScreen) -> Int {
        screen.onAlternateScreen ? 0 : screen.scrollback.pruned
    }

    /// The screen row (0 = the oldest history row) of an absolute row, nil when it is not on the screen any more.
    public static func screenRow(_ absoluteRow: Int, in screen: VTScreen) -> Int? {
        let row = absoluteRow - firstRow(of: screen)
        return row >= 0 && row < rowCount(of: screen) ? row : nil
    }

    /// History and grid rows of the screen shown (the alternate screen has no history).
    static func rowCount(of screen: VTScreen) -> Int {
        (screen.onAlternateScreen ? 0 : screen.scrollback.count) + screen.rows
    }

    /// The row at an absolute row number (which must be on the screen).
    static func row(_ absoluteRow: Int, in screen: VTScreen) -> VTRow {
        let index = absoluteRow - firstRow(of: screen)
        if screen.onAlternateScreen { return screen.grid[index] }
        let history = screen.scrollback.count
        return index < history ? screen.scrollback[index] : screen.grid[index - history]
    }

    /// The first row of the line that `absoluteRow` is part of (following soft wraps up, not past `first`).
    private static func lineStart(_ absoluteRow: Int, in screen: VTScreen, first: Int) -> Int {
        var row = absoluteRow
        while row > first, Self.row(row - 1, in: screen).wrapped { row -= 1 }
        return row
    }

    // MARK: Matching

    private static func fold(_ byte: UInt8) -> UInt8 {
        byte >= 0x41 && byte <= 0x5A ? byte | 0x20 : byte
    }

    /// Hits of `pattern` (folded UTF-8) on the absolute rows `rows`, oldest first. The rows should start a line.
    static func find(_ pattern: [UInt8], in screen: VTScreen, rows: Range<Int>) -> [VTSearchMatch] {
        guard !pattern.isEmpty, !rows.isEmpty else { return [] }
        // The text, folded, and the cell each byte came from.
        var text: [UInt8] = []
        var cellRow: [Int32] = []
        var cellColumn: [Int32] = []
        let capacity = rows.count * (screen.columns + 1)
        text.reserveCapacity(capacity)
        cellRow.reserveCapacity(capacity)
        cellColumn.reserveCapacity(capacity)
        // Blank cells not written yet: written as spaces once text follows on the line, dropped at its end.
        var blanks: [(row: Int32, column: Int32)] = []
        // The line's first row and its last cell written, for its line break.
        var lineFirst: Int32 = 0
        var lineLast: (row: Int32, column: Int32)?
        var next = row(rows.lowerBound, in: screen)
        for absolute in rows {
            let current = next
            let hasNext = absolute + 1 < rows.upperBound
            if hasNext { next = row(absolute + 1, in: screen) }
            let rowIndex = Int32(absolute - rows.lowerBound)
            var cells = current.cells.count
            // The blank left at the edge when a wide character did not fit is not part of the line (a spacer head).
            if current.wrapped, hasNext, next.cells.first?.width == 2, let last = current.cells.last,
               VTScreen.isPlainBlank(last) {
                cells -= 1
            }
            for column in 0..<cells {
                let cell = current.cells[column]
                if cell.isWideTail { continue }
                if cell.glyph.isEmpty || cell.glyph == VTCellText(" ") {
                    blanks.append((rowIndex, Int32(column)))
                    continue
                }
                for blank in blanks {
                    text.append(0x20)
                    cellRow.append(blank.row)
                    cellColumn.append(blank.column)
                }
                blanks.removeAll(keepingCapacity: true)
                for byte in cell.text.utf8 {
                    text.append(fold(byte))
                    cellRow.append(rowIndex)
                    cellColumn.append(Int32(column))
                }
                lineLast = (rowIndex, Int32(column))
            }
            if !current.wrapped {
                blanks.removeAll(keepingCapacity: true)
                // The line break belongs to the line's last cell, or to the first cell of a blank line, as in
                // libghostty's point map (formatter.zig: the first deferred newline keeps the last point, the
                // others name their blank rows).
                let owner = lineLast ?? (lineFirst, 0)
                text.append(0x0A)
                cellRow.append(owner.row)
                cellColumn.append(owner.column)
                lineFirst = rowIndex + 1
                lineLast = nil
            } else if !hasNext {
                // A soft-wrapped last row ends without a line break (sliding_window.zig `last_row_wrapped`).
                blanks.removeAll(keepingCapacity: true)
            }
        }

        var found: [VTSearchMatch] = []
        let length = pattern.count
        guard text.count >= length else { return [] }
        // The row of the hit before: many hits are on one.
        var ending: (row: Int, cells: [VTCell])?
        text.withUnsafeBufferPointer { text in
            pattern.withUnsafeBufferPointer { pattern in
                let head = pattern[0]
                for offset in 0...(text.count - length) where text[offset] == head {
                    var index = 1
                    while index < length, text[offset + index] == pattern[index] { index += 1 }
                    guard index == length else { continue }
                    let last = offset + length - 1
                    let endRow = rows.lowerBound + Int(cellRow[last])
                    var endColumn = Int(cellColumn[last])
                    if ending?.row != endRow { ending = (endRow, row(endRow, in: screen).cells) }
                    let endCells = ending?.cells ?? []
                    if endColumn < endCells.count, endCells[endColumn].width == 2 { endColumn += 1 }
                    found.append(VTSearchMatch(
                        start: VTSearchPoint(row: rows.lowerBound + Int(cellRow[offset]),
                                             column: Int(cellColumn[offset])),
                        end: VTSearchPoint(row: endRow, column: max(0, min(endColumn, endCells.count - 1)))))
                }
            }
        }
        return found
    }
}
