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

/// What a cell holds by the shell integration's marks (OSC 133): program output (the default), the command line a
/// person types (after 133;B), or the prompt (after 133;A/P).
public enum VTSemantic: UInt8, Sendable { case output, input, prompt }

/// A row's prompt mark: none, a primary prompt (`k=i`/`k=r`) or a continuation (`k=c`/`k=s`, or a prompt or command
/// line that went on to the next row).
public enum VTRowPrompt: UInt8, Sendable { case none, prompt, continuation }

/// One cell of the grid. A wide character fills its cell and leaves a wide tail (width 0) in the next one.
public struct VTCell: Equatable, Sendable {
    // The glyph first and the width last: `VTPackedRow` compares the bytes between them.
    var glyph: VTCellText
    public var style: VTStyle
    /// OSC 8 link id, 0: none.
    public var link: Int32
    /// What the shell integration said this cell is (OSC 133; libghostty's `semantic_content`).
    public var semantic: VTSemantic
    public var width: UInt8
    /// No bytes between two cells that are nobody's: equal rows of blanks are then equal bytes.
    private var unused: UInt16 = 0
    public static let blank = VTCell(glyph: .empty, style: VTStyle(), width: 1, link: 0)

    init(glyph: VTCellText, style: VTStyle, width: UInt8, link: Int32, semantic: VTSemantic = .output) {
        (self.glyph, self.style, self.width, self.link, self.semantic) = (glyph, style, width, link, semantic)
    }

    public init(text: String, style: VTStyle, width: UInt8, link: Int32, semantic: VTSemantic = .output) {
        self.init(glyph: VTCellText(text: text), style: style, width: width, link: link, semantic: semantic)
    }

    /// The grapheme drawn here ("" for an empty cell or a wide tail).
    public var text: String {
        get { glyph.text }
        set { glyph = VTCellText(text: newValue) }
    }
    public var isWideTail: Bool { width == 0 }

    /// Equal but for the text and the width.
    func sharesAttributes(with other: VTCell) -> Bool {
        link == other.link && semantic == other.semantic && style == other.style
    }
}

/// A row: its cells and whether it continues on the next row (a soft wrap).
public struct VTRow: Equatable, Sendable {
    public var cells: [VTCell] { didSet { used = cells.count } }
    /// The cells from here on are `VTCell.blank`: most rows are short, and scrolling need not look at the rest. Whoever
    /// writes cells and knows better sets it afterwards (`write`, `clear`).
    private(set) var used: Int
    public var wrapped = false
    /// The row starts a prompt or continues one (OSC 133; libghostty's `semantic_prompt`).
    public var prompt: VTRowPrompt = .none
    init(columns: Int, style: VTStyle = VTStyle()) {
        var blank = VTCell.blank
        blank.style.background = style.background
        cells = Array(repeating: blank, count: columns)
        used = style.background == .default ? 0 : columns
    }
    init(cells: [VTCell], used: Int, wrapped: Bool, prompt: VTRowPrompt) {
        (self.cells, self.used, self.wrapped, self.prompt) = (cells, used, wrapped, prompt)
    }
    /// All but `used`, which only says where to look.
    public static func == (a: VTRow, b: VTRow) -> Bool {
        a.wrapped == b.wrapped && a.prompt == b.prompt && a.cells == b.cells
    }
    /// As a new row of the same length, in the same memory; `blanks` is such a row's cells,
    /// `areDefault` when they are `VTCell.blank`.
    mutating func clear(_ blanks: [VTCell], areDefault: Bool) {
        let count = areDefault ? used : cells.count
        cells.withUnsafeMutableBufferPointer { cells in
            blanks.withUnsafeBufferPointer { _ = cells.update(fromContentsOf: UnsafeBufferPointer(rebasing: $0[..<count])) }
        }
        (used, wrapped, prompt) = (areDefault ? 0 : cells.count, false, .none)
    }
    /// `text` from `start` on, each character in a copy of `cell`.
    mutating func write(_ text: UnsafeBufferPointer<UInt8>, at start: Int, as cell: VTCell) {
        let end = max(used, start + text.count)
        cells.withUnsafeMutableBufferPointer { cells in
            var cell = cell
            for i in 0..<text.count {
                cell.glyph = VTCellText(ascii: text[i])
                cells[start + i] = cell
            }
        }
        used = end
    }
    /// The row's text, wide tails skipped, trailing blanks trimmed.
    public var text: String {
        var out = ""
        for cell in cells where !cell.isWideTail { out += cell.glyph.isEmpty ? " " : cell.text }
        while out.hasSuffix(" ") { out.removeLast() }
        return out
    }
}

