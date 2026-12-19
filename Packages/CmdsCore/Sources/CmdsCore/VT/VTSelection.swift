import Foundation

/// A selection of cells (#1047 stage 4 item 6), libghostty's `terminal/Selection.zig`: a start and an end point in
/// any order (the end is where a drag is now), and whether it is a rectangle (Option held) rather than running from
/// the start to the end through whole rows between.
///
/// Points are screen rows, as `VTSession.screenRows` counts them: 0 is the oldest history row, then the screen's
/// rows (on the alternate screen, which has no history, only its rows). `VTScreen.selection` keeps a selection in
/// absolute rows underneath (`VTScreen.removedRows`), so a selection follows its text while output scrolls it into
/// the history, as libghostty's tracked pins do.
public struct VTSelection: Equatable, Sendable {
    /// A cell: its screen row and column.
    public struct Point: Hashable, Comparable, Sendable {
        public var row: Int
        public var column: Int
        public init(row: Int, column: Int) {
            self.row = row
            self.column = column
        }
        /// Reading order: rows first, then columns (libghostty's `Pin.before`).
        public static func < (a: Point, b: Point) -> Bool {
            a.row != b.row ? a.row < b.row : a.column < b.column
        }
    }

    /// How the start lies to the end: `forward` from the top left to the bottom right, `reverse` the other way.
    /// A rectangle dragged from the top right to the bottom left (or back) is `mirroredForward` (`mirroredReverse`):
    /// its corners are not its start and end.
    public enum Order: Sendable { case forward, reverse, mirroredForward, mirroredReverse }

    /// Moves of the end that keys make (`Selection.Adjustment`; `VTScreen.adjust`).
    public enum Adjustment: Sendable {
        case left, right, up, down, home, end, pageUp, pageDown, beginningOfLine, endOfLine
    }

    public var start: Point
    public var end: Point
    public var rectangle: Bool

    public init(start: Point, end: Point, rectangle: Bool = false) {
        self.start = start
        self.end = end
        self.rectangle = rectangle
    }

    /// `selection_codepoints.zig`'s word boundaries: ` \t'"│`|:;,()[]{}<>$` and NUL.
    public static let defaultWordBoundaries: Set<Unicode.Scalar> = [
        "\u{0}", " ", "\t", "'", "\"", "\u{2502}", "`", "|", ":", ";", ",", "(", ")", "[", "]", "{", "}", "<", ">", "$",
    ]

    /// The whitespace trimmed from the ends of a line selection (`default_line_whitespace`).
    public static let defaultLineWhitespace: Set<Unicode.Scalar> = ["\u{0}", " ", "\t"]

    public var order: Order {
        if rectangle {
            // Reverse (also a single column).
            if start.row > end.row, start.column >= end.column { return .reverse }
            if start.row >= end.row, start.column > end.column { return .reverse }
            // Bottom left to top right, top right to bottom left.
            if start.row > end.row, start.column < end.column { return .mirroredReverse }
            if start.row < end.row, start.column > end.column { return .mirroredForward }
            return .forward
        }
        return end < start ? .reverse : .forward
    }

    /// The top left cell (of a rectangle, its corner).
    public var topLeft: Point {
        switch order {
        case .forward: start
        case .reverse: end
        case .mirroredForward: Point(row: start.row, column: end.column)
        case .mirroredReverse: Point(row: end.row, column: start.column)
        }
    }

    /// The bottom right cell (of a rectangle, its corner).
    public var bottomRight: Point {
        switch order {
        case .forward: end
        case .reverse: start
        case .mirroredForward: Point(row: end.row, column: start.column)
        case .mirroredReverse: Point(row: start.row, column: end.column)
        }
    }

    /// The same cells with the start and end in `desired` order (`forward` for any order but `reverse`). A mirrored
    /// rectangle comes back with its corners as the start and end.
    public func ordered(_ desired: Order) -> VTSelection {
        if order == desired { return self }
        if desired == .reverse { return VTSelection(start: bottomRight, end: topLeft, rectangle: rectangle) }
        return VTSelection(start: topLeft, end: bottomRight, rectangle: rectangle)
    }

    /// Whether the cell is selected.
    public func contains(_ point: Point) -> Bool {
        let tl = topLeft, br = bottomRight
        if rectangle {
            return point.row >= tl.row && point.row <= br.row && point.column >= tl.column && point.column <= br.column
        }
        if tl.row == br.row { return point.row == tl.row && point.column >= tl.column && point.column <= br.column }
        if point.row == tl.row { return point.column >= tl.column }
        if point.row == br.row { return point.column <= br.column }
        return point.row > tl.row && point.row < br.row
    }

    /// Whether the cell at `row`, `column` is selected.
    public func contains(row: Int, column: Int) -> Bool { contains(Point(row: row, column: column)) }

    /// The selected part of `row` on a screen `columns` wide (nil: none), for drawing: from the start or column 0 to
    /// the end or the last column, a rectangle's columns on every row.
    public func containedRow(_ row: Int, columns: Int) -> VTSelection? {
        let tl = topLeft, br = bottomRight
        guard row >= tl.row, row <= br.row else { return nil }
        let last = max(columns - 1, 0)
        if rectangle {
            return VTSelection(start: Point(row: row, column: min(tl.column, last)),
                               end: Point(row: row, column: min(br.column, last)), rectangle: true)
        }
        if row == tl.row {
            if row == br.row { return VTSelection(start: tl, end: br) }
            return VTSelection(start: tl, end: Point(row: row, column: last))
        }
        if row == br.row { return VTSelection(start: Point(row: row, column: 0), end: br) }
        return VTSelection(start: Point(row: row, column: 0), end: Point(row: row, column: last))
    }
}
