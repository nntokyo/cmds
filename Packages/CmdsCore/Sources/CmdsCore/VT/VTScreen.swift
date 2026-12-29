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
    // The glyph first and the width at byte 33: `VTPackedRow` compares the bytes but for these two.
    var glyph: VTCellText
    public var style: VTStyle
    /// OSC 8 link id, 0: none.
    public var link: Int32
    /// What the shell integration said this cell is (OSC 133; libghostty's `semantic_content`).
    public var semantic: VTSemantic
    public var width: UInt8
    /// Written while the program protected its text (DECSCA, SPA): some erasing leaves it.
    var isProtected = false
    /// No bytes between two cells that are nobody's: equal rows of blanks are then equal bytes.
    private var unused: UInt8 = 0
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

    /// Nothing is in it that a reflow keeps at the end of a line (`Cell.isEmpty`).
    var isUnused: Bool { glyph.isEmpty && width == 1 && style.background == .default }

    /// Equal but for the text and the width.
    func sharesAttributes(with other: VTCell) -> Bool {
        link == other.link && semantic == other.semantic && isProtected == other.isProtected && style == other.style
    }
}

/// A row: its cells and whether it continues on the next row (a soft wrap).
public struct VTRow: Equatable, Sendable {
    public var cells: [VTCell] { didSet { (used, isPlain) = (cells.count, false) } }
    /// The cells from here on are `VTCell.blank`: most rows are short, and scrolling need not look at the rest. Whoever
    /// writes cells and knows better sets it afterwards (`write`, `clear`).
    private(set) var used: Int
    /// The cells before `used` are known to share their attributes and to hold one byte in one column each: the row was made
    /// or cleared and then only written to in ASCII and in one style, as most output is. The history then need not look at
    /// them (`VTPackedRow`). Not kept for other text: comparing each cell as it is written cost as much as it saved.
    private(set) var isPlain = false
    public var wrapped = false
    /// The last cell is empty because the wide character that begins the next row had no room in it (a spacer head).
    var hasEdge = false
    /// It goes on from the row before (`wrap_continuation`); most of what ends one row's `wrapped` ends the next one's.
    var continues = false
    /// The row starts a prompt or continues one (OSC 133; libghostty's `semantic_prompt`).
    public var prompt: VTRowPrompt = .none
    init(columns: Int, style: VTStyle = VTStyle()) {
        var blank = VTCell.blank
        blank.style.background = style.background
        cells = Array(repeating: blank, count: columns)
        used = style.background == .default ? 0 : columns
        isPlain = true // Also with a background: all cells are the same.
    }
    init(cells: [VTCell], used: Int, wrapped: Bool, hasEdge: Bool, continues: Bool, prompt: VTRowPrompt) {
        (self.cells, self.used, self.wrapped, self.hasEdge) = (cells, used, wrapped, hasEdge)
        (self.continues, self.prompt) = (continues, prompt)
    }
    /// All but `used` and `isPlain`, which only say where to look, and `continues`, which only a resize reads.
    public static func == (a: VTRow, b: VTRow) -> Bool {
        a.wrapped == b.wrapped && a.hasEdge == b.hasEdge && a.prompt == b.prompt && a.cells == b.cells
    }
    /// As a new row of the same length, in the same memory; `blanks` is such a row's cells,
    /// `areDefault` when they are `VTCell.blank`.
    mutating func clear(_ blanks: [VTCell], areDefault: Bool) {
        let count = areDefault ? used : cells.count
        cells.withUnsafeMutableBufferPointer { cells in
            blanks.withUnsafeBufferPointer { _ = cells.update(fromContentsOf: UnsafeBufferPointer(rebasing: $0[..<count])) }
        }
        (used, wrapped, hasEdge) = (areDefault ? 0 : cells.count, false, false)
        isPlain = true // Also with a background: all cells are the same.
        (continues, prompt) = (false, .none)
    }
    /// One cell, without giving up what is known of the cells after it.
    mutating func write(_ cell: VTCell, at column: Int) {
        let end = max(used, column + 1)
        cells[column] = cell
        used = end
    }
    /// `text` from `start` on, each character in a copy of `cell`.
    mutating func write(_ text: UnsafeBufferPointer<UInt8>, at start: Int, as cell: VTCell) {
        let end = max(used, start + text.count)
        // A row without any text yet takes the attributes of this one, but for the blanks left before it.
        let staysPlain = isPlain && cell.width == 1 && (start <= used || cell.sharesAttributes(with: .blank))
            && (used == 0 || cell.sharesAttributes(with: cells[0]))
        cells.withUnsafeMutableBufferPointer { cells in
            var cell = cell
            for i in 0..<text.count {
                cell.glyph = VTCellText(ascii: text[i])
                cells[start + i] = cell
            }
        }
        (used, isPlain) = (end, staysPlain)
    }
    /// The same for characters of two columns and three bytes: each in a copy of `head` with an empty tail after it.
    mutating func writeWide(_ text: UnsafeBufferPointer<UInt8>, at start: Int, as head: VTCell) {
        let count = text.count / 3, end = max(used, start + count * 2)
        cells.withUnsafeMutableBufferPointer { cells in
            var head = head, tail = head
            tail.width = 0
            for i in 0..<count {
                head.glyph = VTCellText(VTWidth.scalar(text, at: i))
                cells[start + i * 2] = head
                cells[start + i * 2 + 1] = tail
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
/// scroll region, tab stops and a bounded scrollback. Counts given to it are at least 1:
/// `VTTerminal` leaves out what an explicit 0 makes nothing of. Wide characters are never left half on the grid.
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
            else { shiftInactiveRows(removed: before - scrollback.count) }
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
    /// The images on the shown screen (`VTScreen+Images`).
    var images = VTImageStore()
    /// At this many placements those that have left the history are looked for and dropped.
    var placementsToCheck = 64
    /// A cell in pixels; 0: not known.
    var cellSize = (width: 0, height: 0)
    /// The viewport's top row in absolute rows (see `removedRows`) while it is scrolled back; nil while it follows
    /// the output (`VTScreen+Viewport`).
    var viewportPin: Int?
    public internal(set) var cursorRow = 0
    public internal(set) var cursorColumn = 0
    /// The last column was written: with autowrap the next character wraps first (DEC's pending wrap).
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
    /// Mode 2027: characters that belong together share a cell; else only those without a width go to the one before.
    var joinsClusters = true
    /// DECSASD: text is for a status line, which this terminal has not: it goes nowhere.
    var writesStatusLine = false
    /// Modes 45 and 1045: BS and CUB go on at the end of the row above (`cursorBackward`).
    public internal(set) var reverseWrap = false
    public internal(set) var extendedReverseWrap = false
    public internal(set) var originMode = false
    public internal(set) var insertMode = false
    /// Columns with a tab stop, ascending.
    var tabStops: [Int]
    typealias SavedCursor = (row: Int, column: Int, style: VTStyle, origin: Bool, wrap: Bool, charset: VTCharsetState,
                              protects: Bool)
    /// DECSC's cursor (each screen has its own).
    var saved: SavedCursor?
    /// The alternate screen is shown (47, 1047, 1049).
    public internal(set) var onAlternateScreen = false
    /// The screen not shown: its grid and saved cursor. Margins and origin mode are the terminal's, as in libghostty.
    var inactive: ScreenState

    struct ScreenState: Sendable {
        var grid: [VTRow]
        var saved: SavedCursor?
        /// Where its cursor was when it was left.
        var cursor: Cursor = (0, 0, false)
        /// See `VTScreen.widest`; 0 until the screen is first shown.
        var widest = 0
        /// The cursor's when the screen was left: 1049 clears the alternate screen with it.
        var style = VTStyle()
        var semantic = VTSemantic.output
        var semanticEndsAtEOL = false
        var erasesAroundProtected = false
        /// The primary screen's viewport top as a screen row while the alternate screen is shown (nil: following
        /// the output).
        var viewportRow: Int?
        /// Its images, in rows of this screen.
        var images = VTImageStore()
    }
    /// OSC 8 link of the text being printed, 0: none.
    var link: Int32 = 0
    /// What the text being printed is by the shell integration's marks (the cursor's `semantic_content`).
    var semantic = VTSemantic.output
    /// The text being printed is protected (DECSCA, SPA).
    private(set) var protects = false
    /// The last to protect text was SPA: then ED, EL and ECH leave protected cells too, as DECSED and DECSEL do; also after EPA.
    private(set) var erasesAroundProtected = false
    /// The most columns the shown screen has had since its rows were made anew: up to there a resize that does not reflow
    /// keeps the wrap marks.
    var widest = 0
    /// What the shell draws anew after a resize (OSC 133;A;redraw=…).
    var shellRedrawsPrompt = PromptRedraw.all
    /// How the shell takes clicks in its command line (OSC 133;A;click_events=…, cl=…).
    var promptClicks = PromptClicks.none
    /// The command line ends at the end of the line (OSC 133;I): the next line is output again.
    var semanticEndsAtEOL = false
    /// The character printed last in a cell of its own, for REP (CSI b).
    var lastPrinted: Unicode.Scalar?
    /// How many clusters no terminal showed before this one may still add (`VTCellText`). Then a mark that would make
    /// another is dropped.
    var clusterQuota = 1 << 16
    /// How far the cluster looked at last goes, so that a long one is not read anew for every scalar.
    private var lastCluster = ClusterEnd(glyph: .empty, last: " ", count: 0)

    private struct ClusterEnd: Sendable {
        var glyph: VTCellText
        var last: Unicode.Scalar
        var count: Int
        var breaks = VTGraphemeBreak()

        /// Of a cell's text; nil when it has none.
        init?(_ glyph: VTCellText) {
            let scalars = glyph.scalars
            guard let first = scalars.first else { return nil }
            self.init(glyph: glyph, last: first, count: scalars.count)
            for scalar in scalars.dropFirst() {
                _ = breaks.isBreak(last, scalar)
                last = scalar
            }
        }

        init(glyph: VTCellText, last: Unicode.Scalar, count: Int) {
            (self.glyph, self.last, self.count) = (glyph, last, count)
        }
    }
    /// The cells of a new row as made last (`makeBlanks`).
    private var blanks: [VTCell] = []

    public init(rows: Int, columns: Int, scrollbackLimit: Int = 10_000) {
        self.rows = max(1, rows)
        self.columns = max(1, columns)
        scrollback = VTScrollback(limit: scrollbackLimit)
        grid = Array(repeating: VTRow(columns: max(1, columns)), count: max(1, rows))
        scrollBottom = max(1, rows) - 1
        rightMargin = max(1, columns) - 1
        tabStops = Array(stride(from: 8, to: max(1, columns), by: 8))
        inactive = ScreenState(grid: grid, saved: nil)
    }

    // MARK: Reading

    /// The visible screen's text, rows joined by "\n" (as `TerminalSurface.visibleText`).
    public var text: String { grid.map(\.text).joined(separator: "\n") }

    /// The left and right margins are the whole width.
    var fullWidth: Bool { leftMargin == 0 && rightMargin == columns - 1 }

    /// The cursor is between the left and right margins.
    var cursorInsideMargins: Bool { cursorColumn >= leftMargin && cursorColumn <= rightMargin }

    // MARK: Printing

    /// Prints one scalar of program output: more of the character in the cell before the cursor when it joins it, else
    /// in a cell of its own. As in libghostty the cell decides, whatever came between (`Terminal.print`).
    mutating func printScalar(_ scalar: Unicode.Scalar) {
        guard !VTWidth.isControl(scalar), !writesStatusLine else { return }
        let mapped = charset.map(scalar)
        if joinsClusters, scalar.value > 0xFF, cursorColumn > 0, join(scalar) { return }
        let width = VTWidth.width(of: scalar)
        guard width > 0 else {
            if !joinsClusters { attach(scalar) }
            return
        }
        lastPrinted = scalar
        print(VTCellText(mapped), width: width)
    }

    /// The column after the last that text goes to: past the right margin, or the edge once the cursor is past it.
    private var rightLimit: Int { cursorColumn > rightMargin ? columns : rightMargin + 1 }

    /// Adds `scalar` to the character before the cursor, whose width may change with it. False: it starts a new one.
    private mutating func join(_ scalar: Unicode.Scalar) -> Bool {
        let limit = rightLimit
        // The character is under the cursor when a wrap is pending; without autowrap on the last column, when it is not
        // empty there.
        let isUnder = autowrap ? pendingWrap : cursorColumn == limit - 1 && !grid[cursorRow].cells[cursorColumn].glyph.isEmpty
        var column = cursorColumn - (isUnder ? 0 : 1)
        if column > 0, grid[cursorRow].cells[column].isWideTail { column -= 1 }
        let cell = grid[cursorRow].cells[column]
        guard !cell.glyph.isEmpty else { return false }
        if lastCluster.glyph != cell.glyph { lastCluster = ClusterEnd(cell.glyph) ?? lastCluster }
        var breaks = lastCluster.breaks
        guard !breaks.isBreak(lastCluster.last, scalar) else { return false }
        switch VTWidth.effect(of: scalar, after: lastCluster.last) {
        case .ignored: return true
        case .none: break
        case .wide where cell.width != 2:
            cursorColumn = column
            if column == limit - 1 {
                // No room for two columns here: it moves to the next row.
                guard autowrap else { return true }
                grid[cursorRow].cells[column] = edgeBlank()
                grid[cursorRow].hasEdge = column == columns - 1
                softWrap()
                column = cursorColumn
                endEdges(writing: 2)
                grid[cursorRow].cells[column] = textCell(cell.glyph, width: 2)
            } else {
                if column == 0, cursorRow > 0, grid[cursorRow].cells[1].width == 2 { grid[cursorRow - 1].hasEdge = false }
                grid[cursorRow].cells[column].width = 2
            }
            cursorColumn += 1
            if cursorColumn == columns - 1 { grid[cursorRow].hasEdge = false }
            grid[cursorRow].cells[cursorColumn] = textCell(.empty, width: 0)
            repairWide(row: cursorRow, around: column, width: 2)
            advance(by: 1, limit: limit)
        case .narrow where cell.width == 2:
            grid[cursorRow].cells[column].width = 1
            if column + 1 < columns { grid[cursorRow].cells[column + 1].width = 1 }
            pendingWrap = false
            cursorColumn = min(column + 1, limit - 1)
        case .wide, .narrow: break
        }
        // Bounded: what comes after is dropped.
        if lastCluster.count < VTWidth.maxScalars, let glyph = cell.glyph.adding(scalar, quota: &clusterQuota) {
            grid[cursorRow].cells[column].glyph = glyph
            lastCluster = ClusterEnd(glyph: glyph, last: scalar, count: lastCluster.count + 1)
            lastCluster.breaks = breaks
        }
        return true
    }

    /// Without mode 2027: a scalar without a width goes to the character before the cursor and leaves its width.
    private mutating func attach(_ scalar: Unicode.Scalar) {
        var column = cursorColumn - (autowrap && pendingWrap ? 0 : 1)
        guard column >= 0 else { return }
        if column > 0, grid[cursorRow].cells[column].isWideTail { column -= 1 }
        let glyph = grid[cursorRow].cells[column].glyph, scalars = glyph.scalars
        guard let base = scalars.first, scalars.count < VTWidth.maxScalars else { return }
        if scalar.value == 0xFE0F || scalar.value == 0xFE0E {
            // As libghostty, whose test leaves out the emoji that take a skin tone.
            guard VTWidth.properties(base).kind == .pictographic else { return }
        }
        if let glyph = glyph.adding(scalar, quota: &clusterQuota) { grid[cursorRow].cells[column].glyph = glyph }
    }

    /// Prints a run of ASCII (0x20 to 0x7E) as `printScalar` prints each of its characters, a row at a time.
    mutating func printASCII(_ bytes: UnsafeBufferPointer<UInt8>) {
        guard !insertMode, charset.isPlain else {
            for byte in bytes { printScalar(Unicode.Scalar(byte)) }
            return
        }
        guard let last = bytes.last, !writesStatusLine else { return }
        let cell = textCell(.empty, width: 1)
        var done = 0
        while done < bytes.count {
            // The limit is that of where the cursor was before a wrap, for the one character that wraps: as libghostty.
            let limit = rightLimit
            endPendingWrap()
            let room = limit == rightLimit ? limit - cursorColumn : 1
            let count = min(bytes.count - done, room), start = cursorColumn
            endEdges(writing: 1)
            if start + count == columns { grid[cursorRow].hasEdge = false }
            grid[cursorRow].write(UnsafeBufferPointer(rebasing: bytes[done..<done + count]), at: start, as: cell)
            repairWide(row: cursorRow, beside: start..<start + count)
            advance(by: count, limit: limit)
            done += count
        }
        lastPrinted = Unicode.Scalar(last)
    }

    /// Prints a run of characters that `VTWidth.standsAlone` allows, in UTF-8 of three bytes each, as `printScalar` prints
    /// each of them, but as many at once as the row has room for. No character set changes them.
    mutating func printWide(_ bytes: UnsafeBufferPointer<UInt8>) {
        let count = bytes.count / 3
        guard count > 0, !writesStatusLine else { return }
        printScalar(VTWidth.scalar(bytes, at: 0))
        var done = 1
        while done < count {
            let limit = rightLimit, start = cursorColumn, room = min((limit - start) / 2, count - done)
            // The character at a wrap, and what is rare, as always. None joins the one before it when that has a cell of its
            // own; it has not when it joined something, or was dropped because that was full.
            guard room > 0, !pendingWrap, !insertMode, limit - leftMargin > 1, start > 1,
                  grid[cursorRow].cells[start - 2].glyph == VTCellText(VTWidth.scalar(bytes, at: done - 1)) else {
                printScalar(VTWidth.scalar(bytes, at: done))
                done += 1
                continue
            }
            if start + room * 2 == columns { grid[cursorRow].hasEdge = false }
            grid[cursorRow].writeWide(UnsafeBufferPointer(rebasing: bytes[done * 3..<(done + room) * 3]), at: start,
                                      as: textCell(.empty, width: 2))
            repairWide(row: cursorRow, beside: start..<start + room * 2)
            advance(by: room * 2, limit: limit)
            done += room
            lastPrinted = VTWidth.scalar(bytes, at: done - 1)
        }
    }

    /// Prints a character of `width` columns (1 or 2) in a cell of its own at the cursor.
    private mutating func print(_ character: VTCellText, width: Int) {
        // A one-column screen has no room for a wide character: it takes the one column.
        let width = columns == 1 ? 1 : min(width, 2)
        let rightLimit = rightLimit // before a wrap, as in `printASCII`
        endPendingWrap()
        // Before a wide character wraps, not on the row it goes to, and not for the last columns: as libghostty.
        if insertMode, cursorColumn + width < columns { insertBlanks(width) }
        // Margins one column apart leave no room for a wide character: an empty cell takes its place.
        if width == 2, columns > 1, rightLimit - leftMargin <= 1 {
            grid[cursorRow].cells[cursorColumn] = edgeBlank()
            repairWide(row: cursorRow, around: cursorColumn)
            advance(by: 1, limit: rightLimit)
            return
        }
        // A wide character that does not fit before the limit wraps first; without autowrap it is dropped.
        if width == 2, cursorColumn == rightLimit - 1, columns > 1 {
            guard autowrap else { return }
            // The last column is left blank, as in xterm.
            endEdgeBefore(writing: nil)
            grid[cursorRow].cells[cursorColumn] = edgeBlank()
            repairWide(row: cursorRow, around: cursorColumn)
            grid[cursorRow].hasEdge = cursorColumn == columns - 1
            softWrap()
        }
        endEdges(writing: width)
        grid[cursorRow].write(textCell(character, width: UInt8(width)), at: cursorColumn)
        if width == 2, cursorColumn + 1 < columns {
            grid[cursorRow].write(textCell(.empty, width: 0), at: cursorColumn + 1)
        }
        repairWide(row: cursorRow, around: cursorColumn, width: width)
        advance(by: width, limit: rightLimit)
    }

    /// Before a character of `width` columns is written at the cursor: this row's last cell may get it, and the row before
    /// has no edge any more when the wide character that made it goes (`Terminal.writeCell`).
    private mutating func endEdges(writing width: Int) {
        if cursorColumn + width >= columns { grid[cursorRow].hasEdge = false }
        endEdgeBefore(writing: width)
    }

    /// The second of these; `width` nil: the cell gets no character.
    private mutating func endEdgeBefore(writing width: Int?) {
        guard cursorColumn <= 1, cursorRow > 0, grid[cursorRow - 1].hasEdge else { return }
        let old = Int(grid[cursorRow].cells[cursorColumn].width)
        // The second half goes over the cell after it.
        let replacesNext = width == 2 && cursorColumn == 0 && columns > 1 && grid[cursorRow].cells[1].width == 2
        if (old != 1 && old != width) || replacesNext { grid[cursorRow - 1].hasEdge = false }
    }

    /// What a wide character leaves in a cell it has no room in: empty, but in the style of the text.
    private func edgeBlank() -> VTCell { textCell(.empty, width: 1) }

    /// A cell as the cursor writes it now.
    private func textCell(_ glyph: VTCellText, width: UInt8) -> VTCell {
        var cell = VTCell(glyph: glyph, style: style, width: width, link: link, semantic: semantic)
        cell.isProtected = protects
        return cell
    }

    /// The cursor after a printed character: the next column, or the last before `limit` with a pending wrap.
    private mutating func advance(by width: Int, limit: Int) {
        if cursorColumn + width >= limit {
            cursorColumn = limit - 1
            pendingWrap = true
        } else {
            cursorColumn += width
        }
    }

    /// REP: the character printed last `count` more times, without what joined it. Not many more than fill the
    /// screen: a few bytes can ask for 65,535.
    mutating func repeatLast(_ count: Int) {
        guard let last = lastPrinted else { return }
        for _ in 0..<min(max(count, 1), rows * columns + 1024) { printScalar(last) }
    }

    /// Before text: a pending wrap wraps now, or without autowrap the last column is written again.
    private mutating func endPendingWrap() {
        guard pendingWrap else { return }
        if autowrap { softWrap() } else { pendingWrap = false }
    }

    private mutating func softWrap() {
        // Only a row filled to the edge continues on the next (not one wrapped at a right margin).
        let goesOn = cursorColumn == columns - 1
        if goesOn { grid[cursorRow].wrapped = true }
        // A wrap keeps the semantic state (libghostty's printWrap), even a command line that ends at the end of line.
        let (kept, endsAtEOL) = (semantic, semanticEndsAtEOL)
        newLine()
        cursorColumn = leftMargin
        if goesOn { grid[cursorRow].continues = true }
        (semantic, semanticEndsAtEOL) = (kept, endsAtEOL)
        if kept == .prompt { grid[cursorRow].prompt = .continuation }
    }

    /// Blanks half of a wide character left by an edit: a tail without its head, or a head without its tail.
    private mutating func repairWide(row: Int) { repairWide(row: row, in: 0..<columns) }

    /// After `width` cells were written at `column` of a whole row: only the cells beside them can have lost a half.
    /// Every character not printed as a run comes here, so the rest of the row is not looked at.
    /// Printing no longer mends the rest: every other edit of cells has to leave its rows whole (`repairWide(row:)`).
    private mutating func repairWide(row: Int, around column: Int, width: Int = 1) {
        repairWide(row: row, in: max(column - 1, 0)..<min(column + width + 1, columns))
    }

    /// The same after whole characters were written in `range`: only a head before them and a tail after them can be left.
    private mutating func repairWide(row: Int, beside range: Range<Int>) {
        let headIsLeft = range.lowerBound > 0 && grid[row].cells[range.lowerBound - 1].width == 2
        let tailIsLeft = range.upperBound < columns && grid[row].cells[range.upperBound].width == 0
        if headIsLeft { grid[row].cells[range.lowerBound - 1] = blankCell() }
        if tailIsLeft { grid[row].cells[range.upperBound] = blankCell() }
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
        // A scroll keeps a pending wrap, a move ends it.
        if cursorRow == scrollTop, cursorInsideMargins { return scrollDown(1) }
        pendingWrap = false
        if cursorRow != scrollTop, cursorRow > 0 { cursorRow -= 1 }
    }

    /// SU and scrolling at the bottom of the region (`index`: a line feed, IND). Rows of the primary
    /// screen go to the scrollback when the region begins at the top, also above a status line, as in libghostty.
    ///
    /// The selection follows its rows as libghostty's tracked pins do: rows that enter the history keep their
    /// screen row; a row evicted from a full history, pruned with no history or scrolled off the whole alternate
    /// screen counts in `removedRows`; a line feed in a region further down, or in any on the alternate screen, moves the
    /// selected rows of the region up with their text (`cursorScrollRegionUp`), while SU there leaves them
    /// (libghostty's `deleteLines` path). Unlike there, a selection below a region at the top stays on its text too; the
    /// place a drag began and the selected search hit do not, as there.
    mutating func scrollUp(_ count: Int, index: Bool = false) {
        let n = min(max(count, 1), scrollBottom - scrollTop + 1)
        guard fullWidth else {
            scrollImages(by: -n)
            shiftColumns(from: scrollTop, through: scrollBottom, by: n)
            return
        }
        // With a limit of 0 the scrollback keeps nothing but counts the row as pruned.
        let keep = scrollTop == 0 && !onAlternateScreen
        scrollImages(by: -n, growth: keep ? n : 0)
        // Rows below the region get farther from the top of the history, which grows above them.
        if keep, scrollBottom < rows - 1 { moveSelection(rows: scrollBottom + 1...rows - 1, by: n) }
        let pruned = scrollback.pruned
        for _ in 0..<n {
            // The history packs a copy; the row's memory becomes the new row.
            if keep { scrollback.append(grid[scrollTop]) }
            renewRow(scrollTop, at: scrollBottom)
        }
        if keep {
            removedRows += scrollback.pruned - pruned
            // Without a history, SU above other rows deletes lines there.
            if !index, scrollback.limit == 0, scrollBottom < rows - 1 { endWraps(from: scrollTop) }
        } else if scrollTop == 0, scrollBottom == rows - 1 {
            removedRows += n
        } else if index {
            moveSelection(rows: scrollTop...scrollBottom, by: -n)
        } else {
            endWraps(from: scrollTop)
        }
    }

    /// Takes the row at `from` out and puts it in at `to` as a new one, in its own memory; those between move by one.
    private mutating func renewRow(_ from: Int, at to: Int) {
        makeBlanks()
        let blanks = blanks, areDefault = style.background == .default
        grid.withUnsafeMutableBufferPointer { grid in
            precondition(grid.indices.contains(from) && grid.indices.contains(to))
            let old = grid.baseAddress! + from, new = grid.baseAddress! + to
            var row = old.move()
            row.clear(blanks, areDefault: areDefault)
            if from <= to {
                old.moveInitialize(from: old + 1, count: to - from)
            } else {
                (new + 1).moveInitialize(from: new, count: from - to)
            }
            new.initialize(to: row)
        }
    }

    /// SD and scrolling at the top of the region.
    mutating func scrollDown(_ count: Int) {
        let n = min(max(count, 1), scrollBottom - scrollTop + 1)
        scrollImages(by: n)
        guard fullWidth else {
            shiftColumns(from: scrollTop, through: scrollBottom, by: -n)
            return
        }
        for _ in 0..<n {
            renewRow(scrollBottom, at: scrollTop)
        }
        endWraps(from: scrollTop)
    }

    /// Rows moved by lines inserted, deleted or scrolled no longer go on in the next (a line feed's keep that).
    private mutating func endWraps(from top: Int) {
        for row in top...scrollBottom { (grid[row].wrapped, grid[row].hasEdge, grid[row].continues) = (false, false, false) }
    }

    /// Scrolling between the left and right margins: rows `top...bottom` move up by `n` (down when negative),
    /// only the columns between the margins, blanks where they came from.
    private mutating func shiftColumns(from top: Int, through bottom: Int, by n: Int) {
        let span = leftMargin...rightMargin
        // Wide characters cut by a margin are blanked first, so no half moves.
        for row in top...bottom {
            if rightMargin == columns - 1 || leftMargin < 2 { grid[row].hasEdge = false }
            for column in [leftMargin, rightMargin + 1] where column > 0 && column < columns {
                guard grid[row].cells[column].isWideTail else { continue }
                // Only the character goes; the cells keep their style.
                for half in [column - 1, column] { (grid[row].cells[half].glyph, grid[row].cells[half].width) = (.empty, 1) }
            }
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

    /// `blanks` as a new row's cells are now.
    private mutating func makeBlanks() {
        guard blanks.count != columns || blanks[0].style.background != style.background else { return }
        blanks = Array(repeating: blankCell(), count: columns)
    }

    // MARK: Cursor

    /// CUP / HVP (0-based; relative to the region in origin mode).
    mutating func moveTo(row: Int, column: Int) {
        pendingWrap = false
        let top = originMode ? scrollTop : 0, bottom = originMode ? scrollBottom : rows - 1
        // Clamped before adding, so no count can overflow.
        cursorRow = top + min(max(row, 0), bottom - top)
        let left = originMode ? leftMargin : 0, right = originMode ? rightMargin : columns - 1
        cursorColumn = left + min(max(column, 0), right - left)
    }

    /// CUU: stops at the top margin when the cursor is at or below it, else at the first row.
    mutating func cursorUp(_ count: Int) {
        pendingWrap = false
        let top = cursorRow >= scrollTop ? scrollTop : 0
        cursorRow = max(cursorRow - min(max(count, 1), rows), top)
    }

    /// CUD: stops at the bottom margin when the cursor is at or above it, else at the last row.
    mutating func cursorDown(_ count: Int) {
        pendingWrap = false
        let bottom = cursorRow <= scrollBottom ? scrollBottom : rows - 1
        cursorRow = min(cursorRow + min(max(count, 1), rows), bottom)
    }

    /// CUF
    mutating func cursorForward(_ count: Int) {
        pendingWrap = false
        let right = cursorColumn <= rightMargin ? rightMargin : columns - 1
        cursorColumn = max(min(cursorColumn + min(max(count, 1), columns), right), cursorColumn)
    }

    /// CUB, and BS by 1: stops at the left margin when the cursor is at or right of it, else at the first column.
    ///
    /// With reverse wrap (mode 45) it goes on at the right margin of the row above when that row wrapped into this one,
    /// up to the top margin; with the extended one (1045) also when it did not, and from the top margin on to the bottom
    /// one. Both only with autowrap, and a pending wrap is the first step. With mode 45, at the start of a row above the top
    /// margin the cursor goes down to that margin. As `Terminal.cursorLeft`.
    mutating func cursorBackward(_ count: Int) {
        let left = cursorColumn < leftMargin ? 0 : leftMargin
        var count = max(count, 1)
        let wraps = autowrap && (reverseWrap || extendedReverseWrap)
        if wraps, pendingWrap { count -= 1 }
        pendingWrap = false
        if wraps, !extendedReverseWrap, count > 0, cursorColumn == left, cursorRow <= scrollTop {
            cursorRow = scrollTop
            return
        }
        while true {
            let step = min(count, cursorColumn - left)
            cursorColumn -= step
            count -= step
            guard wraps, count > 0 else { return }
            if cursorRow == scrollTop {
                guard extendedReverseWrap else { return }
                cursorRow = scrollBottom
            } else {
                guard cursorRow > 0, extendedReverseWrap || grid[cursorRow - 1].wrapped else { return }
                cursorRow -= 1
            }
            cursorColumn = rightMargin
            count -= 1
        }
    }

    /// CR: to the left margin (when the cursor is at or right of it, or in origin mode), else the first column.
    mutating func carriageReturn() {
        pendingWrap = false
        cursorColumn = originMode || cursorColumn >= leftMargin ? leftMargin : 0
    }

    /// HT / CHT: to the next tab stop, or the last column.
    mutating func tab(_ count: Int = 1) {
        for _ in 0..<max(count, 1) {
            // Up to the right margin; past it the cursor stays.
            guard cursorColumn < rightMargin else { break }
            cursorColumn = min(tabStops.first { $0 > cursorColumn } ?? rightMargin, rightMargin)
        }
    }

    /// CBT: to the previous tab stop, or the first column.
    mutating func backTab(_ count: Int = 1) {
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

    /// DECST8C: a stop every 8 columns.
    mutating func resetTabStops() { tabStops = Array(stride(from: 8, to: columns, by: 8)) }

    /// TBC: 0 the stop at the cursor, 3 all of them.
    mutating func clearTabStops(all: Bool) {
        if all { tabStops.removeAll() } else { tabStops.removeAll { $0 == cursorColumn } }
    }

    // MARK: Erasing and editing

    /// The cursor's row no longer goes on in the next; the cell a wide character had no room in is empty then.
    private mutating func endWrap() {
        guard grid[cursorRow].wrapped else { return }
        if grid[cursorRow].hasEdge { grid[cursorRow].cells[columns - 1] = blankCell() }
        (grid[cursorRow].wrapped, grid[cursorRow].hasEdge) = (false, false)
        if cursorRow + 1 < rows { grid[cursorRow + 1].continues = false }
    }

    /// Cells of the cursor's row are about to be changed from or up to these columns: what a wide character left empty at an
    /// edge is cleared with it (`Screen.splitCellBoundary`).
    private mutating func splitEdges(at boundaries: [Int]) {
        for column in boundaries {
            if column == columns, grid[cursorRow].wrapped, grid[cursorRow].hasEdge {
                grid[cursorRow].cells[columns - 1] = blankCell()
                grid[cursorRow].hasEdge = false
            } else if column <= 1, cursorRow > 0, grid[cursorRow].continues, grid[cursorRow].cells[0].width == 2, grid[cursorRow - 1].hasEdge {
                grid[cursorRow - 1].cells[columns - 1] = blankCell()
                grid[cursorRow - 1].hasEdge = false
            }
        }
    }

    /// ED: 0 below, 1 above, 2 all, 3 the scrollback, 22 all into the scrollback.
    mutating func eraseDisplay(_ mode: Int, aroundProtected: Bool = false) {
        switch mode {
        case 0:
            eraseLine(0, aroundProtected: aroundProtected)
            eraseRows((cursorRow + 1)..<rows, aroundProtected: aroundProtected)
        case 1:
            eraseLine(1, aroundProtected: aroundProtected)
            eraseRows(0..<cursorRow, aroundProtected: aroundProtected)
        case 2:
            // At a prompt (⌃L) what is on the screen goes to the history first.
            if !onAlternateScreen, endsInPrompt { scrollAway() }
            pendingWrap = false
            eraseRows(0..<rows, aroundProtected: aroundProtected)
            clearImages()
        case 3:
            // The alternate screen has no history, and the primary one's stays.
            if onAlternateScreen { return }
            // The history's rows leave the top of the primary screen's rows.
            removedRows += scrollback.count
            scrollback.removeAll()
            removePlacementsInHistory()
            normalizeViewport()
        case 22:
            scrollAway()
            clearImages()
        default: break
        }
    }

    /// ⌘K (`Termio.clearScreen`): the history and all of the screen go. While a program runs the cursor's row and those below it
    /// stay: nobody would draw them again. nil: the alternate screen stays as it is. True: the shell is to draw its prompt anew.
    mutating func clearAll() -> Bool? {
        guard !onAlternateScreen else { return nil }
        let asksShell = cursorIsAtPrompt
        selection = nil
        if asksShell {
            eraseDisplay(2)
        } else {
            grid = Array(grid[cursorRow...]) + (0..<cursorRow).map { _ in VTRow(columns: columns) }
            removedRows += cursorRow
            cursorRow = 0
        }
        // Last, unlike libghostty: a prompt's screen went to the history, and would stay there.
        eraseDisplay(3)
        clearImages()
        return asksShell
    }

    /// The last row that is not blank belongs to a prompt or the command line in it.
    private var endsInPrompt: Bool {
        for row in grid.reversed() {
            if row.prompt != .none { return true }
            if row.cells.contains(where: { !$0.glyph.isEmpty }) { return false }
        }
        return false
    }

    /// Scrolls the rows up to the last that is not blank off the screen, into the history of the primary one. The cursor
    /// goes with its row, or home when that left (`PageList.scrollClear`).
    private mutating func scrollAway() {
        // The cell a wide character had no room in counts too, though it is empty.
        let used = (grid.lastIndex { row in
            row.hasEdge || row.cells.contains { !$0.glyph.isEmpty || $0.isWideTail || $0.style.background != .default }
        } ?? -1) + 1
        let pruned = scrollback.pruned
        for row in grid[..<used] where !onAlternateScreen { scrollback.append(row) }
        removedRows += onAlternateScreen ? used : scrollback.pruned - pruned
        grid = Array(grid[used...]) + (0..<used).map { _ in VTRow(columns: columns) }
        (cursorRow, cursorColumn) = cursorRow < used ? (0, 0) : (cursorRow - used, cursorColumn)
        pendingWrap = false
    }

    /// EL: 0 right of the cursor, 1 left, 2 all.
    mutating func eraseLine(_ mode: Int, aroundProtected: Bool = false) {
        let range: Range<Int>
        switch mode {
        case 0: range = cursorColumn..<columns
        case 1: range = 0..<(cursorColumn + 1)
        case 2: range = 0..<columns
        default: return
        }
        pendingWrap = false
        if mode != 1 { endWrap() }
        eraseCells(range, row: cursorRow, aroundProtected: aroundProtected)
    }

    /// ECH: `count` cells from the cursor blanked; the row no longer goes on in the next (`eraseChars`).
    mutating func eraseCharacters(_ count: Int) {
        pendingWrap = false
        let end = cursorColumn + min(max(count, 1), columns - cursorColumn)
        splitEdges(at: [cursorColumn, end])
        endWrap()
        // A character cut by the start goes whole, even a protected one; one cut by the end stays, as in libghostty.
        breakWide(at: cursorColumn)
        eraseCells(cursorColumn..<end, row: cursorRow, aroundProtected: false)
    }

    /// `aroundProtected`: DECSED and DECSEL, which leave protected cells whoever protected them.
    private mutating func eraseRows(_ range: Range<Int>, aroundProtected: Bool) {
        for row in range {
            if aroundProtected || erasesAroundProtected {
                // The row keeps its marks.
                eraseCells(0..<columns, row: row, aroundProtected: true)
            } else {
                grid[row] = VTRow(columns: columns, style: style)
            }
        }
    }

    private mutating func eraseCells(_ range: Range<Int>, row: Int, aroundProtected: Bool) {
        let keeps = aroundProtected || erasesAroundProtected, blank = blankCell()
        for column in range {
            if keeps {
                // Of a character of two columns the first says it: the second may be younger (U+FE0F).
                let isTail = column > 0 && grid[row].cells[column].isWideTail
                if grid[row].cells[isTail ? column - 1 : column].isProtected { continue }
            }
            grid[row].cells[column] = blank
            if column == columns - 1 { grid[row].hasEdge = false }
        }
        repairWide(row: row)
    }

    /// DECSCA and SPA (`iso`) protect the text printed from now on, or no longer.
    mutating func setProtects(_ on: Bool, iso: Bool = false) {
        protects = on
        if on { erasesAroundProtected = iso }
    }

    /// DECSTR: also forgets who protected text last.
    mutating func resetProtection() { (protects, erasesAroundProtected) = (false, false) }

    /// ICH: blanks inserted at the cursor, the rest of the row moved right (what passes the edge is lost).
    mutating func insertBlanks(_ count: Int) {
        pendingWrap = false
        // A pending wrap is cleared even outside the margins, as in xterm; the row keeps its soft wrap.
        guard cursorInsideMargins else { return }
        if rightMargin == columns - 1 { grid[cursorRow].hasEdge = false }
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
        pendingWrap = false
        let end = rightMargin + 1, n = min(max(count, 1), end - cursorColumn)
        // A wide character cut by either end of the deleted range (or the margin) is blanked first, so halves of
        // two characters cannot meet and look whole.
        splitEdges(at: [cursorColumn, cursorColumn + n, end])
        breakWide(at: cursorColumn)
        if cursorColumn + n < columns { breakWide(at: cursorColumn + n) }
        if end < columns { breakWide(at: end) }
        endWrap()
        var cells = Array(grid[cursorRow].cells[cursorColumn..<end])
        cells.removeSubrange(0..<n)
        cells.append(contentsOf: Array(repeating: blankCell(), count: n))
        grid[cursorRow].cells.replaceSubrange(cursorColumn..<end, with: cells)
        repairWide(row: cursorRow)
    }

    /// DECIC: blank columns at the cursor in every row of the scroll region; what passes the right margin is lost.
    mutating func insertColumns(_ count: Int) { inEachRowOfRegion { $0.insertBlanks(count) } }

    /// DECDC: columns from the cursor on taken out of every row of the scroll region.
    mutating func deleteColumns(_ count: Int) { inEachRowOfRegion { $0.deleteCharacters(count) } }

    private mutating func inEachRowOfRegion(_ change: (inout VTScreen) -> Void) {
        guard cursorRow >= scrollTop, cursorRow <= scrollBottom, cursorInsideMargins else { return }
        let row = cursorRow
        for each in scrollTop...scrollBottom {
            cursorRow = each
            change(&self)
        }
        cursorRow = row
    }

    /// DECBI: one column left; at the left margin the region moves right instead.
    mutating func backIndex() {
        pendingWrap = false
        if cursorColumn == leftMargin { insertColumns(1) } else if cursorColumn > 0 { cursorColumn -= 1 }
    }

    /// DECFI: one column right; at the right margin the region moves left instead.
    mutating func forwardIndex() {
        pendingWrap = false
        if cursorColumn == rightMargin {
            cursorColumn = leftMargin
            deleteColumns(1)
            cursorColumn = rightMargin
        } else if cursorColumn < columns - 1 {
            cursorColumn += 1
        }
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
            endWraps(from: cursorRow)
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
            endWraps(from: cursorRow)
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

    /// Shows the alternate or the primary screen. Each keeps its grid and saved cursor; the
    /// cursor position and style carry over (as in xterm). The alternate screen never feeds the scrollback.
    /// `copiesCursor`: also what the shell integration said the text at the cursor is; a link always ends.
    mutating func switchScreen(alternate: Bool, copiesCursor: Bool) {
        guard alternate != onAlternateScreen else { return }
        // Each switch clears the selection of the screen shown next, as libghostty's `switchScreen` does.
        selectionAnchor = nil
        // Each screen keeps its viewport, as each of libghostty's screens has its own: the primary screen's is kept
        // as a screen row while the alternate screen (which has no history to scroll) is shown.
        let primaryViewport = alternate ? viewportPin.map { max($0 - removedRows, 0) } : inactive.viewportRow
        let shown = ScreenState(grid: grid, saved: saved, cursor: (cursorRow, cursorColumn, pendingWrap),
                                widest: max(widest, columns), style: style, semantic: semantic,
                                semanticEndsAtEOL: semanticEndsAtEOL,
                                erasesAroundProtected: erasesAroundProtected, viewportRow: alternate ? primaryViewport : nil,
                                images: images)
        grid = inactive.grid
        saved = inactive.saved
        widest = max(inactive.widest, columns)
        // Each screen has a cursor of its own in libghostty, and with it the semantic state (`cursorCopy`); its protection comes
        // with the cursor restored when it is not copied.
        if !copiesCursor { (semantic, semanticEndsAtEOL) = (inactive.semantic, inactive.semanticEndsAtEOL) }
        erasesAroundProtected = inactive.erasesAroundProtected
        link = 0
        images = inactive.images
        images.moveRows(by: removedRows)
        inactive = shown
        inactive.images.moveRows(by: -removedRows)
        onAlternateScreen = alternate
        viewportPin = alternate ? nil : primaryViewport.map { removedRows + $0 }
        normalizeViewport()
    }

    /// The primary screen's viewport kept while the alternate screen is shown, after `removed` of its oldest history
    /// rows went: it keeps its row, stays at the top when that row went, and follows the output when no history row
    /// is left above the grid. Its images move along.
    mutating func shiftInactiveRows(removed: Int) {
        inactive.images.moveRows(by: -removed)
        guard removed > 0, let row = inactive.viewportRow else { return }
        let shifted = max(row - removed, 0)
        inactive.viewportRow = shifted < scrollback.count ? shifted : nil
    }

    /// Blanks the shown screen (1047 leaving, 1049 entering), with the background of the style set now;
    /// what SPA protected there stays, as in libghostty.
    mutating func clearShownScreen() {
        eraseRows(0..<rows, aroundProtected: false)
        clearImages()
    }

    /// DECALN: the screen full of E in the current colours, the margins and origin mode off, the cursor home.
    mutating func alignmentTest() {
        var plain = VTStyle()
        (plain.foreground, plain.background) = (style.foreground, style.background)
        style = plain
        resetHorizontalMargins()
        (scrollTop, scrollBottom, originMode) = (0, rows - 1, false)
        moveTo(row: 0, column: 0)
        let cell = VTCell(glyph: VTCellText("E"), style: style, width: 1, link: 0)
        for row in 0..<rows {
            grid[row] = VTRow(columns: columns)
            grid[row].cells = Array(repeating: cell, count: columns)
        }
    }

    // MARK: Modes and saved state

    /// DECSC
    mutating func saveCursor() {
        saved = (cursorRow, cursorColumn, style, originMode, pendingWrap, charset, protects)
    }

    /// DECRC: without a saved cursor, home with the default style. The pending wrap comes back only on the same
    /// column (the size may have changed since).
    mutating func restoreCursor() {
        guard let saved else {
            originMode = false
            moveTo(row: 0, column: 0)
            style = VTStyle()
            charset = VTCharsetState()
            protects = false
            return
        }
        cursorRow = min(saved.row, rows - 1)
        cursorColumn = min(saved.column, columns - 1)
        style = saved.style
        charset = saved.charset
        protects = saved.protects
        originMode = saved.origin
        pendingWrap = saved.wrap && cursorColumn == saved.column
    }

    /// DECOM: the cursor goes home (the region's top in origin mode).
    mutating func setOrigin(_ on: Bool) { originMode = on; moveTo(row: 0, column: 0) }
    /// DECAWM: a pending wrap stays, and is used by the next character as the mode then says.
    mutating func setAutowrap(_ on: Bool) { autowrap = on }
    mutating func setReverseWrap(_ on: Bool) { reverseWrap = on }
    mutating func setExtendedReverseWrap(_ on: Bool) { extendedReverseWrap = on }
    /// IRM
    mutating func setInsert(_ on: Bool) { insertMode = on }
    mutating func setStyle(_ newStyle: VTStyle) { style = newStyle }
}