/// The terminal's screen (#1047, docs/internals/terminal-engine.md stage 2): a grid of styled cells, the cursor, the
/// scroll region, tab stops and a bounded scrollback. Counts given to it are at least 1 (an explicit `0` moves one,
/// as `VTParameters.count` reads it). Wide characters are never left half on the grid.
public struct VTScreen: Sendable {
    public internal(set) var rows: Int
    public internal(set) var columns: Int
    public internal(set) var grid: [VTRow]
    /// Rows scrolled off the top of the primary screen, oldest first.
    public internal(set) var scrollback: VTScrollback
    /// Most rows kept in the scrollback (a negative value counts as 0).
    public var scrollbackLimit: Int {
        get { scrollback.limit }
        set {
            let before = scrollback.count
            scrollback.setLimit(newValue)
            // The oldest rows dropped by a smaller limit leave the top of the primary screen's rows.
            if !onAlternateScreen { removedRows += before - scrollback.count }
            else { shiftInactiveViewport(removed: before - scrollback.count) }
            normalizeViewport()
        }
    }
    /// With these the limit follows the width: `scrollbackLimit` set by itself lasts until the next resize.
    public var scrollbackLimits: VTScrollbackLimits? {
        didSet {
            guard let limits = scrollbackLimits else { return }
            scrollback.setByteLimit(limits.usedBytes)
            scrollbackLimit = limits.rows(columns: columns)
        }
    }
    /// Rows gone from the top of the shown screen's rows (history then grid) so far: evicted from a full history,
    /// pruned at once with no history, scrolled off the alternate screen, erased with the history (ED 3) or trimmed
    /// by a smaller limit. A row's absolute number, `removedRows` plus its screen row, stays the same while it
    /// lives, so a selection kept in absolute rows follows its text (`VTScreen+Selection`).
    public internal(set) var removedRows = 0
    /// The selection in absolute rows (see `removedRows`); read and set through `selection`.
    var selectionAnchor: VTSelection?
    /// The viewport's top row in absolute rows (see `removedRows`) while it is scrolled back; nil while it follows
    /// the output (`VTScreen+Viewport`).
    var viewportPin: Int?
    public internal(set) var cursorRow = 0
    public internal(set) var cursorColumn = 0
    /// The last column was written with autowrap on: the next character wraps first (DEC's pending wrap).
    public internal(set) var pendingWrap = false
    public internal(set) var style = VTStyle()
    public internal(set) var scrollTop = 0
    public internal(set) var scrollBottom: Int
    /// DECSLRM's left and right margins (0-based, inclusive): the whole width unless DECLRMM (mode 69) is on and
    /// a program set them. Like libghostty, one pair for both screens.
    public internal(set) var leftMargin = 0
    public internal(set) var rightMargin: Int
    /// DECLRMM (mode 69): CSI s with parameters sets the left and right margins.
    public internal(set) var horizontalMarginsEnabled = false
    /// Designated and invoked character sets (one state for both screens, as libghostty carries it over).
    var charset = VTCharsetState()
    public internal(set) var autowrap = true
    public internal(set) var originMode = false
    public internal(set) var insertMode = false
    /// Columns with a tab stop, ascending.
    var tabStops: [Int]
    typealias SavedCursor = (row: Int, column: Int, style: VTStyle, origin: Bool, wrap: Bool, charset: VTCharsetState)
    /// DECSC's cursor (each screen has its own).
    var saved: SavedCursor?
    /// The alternate screen is shown (47, 1047, 1049).
    public internal(set) var onAlternateScreen = false
    /// The screen not shown: its grid, saved cursor, margins and origin mode.
    var inactive: ScreenState

    struct ScreenState: Sendable {
        var grid: [VTRow]
        var saved: SavedCursor?
        var scrollTop: Int
        var scrollBottom: Int
        var originMode: Bool
        var semantic = VTSemantic.output
        var semanticEndsAtEOL = false
        /// The primary screen's viewport top as a screen row while the alternate screen is shown (nil: following
        /// the output).
        var viewportRow: Int?
    }
    /// OSC 8 link of the text being printed, 0: none.
    var link: Int32 = 0
    /// What the text being printed is by the shell integration's marks (the cursor's `semantic_content`).
    var semantic = VTSemantic.output
    /// The command line ends at the end of the line (OSC 133;I): the next line is output again.
    var semanticEndsAtEOL = false
    /// The last printed grapheme and its width, for REP (CSI b).
    var lastPrinted: (glyph: VTCellText, width: Int)?
    /// The grapheme printed last, while more scalars may still join it (even from a later read).
    var cluster: Cluster?
    /// How many clusters no terminal showed before this one may still add (`VTCellText`). Then a mark that would make
    /// another is dropped.
    var clusterQuota = 1 << 16
    /// The cells of a new row as made last (`clearRow`).
    private var blanks: [VTCell] = []

    struct Cluster: Sendable {
        var row: Int
        var column: Int
        var first: Unicode.Scalar
        /// The scalars after the first.
        var more: [Unicode.Scalar] = []
        var glyph: VTCellText
        var width: Int
        /// Where the cursor was left: anything that moved it since ends the cluster.
        var cursorRow: Int
        var cursorColumn: Int
        var pendingWrap: Bool
        var scalars: [Unicode.Scalar] { [first] + more }
        var last: Unicode.Scalar { more.last ?? first }
    }

    public init(rows: Int, columns: Int, scrollbackLimit: Int = 10_000) {
        self.rows = max(1, rows)
        self.columns = max(1, columns)
        scrollback = VTScrollback(limit: scrollbackLimit)
        grid = Array(repeating: VTRow(columns: max(1, columns)), count: max(1, rows))
        scrollBottom = max(1, rows) - 1
        rightMargin = max(1, columns) - 1
        tabStops = Array(stride(from: 8, to: max(1, columns), by: 8))
        inactive = ScreenState(grid: grid, saved: nil, scrollTop: 0, scrollBottom: max(1, rows) - 1, originMode: false)
    }

    // MARK: Reading

    /// The visible screen's text, rows joined by "\n" (as `TerminalSurface.visibleText`).
    public var text: String { grid.map(\.text).joined(separator: "\n") }

    /// The scroll region is the whole screen.
    var fullScreenRegion: Bool { scrollTop == 0 && scrollBottom == rows - 1 && fullWidth }

    /// The left and right margins are the whole width.
    var fullWidth: Bool { leftMargin == 0 && rightMargin == columns - 1 }

    /// The cursor is between the left and right margins.
    var cursorInsideMargins: Bool { cursorColumn >= leftMargin && cursorColumn <= rightMargin }

    // MARK: Printing

    // MARK: Graphemes

    /// Prints one scalar of program output: more of the grapheme printed last when it joins it (VTWidth.extends),
    /// else a new grapheme. The base is written at once and its cell grows, so a cluster split across reads stays
    /// whole.
    mutating func printScalar(_ scalar: Unicode.Scalar) {
        // A variation selector not right after a base of an emoji variation sequence is dropped, not stored (as
        // libghostty does).
        if VTWidth.isVariationSelector(scalar) {
            guard let current = cluster, isCurrent(current), VTWidth.isVariationBase(current.last) else { return }
        }
        // ASCII never joins (`VTWidth.extends`).
        if scalar.value >= 0x7F, var current = cluster, isCurrent(current),
           VTWidth.extends(scalar, cluster: current.scalars) {
            guard let glyph = current.glyph.adding(scalar, quota: &clusterQuota) else { return }
            current.more.append(scalar)
            current.glyph = glyph
            grow(current)
            return
        }
        cluster = nil
        guard !VTWidth.isControl(scalar) else { return }
        let width = VTWidth.width(of: scalar), glyph = VTCellText(scalar)
        guard width > 0, let at = print(glyph, width: width) else {
            // A zero-width character that breaks from the previous grapheme is dropped, as libghostty does.
            if width == 0, !VTWidth.isDroppedAlone(scalar) { appendToPrevious([scalar]) }
            return
        }
        cluster = Cluster(row: at.row, column: at.column, first: scalar, glyph: glyph, width: width,
                          cursorRow: cursorRow, cursorColumn: cursorColumn, pendingWrap: pendingWrap)
    }

    /// Prints a run of ASCII (0x20 to 0x7E) as `printScalar` prints each of its characters, a row at a time.
    mutating func printASCII(_ bytes: UnsafeBufferPointer<UInt8>) {
        guard !insertMode, charset.isPlain else {
            for byte in bytes { printScalar(charset.map(Unicode.Scalar(byte))) }
            return
        }
        guard let last = bytes.last else { return }
        let cell = VTCell(glyph: .empty, style: style, width: 1, link: link, semantic: semantic)
        var at = (row: cursorRow, column: cursorColumn), done = 0
        while done < bytes.count {
            if pendingWrap { softWrap() }
            let limit = cursorColumn > rightMargin ? columns : rightMargin + 1
            let count = min(bytes.count - done, limit - cursorColumn), start = cursorColumn
            grid[cursorRow].write(UnsafeBufferPointer(rebasing: bytes[done..<done + count]), at: start, as: cell)
            repairWide(row: cursorRow, around: start, width: count)
            at = (cursorRow, start + count - 1)
            advance(by: count, limit: limit)
            done += count
        }
        lastPrinted = (VTCellText(ascii: last), 1)
        cluster = Cluster(row: at.row, column: at.column, first: Unicode.Scalar(last), glyph: VTCellText(ascii: last), width: 1,
                          cursorRow: cursorRow, cursorColumn: cursorColumn, pendingWrap: pendingWrap)
    }

    /// Ends the grapheme being printed (any action other than printing).
    mutating func endCluster() { cluster = nil }

    private func isCurrent(_ c: Cluster) -> Bool {
        c.cursorRow == cursorRow && c.cursorColumn == cursorColumn && c.pendingWrap == pendingWrap
            && c.row < rows && c.column < columns && grid[c.row].cells[c.column].glyph == c.glyph
            && grid[c.row].cells[c.column].width == UInt8(c.width)
    }

    /// The cluster's cell after a scalar joined it: the text grows, and a variation selector may change the width.
    private mutating func grow(_ updated: Cluster) {
        var c = updated
        let newWidth = VTWidth.width(of: c.scalars)
        let style = grid[c.row].cells[c.column].style, link = grid[c.row].cells[c.column].link
        if newWidth == 2, c.width == 1, columns > 1 {
            if c.column + 1 < columns {
                // Widen in place: the tail takes the next cell (in insert mode the row moves right first), the cursor
                // moves past it.
                if insertMode {
                    cursorRow = c.row
                    cursorColumn = c.column + 1
                    insertBlanks(1)
                }
                grid[c.row].cells[c.column] = VTCell(glyph: c.glyph, style: style, width: 2, link: link, semantic: semantic)
                grid[c.row].cells[c.column + 1] = VTCell(glyph: .empty, style: style, width: 0, link: link, semantic: semantic)
                repairWide(row: c.row)
                if c.column + 2 >= columns {
                    cursorColumn = columns - 1
                    pendingWrap = autowrap
                } else {
                    cursorColumn = c.column + 2
                }
                c.width = 2
            } else if autowrap {
                // At the last column it no longer fits: it moves to the next row, as a wide character would.
                grid[c.row].cells[c.column] = blankCell()
                cursorRow = c.row
                cursorColumn = c.column
                pendingWrap = true
                // Written again with the cell's own style and link.
                let (currentStyle, currentLink) = (self.style, self.link)
                (self.style, self.link) = (style, link)
                if let at = print(c.glyph, width: 2) {
                    c.row = at.row
                    c.column = at.column
                    c.width = 2
                }
                (self.style, self.link) = (currentStyle, currentLink)
            } else {
                grid[c.row].cells[c.column].glyph = c.glyph // no room and no wrap: stays one column
            }
        } else if newWidth == 1, c.width == 2 {
            grid[c.row].cells[c.column] = VTCell(glyph: c.glyph, style: style, width: 1, link: link, semantic: semantic)
            if c.column + 1 < columns { grid[c.row].cells[c.column + 1] = blankCell() }
            if pendingWrap, c.column + 1 == columns - 1 {
                pendingWrap = false
                cursorColumn = c.column + 1
            } else if !pendingWrap, cursorColumn == c.column + 2 {
                cursorColumn = c.column + 1
            }
            c.width = 1
        } else {
            grid[c.row].cells[c.column].glyph = c.glyph
        }
        lastPrinted = (c.glyph, newWidth)
        c.cursorRow = cursorRow
        c.cursorColumn = cursorColumn
        c.pendingWrap = pendingWrap
        cluster = c
    }

    // MARK: Printing

    /// Prints a grapheme of `width` columns (1 or 2) at the cursor; width 0 joins the previous cell's grapheme.
    /// Returns where it was written (nil: dropped, or joined to the previous cell).
    @discardableResult
    mutating func print(_ grapheme: String, width: Int) -> (row: Int, column: Int)? {
        print(VTCellText(text: grapheme), width: width)
    }

    @discardableResult
    private mutating func print(_ grapheme: VTCellText, width: Int) -> (row: Int, column: Int)? {
        cluster = nil
        guard width > 0 else {
            appendToPrevious(grapheme.scalars)
            return nil
        }
        // A one-column screen has no room for a wide character: it takes the one column.
        let width = columns == 1 ? 1 : min(width, 2)
        if pendingWrap {
            softWrap()
        }
        // Text stops at the right margin, or at the edge once the cursor is past the margin.
        let rightLimit = cursorColumn > rightMargin ? columns : rightMargin + 1
        // Margins one column apart leave no room for a wide character: an empty cell takes its place.
        if width == 2, columns > 1, rightLimit - leftMargin <= 1 {
            let at = (row: cursorRow, column: cursorColumn)
            grid[cursorRow].cells[cursorColumn] = blankCell()
            repairWide(row: cursorRow, around: cursorColumn)
            lastPrinted = (grapheme, width)
            advance(by: 1, limit: rightLimit)
            return at
        }
        // A wide character that does not fit before the limit wraps first; without autowrap it is dropped.
        if width == 2, cursorColumn == rightLimit - 1, columns > 1 {
            guard autowrap else { return nil }
            // The last column is left blank, as in xterm.
            grid[cursorRow].cells[cursorColumn] = blankCell()
            repairWide(row: cursorRow, around: cursorColumn)
            softWrap()
        }
        let at = (row: cursorRow, column: cursorColumn)
        if insertMode { insertBlanks(width) }
        grid[cursorRow].cells[cursorColumn] = VTCell(glyph: grapheme, style: style, width: UInt8(width), link: link, semantic: semantic)
        if width == 2, cursorColumn + 1 < columns {
            grid[cursorRow].cells[cursorColumn + 1] = VTCell(glyph: .empty, style: style, width: 0, link: link, semantic: semantic)
        }
        repairWide(row: cursorRow, around: cursorColumn, width: width)
        lastPrinted = (grapheme, width)
        advance(by: width, limit: rightLimit)
        return at
    }

    /// The cursor after a printed character: the next column, or the last before `limit` with a pending wrap.
    private mutating func advance(by width: Int, limit: Int) {
        if cursorColumn + width >= limit {
            cursorColumn = limit - 1
            // Pending wrap is only set while autowrap is on; without it the last column is written again.
            pendingWrap = autowrap
        } else {
            cursorColumn += width
        }
    }

    /// REP: the last printed grapheme `count` more times (stops early once a full screen has been written).
    mutating func repeatLast(_ count: Int) {
        guard let last = lastPrinted else { return }
        let limit = rows * columns
        for _ in 0..<min(max(count, 1), limit) { print(last.glyph, width: last.width) }
    }

    private mutating func softWrap() {
        // Only a row filled to the edge continues on the next (not one wrapped at a right margin).
        if cursorColumn == columns - 1 { grid[cursorRow].wrapped = true }
        // A wrap keeps the semantic state (libghostty's printWrap), even a command line that ends at the end of line.
        let (kept, endsAtEOL) = (semantic, semanticEndsAtEOL)
        newLine()
        cursorColumn = leftMargin
        (semantic, semanticEndsAtEOL) = (kept, endsAtEOL)
        if kept == .prompt { grid[cursorRow].prompt = .continuation }
    }

    private mutating func appendToPrevious(_ marks: [Unicode.Scalar]) {
        // Without autowrap the cursor stays on the last column (or the right margin) once it wrote there.
        let last = cursorColumn > rightMargin ? columns - 1 : rightMargin
        let stayed = pendingWrap
            || (!autowrap && cursorColumn == last && !grid[cursorRow].cells[cursorColumn].glyph.isEmpty)
        var column = stayed ? cursorColumn : cursorColumn - 1
        // At the row's start, or after an empty cell, it has nothing to join and is dropped, as libghostty does.
        guard column >= 0 else { return }
        if grid[cursorRow].cells[column].isWideTail, column > 0 { column -= 1 }
        var glyph = grid[cursorRow].cells[column].glyph
        // Bounded like a cluster: marks past `VTWidth.maxScalars` are dropped.
        guard !glyph.isEmpty, glyph.scalars.count < VTWidth.maxScalars else { return }
        for mark in marks { glyph = glyph.adding(mark, quota: &clusterQuota) ?? glyph }
        grid[cursorRow].cells[column].glyph = glyph
    }

    /// Blanks half of a wide character left by an edit: a tail without its head, or a head without its tail.
    private mutating func repairWide(row: Int) { repairWide(row: row, in: 0..<columns) }

    /// After `width` cells were written at `column` of a whole row: only the cells beside them can have lost a half.
    /// Every printed character comes here, so the rest of the row is not looked at.
    /// Printing no longer mends the rest: every other edit of cells has to leave its rows whole (`repairWide(row:)`).
    private mutating func repairWide(row: Int, around column: Int, width: Int = 1) {
        repairWide(row: row, in: max(column - 1, 0)..<min(column + width + 1, columns))
    }

    private mutating func repairWide(row: Int, in range: Range<Int>) {
        for column in range {
            let width = grid[row].cells[column].width
            if width == 0, column == 0 || grid[row].cells[column - 1].width != 2 {
                grid[row].cells[column] = blankCell()
            } else if width == 2, columns > 1, column + 1 == columns || grid[row].cells[column + 1].width != 0 {
                grid[row].cells[column] = blankCell()
            }
        }
    }

    /// Blanks both halves of a wide character whose tail is at `column` on the cursor's row.
    private mutating func breakWide(at column: Int) { breakWide(row: cursorRow, at: column) }

    private mutating func breakWide(row: Int, at column: Int) {
        guard grid[row].cells[column].isWideTail else { return }
        grid[row].cells[column] = blankCell()
        if column > 0 { grid[row].cells[column - 1] = blankCell() }
    }

    func blankCell() -> VTCell {
        var cell = VTCell.blank
        cell.style.background = style.background // erase with the current background (BCE)
        return cell
    }

    // MARK: Lines and scrolling

    /// LF / IND: down a row, scrolling the region at its bottom.
    mutating func newLine() {
        cluster = nil
        pendingWrap = false
        if cursorRow == scrollBottom {
            // Outside the left and right margins nothing scrolls and the cursor stays.
            if cursorInsideMargins { scrollUp(1, index: true) }
        } else if cursorRow < rows - 1 {
            cursorRow += 1
        }
        // libghostty's index: a prompt or command line goes on to the new row, unless it ended at the end of the line.
        if semantic != .output {
            if semanticEndsAtEOL {
                semantic = .output
                semanticEndsAtEOL = false
            } else {
                grid[cursorRow].prompt = .continuation
            }
        }
    }

    /// RI: up a row, scrolling the region down at its top.
    mutating func reverseIndex() {
        cluster = nil
        pendingWrap = false
        if cursorRow == scrollTop {
            if cursorInsideMargins { scrollDown(1) }
        } else if cursorRow > 0 {
            cursorRow -= 1
        }
    }

    /// SU and scrolling at the bottom of the region (`index`: a line feed, IND). Rows go to the scrollback only when
    /// the region is the whole screen (a status line kept by a region must not fill it).
    ///
    /// The selection follows its rows as libghostty's tracked pins do: rows that enter the history keep their
    /// screen row; a row evicted from a full history, pruned with no history or scrolled off the whole alternate
    /// screen counts in `removedRows`; a line feed in a smaller region moves the selected rows of the region up with
    /// their text (`cursorScrollRegionUp`), while SU there leaves them (libghostty's `deleteLines` path).
    mutating func scrollUp(_ count: Int, index: Bool = false) {
        cluster = nil
        let n = min(max(count, 1), scrollBottom - scrollTop + 1)
        guard fullWidth else {
            shiftColumns(from: scrollTop, through: scrollBottom, by: n)
            return
        }
        // With a limit of 0 the scrollback keeps nothing but counts the row as pruned.
        let keep = fullScreenRegion && !onAlternateScreen
        let pruned = scrollback.pruned
        for _ in 0..<n {
            // The history packs a copy; the row's memory becomes the new row.
            var row = grid.remove(at: scrollTop)
            if keep { scrollback.append(row) }
            clearRow(&row)
            grid.insert(row, at: scrollBottom)
        }
        if keep {
            removedRows += scrollback.pruned - pruned
        } else if fullScreenRegion {
            removedRows += n
        } else if index {
            moveSelection(rows: scrollTop...scrollBottom, by: -n)
        }
    }

    /// SD and scrolling at the top of the region.
    mutating func scrollDown(_ count: Int) {
        cluster = nil
        let n = min(max(count, 1), scrollBottom - scrollTop + 1)
        guard fullWidth else {
            shiftColumns(from: scrollTop, through: scrollBottom, by: -n)
            return
        }
        for _ in 0..<n {
            var row = grid.remove(at: scrollBottom)
            clearRow(&row)
            grid.insert(row, at: scrollTop)
        }
    }

    /// Scrolling between the left and right margins: rows `top...bottom` move up by `n` (down when negative),
    /// only the columns between the margins, blanks where they came from.
    private mutating func shiftColumns(from top: Int, through bottom: Int, by n: Int) {
        let span = leftMargin...rightMargin
        // Wide characters cut by a margin are blanked first, so no half moves.
        for row in top...bottom {
            breakWide(row: row, at: leftMargin)
            if rightMargin + 1 < columns { breakWide(row: row, at: rightMargin + 1) }
        }
        let rowsInOrder = n > 0 ? Array(top...bottom) : Array((top...bottom).reversed())
        for row in rowsInOrder {
            let source = row + n
            if source >= top, source <= bottom {
                grid[row].cells.replaceSubrange(span, with: grid[source].cells[span])
            } else {
                for column in span { grid[row].cells[column] = blankCell() }
            }
            repairWide(row: row)
        }
    }

    /// Makes `row`, taken off the grid, a new one: scrolling needs no memory of its own.
    private mutating func clearRow(_ row: inout VTRow) {
        if blanks.count != columns || blanks[0].style.background != style.background {
            blanks = Array(repeating: blankCell(), count: columns)
        }
        row.clear(blanks, areDefault: style.background == .default)
    }

    // MARK: Cursor

    /// CUP / HVP (0-based; relative to the region in origin mode).
    mutating func moveTo(row: Int, column: Int) {
        cluster = nil
        pendingWrap = false
        let top = originMode ? scrollTop : 0, bottom = originMode ? scrollBottom : rows - 1
        // Clamped before adding, so no count can overflow.
        cursorRow = top + min(max(row, 0), bottom - top)
        let left = originMode ? leftMargin : 0, right = originMode ? rightMargin : columns - 1
        cursorColumn = left + min(max(column, 0), right - left)
    }

    /// CUU: stops at the top margin when the cursor is at or below it, else at the first row.
    mutating func cursorUp(_ count: Int) {
        cluster = nil
        pendingWrap = false
        let top = cursorRow >= scrollTop ? scrollTop : 0
        cursorRow = max(cursorRow - min(max(count, 1), rows), top)
    }

    /// CUD: stops at the bottom margin when the cursor is at or above it, else at the last row.
    mutating func cursorDown(_ count: Int) {
        cluster = nil
        pendingWrap = false
        let bottom = cursorRow <= scrollBottom ? scrollBottom : rows - 1
        cursorRow = min(cursorRow + min(max(count, 1), rows), bottom)
    }

    /// CUF
    mutating func cursorForward(_ count: Int) {
        cluster = nil
        pendingWrap = false
        let right = cursorColumn <= rightMargin ? rightMargin : columns - 1
        cursorColumn = max(min(cursorColumn + min(max(count, 1), columns), right), cursorColumn)
    }

    /// CUB
    mutating func cursorBackward(_ count: Int) {
        cluster = nil
        pendingWrap = false
        let left = cursorColumn < leftMargin ? 0 : leftMargin
        cursorColumn = min(max(cursorColumn - min(max(count, 1), columns), left), cursorColumn)
    }

    /// CR: to the left margin (when the cursor is at or right of it, or in origin mode), else the first column.
    mutating func carriageReturn() {
        cluster = nil
        pendingWrap = false
        cursorColumn = originMode || cursorColumn >= leftMargin ? leftMargin : 0
    }

    /// BS: one column left; a pending wrap is cleared too (the cursor leaves the last column).
    mutating func backspace() {
        cluster = nil
        pendingWrap = false
        let left = cursorColumn < leftMargin ? 0 : leftMargin
        if cursorColumn > left { cursorColumn -= 1 }
    }

    /// HT / CHT: to the next tab stop, or the last column.
    mutating func tab(_ count: Int = 1) {
        cluster = nil
        pendingWrap = false
        for _ in 0..<max(count, 1) {
            // Up to the right margin; past it the cursor stays.
            guard cursorColumn < rightMargin else { break }
            cursorColumn = min(tabStops.first { $0 > cursorColumn } ?? rightMargin, rightMargin)
        }
    }

    /// CBT: to the previous tab stop, or the first column.
    mutating func backTab(_ count: Int = 1) {
        cluster = nil
        pendingWrap = false
        for _ in 0..<max(count, 1) {
            let left = originMode ? leftMargin : 0
            guard cursorColumn > left else { break }
            cursorColumn = max(tabStops.last { $0 < cursorColumn } ?? left, left)
        }
    }

    /// HTS
    mutating func setTabStop() {
        guard !tabStops.contains(cursorColumn) else { return }
        tabStops.append(cursorColumn)
        tabStops.sort()
    }

    /// TBC: 0 the stop at the cursor, 3 all of them.
    mutating func clearTabStops(all: Bool) {
        if all { tabStops.removeAll() } else { tabStops.removeAll { $0 == cursorColumn } }
    }

    // MARK: Erasing and editing

    /// ED: 0 below, 1 above, 2 all, 3 the scrollback.
    mutating func eraseDisplay(_ mode: Int) {
        cluster = nil
        switch mode {
        case 0:
            eraseLine(0)
            for row in (cursorRow + 1)..<rows { grid[row] = VTRow(columns: columns, style: style) }
        case 1:
            eraseLine(1)
            for row in 0..<cursorRow { grid[row] = VTRow(columns: columns, style: style) }
        case 2:
            pendingWrap = false
            for row in 0..<rows { grid[row] = VTRow(columns: columns, style: style) }
        case 3:
            // The history's rows leave the top of the primary screen's rows (the alternate screen has none).
            if !onAlternateScreen { removedRows += scrollback.count }
            scrollback.removeAll()
            // The primary screen, kept while the alternate one is shown, follows the output again: no history.
            if onAlternateScreen { inactive.viewportRow = nil }
            normalizeViewport()
        default: break
        }
    }

    /// EL: 0 right of the cursor, 1 left, 2 all.
    mutating func eraseLine(_ mode: Int) {
        cluster = nil
        let range: Range<Int>
        switch mode {
        case 0: range = cursorColumn..<columns
        case 1: range = 0..<(cursorColumn + 1)
        case 2: range = 0..<columns
        default: return
        }
        pendingWrap = false
        for column in range { grid[cursorRow].cells[column] = blankCell() }
        if mode != 1 { grid[cursorRow].wrapped = false }
        repairWide(row: cursorRow)
    }

    /// ECH: `count` cells from the cursor blanked.
    mutating func eraseCharacters(_ count: Int) {
        cluster = nil
        pendingWrap = false
        let end = cursorColumn + min(max(count, 1), columns - cursorColumn)
        for column in cursorColumn..<end { grid[cursorRow].cells[column] = blankCell() }
        repairWide(row: cursorRow)
    }

    /// ICH: blanks inserted at the cursor, the rest of the row moved right (what passes the edge is lost).
    mutating func insertBlanks(_ count: Int) {
        cluster = nil
        pendingWrap = false
        // A pending wrap is cleared even outside the margins, as in xterm; the row keeps its soft wrap.
        guard cursorInsideMargins else { return }
        // The row from the cursor to the right margin moves; what passes the margin is lost.
        let end = rightMargin + 1, n = min(max(count, 1), end - cursorColumn)
        if end < columns { breakWide(at: end) }
        var cells = Array(grid[cursorRow].cells[cursorColumn..<end])
        cells.insert(contentsOf: Array(repeating: blankCell(), count: n), at: 0)
        cells.removeLast(n)
        grid[cursorRow].cells.replaceSubrange(cursorColumn..<end, with: cells)
        repairWide(row: cursorRow)
    }

    /// DCH: cells at the cursor removed, the rest of the row moved left, blanks at the end.
    mutating func deleteCharacters(_ count: Int) {
        // Outside the margins nothing changes, not even a pending wrap (libghostty's deleteChars).
        guard cursorInsideMargins else { return }
        cluster = nil
        pendingWrap = false
        let end = rightMargin + 1, n = min(max(count, 1), end - cursorColumn)
        // A wide character cut by either end of the deleted range (or the margin) is blanked first, so halves of
        // two characters cannot meet and look whole.
        breakWide(at: cursorColumn)
        if cursorColumn + n < columns { breakWide(at: cursorColumn + n) }
        if end < columns { breakWide(at: end) }
        var cells = Array(grid[cursorRow].cells[cursorColumn..<end])
        cells.removeSubrange(0..<n)
        cells.append(contentsOf: Array(repeating: blankCell(), count: n))
        grid[cursorRow].cells.replaceSubrange(cursorColumn..<end, with: cells)
        grid[cursorRow].wrapped = false
        repairWide(row: cursorRow)
    }

    /// IL: only inside the scroll region.
    mutating func insertLines(_ count: Int) {
        guard cursorRow >= scrollTop, cursorRow <= scrollBottom, cursorInsideMargins else { return }
        let n = min(max(count, 1), scrollBottom - cursorRow + 1)
        if fullWidth {
            for _ in 0..<n {
                grid.remove(at: scrollBottom)
                grid.insert(VTRow(columns: columns, style: style), at: cursorRow)
            }
        } else {
            shiftColumns(from: cursorRow, through: scrollBottom, by: -n)
        }
        cursorColumn = leftMargin
        pendingWrap = false
    }

    /// DL: only inside the scroll region.
    mutating func deleteLines(_ count: Int) {
        guard cursorRow >= scrollTop, cursorRow <= scrollBottom, cursorInsideMargins else { return }
        let n = min(max(count, 1), scrollBottom - cursorRow + 1)
        if fullWidth {
            for _ in 0..<n {
                grid.remove(at: cursorRow)
                grid.insert(VTRow(columns: columns, style: style), at: scrollBottom)
            }
        } else {
            shiftColumns(from: cursorRow, through: scrollBottom, by: n)
        }
        cursorColumn = leftMargin
        pendingWrap = false
    }

    /// DECSTBM (1-based, inclusive; 0 or omitted bottom: the last row); the cursor goes home.
    mutating func setScrollRegion(top: Int, bottom: Int) {
        let t = max(top, 1) - 1, b = min(bottom <= 0 ? rows : bottom, rows) - 1
        guard t < b else { return }
        scrollTop = t
        scrollBottom = b
        moveTo(row: 0, column: 0)
    }

    /// DECSLRM (1-based, inclusive; 0 or omitted right: the last column), only while DECLRMM is on; the cursor
    /// goes home.
    mutating func setHorizontalMargins(left: Int, right: Int) {
        guard horizontalMarginsEnabled else { return }
        let l = max(left, 1) - 1, r = min(right <= 0 ? columns : right, columns) - 1
        guard l < r else { return }
        leftMargin = l
        rightMargin = r
        moveTo(row: 0, column: 0)
    }

    /// DECLRMM: switching it off gives back the whole width.
    mutating func setHorizontalMarginsEnabled(_ on: Bool) {
        horizontalMarginsEnabled = on
        if !on { resetHorizontalMargins() }
    }

    mutating func resetHorizontalMargins() {
        leftMargin = 0
        rightMargin = columns - 1
    }

    // MARK: Screens

    /// Shows the alternate or the primary screen. Each keeps its grid, saved cursor, margins and origin mode; the
    /// cursor position and style carry over (as in xterm). The alternate screen never feeds the scrollback.
    mutating func switchScreen(alternate: Bool) {
        guard alternate != onAlternateScreen else { return }
        cluster = nil
        // Each switch clears the selection of the screen shown next, as libghostty's `switchScreen` does.
        selectionAnchor = nil
        // Each screen keeps its viewport, as each of libghostty's screens has its own: the primary screen's is kept
        // as a screen row while the alternate screen (which has no history to scroll) is shown.
        let primaryViewport = alternate ? viewportPin.map { max($0 - removedRows, 0) } : inactive.viewportRow
        let shown = ScreenState(grid: grid, saved: saved, scrollTop: scrollTop, scrollBottom: scrollBottom,
                                originMode: originMode, semantic: semantic, semanticEndsAtEOL: semanticEndsAtEOL,
                                viewportRow: alternate ? primaryViewport : nil)
        grid = inactive.grid
        saved = inactive.saved
        scrollTop = inactive.scrollTop
        scrollBottom = inactive.scrollBottom
        originMode = inactive.originMode
        // Each screen has a cursor of its own in libghostty, and with it the semantic state.
        (semantic, semanticEndsAtEOL) = (inactive.semantic, inactive.semanticEndsAtEOL)
        inactive = shown
        onAlternateScreen = alternate
        viewportPin = alternate ? nil : primaryViewport.map { removedRows + $0 }
        normalizeViewport()
        pendingWrap = false
        // In origin mode the cursor must stay inside the screen's own region.
        if originMode { cursorRow = min(max(cursorRow, scrollTop), scrollBottom) }
    }

    /// The primary screen's viewport kept while the alternate screen is shown, after `removed` of its oldest history
    /// rows went: it keeps its row, stays at the top when that row went, and follows the output when no history row
    /// is left above the grid.
    mutating func shiftInactiveViewport(removed: Int) {
        guard removed > 0, let row = inactive.viewportRow else { return }
        let shifted = max(row - removed, 0)
        inactive.viewportRow = shifted < scrollback.count ? shifted : nil
    }

    /// Blanks the shown screen (1047 leaving, 1049 entering), with the current background.
    mutating func clearShownScreen() {
        cluster = nil
        for row in 0..<rows { grid[row] = VTRow(columns: columns, style: style) }
    }

    // MARK: Modes and saved state

    /// DECSC
    mutating func saveCursor() {
        saved = (cursorRow, cursorColumn, style, originMode, pendingWrap, charset)
    }

    /// DECRC: without a saved cursor, home with the default style. The pending wrap comes back only on the same
    /// column (the size may have changed since).
    mutating func restoreCursor() {
        cluster = nil
        guard let saved else {
            originMode = false
            moveTo(row: 0, column: 0)
            style = VTStyle()
            charset = VTCharsetState()
            return
        }
        cursorRow = min(saved.row, rows - 1)
        cursorColumn = min(saved.column, columns - 1)
        style = saved.style
        charset = saved.charset
        originMode = saved.origin
        // In origin mode the cursor stays inside the region, which may have moved since.
        if originMode { cursorRow = min(max(cursorRow, scrollTop), scrollBottom) }
        pendingWrap = saved.wrap && autowrap && cursorColumn == saved.column && cursorColumn == columns - 1
    }

    /// DECOM: the cursor goes home (the region's top in origin mode).
    mutating func setOrigin(_ on: Bool) { originMode = on; moveTo(row: 0, column: 0) }
    /// DECAWM: switching it off clears a pending wrap.
    mutating func setAutowrap(_ on: Bool) { autowrap = on; if !on { pendingWrap = false } }
    /// IRM
    mutating func setInsert(_ on: Bool) { insertMode = on }
    mutating func setStyle(_ newStyle: VTStyle) { style = newStyle }
}
