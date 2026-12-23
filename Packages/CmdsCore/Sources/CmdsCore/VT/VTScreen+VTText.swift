import Foundation

/// Screen rows written as VT text (#1047 stage 4): the bytes `ghostty_surface_read_text_vt` (cmds' libghostty patch
/// 0002) gives for the same cells. That is Ghostty's `terminal/formatter.zig` with `emit = .vt`, `unwrap = true`,
/// `trim = false` and no palette: every style change opens with `ESC[0m` and one SGR per attribute (palette colours as
/// `38;5;N`, RGB as `38;2;r;g;b`, underline styles as `4:N`), blank cells are stepped over with CUF, cells that only
/// carry a background are erased with ECH (and stepped over), rows end with `\r\n`, hyperlinks come as OSC 8, and the
/// blank rows at the end are kept as `\r\n`s.
///
/// Not ported: Ghostty closes the style and the hyperlink at the end of each of its memory pages and opens them again
/// on the next; the own engine has no pages, so a style or link running across that boundary is written once.
extension VTScreen {
    /// An OSC 8 hyperlink as the formatter writes it: its URI and the explicit `id=` it was opened with (nil: none).
    public struct VTHyperlink: Equatable, Sendable {
        public var uri: String
        public var id: String?
        public init(uri: String, id: String? = nil) {
            self.uri = uri
            self.id = id
        }
    }

    /// `rows` (consecutive screen rows) as one selection from the first cell of the first to the last cell of the
    /// last, in VT form. `next` is the screen row after the last one (nil: none): it tells whether the last row ends
    /// in a wide character's spacer and gives the character itself, which the selection then takes in as libghostty's
    /// does. `hyperlinks` maps the cells' link ids; a cell whose id is not there has no link.
    static func vtText(_ rows: ArraySlice<VTRow>, next: VTRow? = nil, hyperlinks: [Int32: VTHyperlink] = [:]) -> String {
        var formatter = VTTextFormatter(hyperlinks: hyperlinks)
        var previousWrapped = false
        for index in rows.indices {
            let row = rows[index]
            let following = index + 1 < rows.endIndex ? rows[index + 1] : next
            let spacerHead = Self.endsInSpacerHead(row, next: following)
            formatter.row(row.cells[...], wrapped: row.wrapped, continuation: previousWrapped, spacerHead: spacerHead)
            previousWrapped = row.wrapped
            // A selection ending on a spacer head goes on to the wide character on the next row (PageListFormatter's
            // `rightWrap`): that row's first cell only.
            if index == rows.endIndex - 1, spacerHead, let following {
                formatter.row(following.cells.prefix(1), wrapped: following.wrapped, continuation: true,
                              spacerHead: false)
            }
        }
        return formatter.finish()
    }

    /// The row wrapped because a wide character did not fit in its last column: that cell is left empty (libghostty's
    /// spacer head) and the next row starts with the character.
    static func endsInSpacerHead(_ row: VTRow, next: VTRow?) -> Bool {
        guard row.wrapped, let next, next.cells.first?.width == 2, let last = row.cells.last else { return false }
        return last.glyph.isEmpty && !last.isWideTail
    }
}

/// The state of `formatter.zig`'s `PageFormatter.formatWithStateEmit` for `.vt` over one page, and the trailing rows
/// `PageListFormatter.format` adds without `trim`.
private struct VTTextFormatter {
    let hyperlinks: [Int32: VTScreen.VTHyperlink]
    var out = ""
    /// Line breaks owed: each row not wrapped ends with one, written once a row with content follows.
    var blankRows = 0
    /// Blank cells owed: stepped over (CUF) or written as spaces once a cell with content follows on the line.
    var blankCells = 0
    /// The pen written so far (default: none open).
    var style = VTStyle()
    /// The open hyperlink's id, 0: none.
    var link: Int32 = 0

    init(hyperlinks: [Int32: VTScreen.VTHyperlink]) {
        self.hyperlinks = hyperlinks
    }

    mutating func row(_ cells: ArraySlice<VTCell>, wrapped: Bool, continuation: Bool, spacerHead: Bool) {
        // A row with no text is blank, unless it has cells that only carry a background (VT keeps their colour);
        // a spacer head writes nothing, so its background does not count.
        let content = spacerHead ? cells.dropLast() : cells
        if !content.contains(where: { !$0.glyph.isEmpty }), !content.contains(where: Self.backgroundOnly) {
            blankRows += 1
            return
        }
        if blankRows > 0 {
            // No background bleeding into the next line's first cells.
            closeStyle()
            out += String(repeating: "\r\n", count: blankRows)
            blankRows = 0
        }
        if !wrapped { blankRows += 1 }
        if !continuation { blankCells = 0 }

        let lastIndex = cells.endIndex - 1
        var index = cells.startIndex
        while index < cells.endIndex {
            let cell = cells[index]
            let x = index - cells.startIndex
            // Wide tails and a spacer head write nothing and are not blanks.
            if cell.isWideTail || (spacerHead && index == lastIndex) {
                index += 1
                continue
            }
            // Only an empty, unstyled, narrow cell is blank in styled output (a space is text).
            if cell.glyph.isEmpty, cell.width == 1, cell.style == VTStyle() {
                blankCells += 1
                index += 1
                continue
            }
            if blankCells > 0 {
                if blankCells <= x {
                    // All on this row: stepped over.
                    out += "\u{1B}[\(blankCells)C"
                    blankCells = 0
                } else {
                    // Some carried over from the row this one continues: CUF stops at the edge, so they are spaces,
                    // without the pen of the text before them.
                    closeStyle()
                }
            }
            if blankCells > 0 {
                // An open hyperlink would take in the spaces.
                closeLink()
                out += String(repeating: " ", count: blankCells)
                blankCells = 0
            }

            // The pen: a new non-default style opens with its own reset; going back to the default only resets.
            if cell.style != style {
                if cell.style == VTStyle() { closeStyle() }
                style = cell.style
                if style != VTStyle() { out += Self.sgr(style) }
            }

            // The hyperlink: opening one replaces the open one, so it is only closed when none follows.
            // Link ids start at 1 (`VTTerminal.nextLinkID`); 0 is none.
            let cellLink = cell.link != 0 && hyperlinks[cell.link] != nil ? cell.link : 0
            if cellLink != link {
                if cellLink == 0 { closeLink() }
                link = cellLink
                if let hyperlink = hyperlinks[cellLink] {
                    if let id = hyperlink.id {
                        out += "\u{1B}]8;id=\(id);\(hyperlink.uri)\u{1B}\\"
                    } else {
                        out += "\u{1B}]8;;\(hyperlink.uri)\u{1B}\\"
                    }
                }
            }

            if Self.backgroundOnly(cell) {
                // Erased with the background set (ECH), as it was made; a run of the same background at once, then
                // stepped over.
                var run = 1
                while index + run < cells.endIndex, !(spacerHead && index + run == lastIndex),
                      Self.backgroundOnly(cells[index + run]),
                      cells[index + run].style.background == cell.style.background {
                    run += 1
                }
                out += "\u{1B}[\(run)X\u{1B}[\(run)C"
                index += run
                continue
            }
            // An empty cell with a style (no background-only one) is written as a space in it.
            out += cell.glyph.isEmpty ? " " : cell.text
            index += 1
        }
    }

    /// The end of the selection: the pen and the link closed, then the blank rows at the end kept (`trim` off).
    mutating func finish() -> String {
        closeStyle()
        closeLink()
        if blankRows > 1 { out += String(repeating: "\r\n", count: blankRows - 1) }
        return out
    }

    mutating func closeStyle() {
        guard style != VTStyle() else { return }
        out += "\u{1B}[0m"
        style = VTStyle()
    }

    mutating func closeLink() {
        guard link != 0 else { return }
        out += "\u{1B}]8;;\u{1B}\\"
        link = 0
    }

    /// An empty cell that only carries a background (libghostty's `bg_color_palette`/`bg_color_rgb` cells, left by
    /// erasing with a background set).
    static func backgroundOnly(_ cell: VTCell) -> Bool {
        guard cell.glyph.isEmpty, !cell.isWideTail, cell.style.background != .default else { return false }
        var rest = cell.style
        rest.background = .default
        return rest == VTStyle()
    }

    /// `Style.formatterVt` without a palette: a reset, then one sequence per attribute in its order, then the
    /// foreground, background and underline colours.
    static func sgr(_ style: VTStyle) -> String {
        var out = "\u{1B}[0m"
        if style.bold { out += "\u{1B}[1m" }
        if style.faint { out += "\u{1B}[2m" }
        if style.italic { out += "\u{1B}[3m" }
        if style.blink { out += "\u{1B}[5m" }
        if style.inverse { out += "\u{1B}[7m" }
        if style.invisible { out += "\u{1B}[8m" }
        if style.strikethrough { out += "\u{1B}[9m" }
        if style.overline { out += "\u{1B}[53m" }
        switch style.underline {
        case .none: break
        case .single: out += "\u{1B}[4m"
        case .double: out += "\u{1B}[4:2m"
        case .curly: out += "\u{1B}[4:3m"
        case .dotted: out += "\u{1B}[4:4m"
        case .dashed: out += "\u{1B}[4:5m"
        }
        out += color(38, style.foreground)
        out += color(48, style.background)
        out += color(58, style.underlineColor)
        return out
    }

    static func color(_ prefix: Int, _ color: VTColor) -> String {
        switch color {
        case .default: return ""
        case .indexed(let index): return "\u{1B}[\(prefix);5;\(index)m"
        case .rgb(let r, let g, let b): return "\u{1B}[\(prefix);2;\(r);\(g);\(b)m"
        }
    }
}

extension VTTerminal {
    /// The OSC 8 links cells refer to, with the explicit ids they were opened with.
    var vtHyperlinks: [Int32: VTScreen.VTHyperlink] {
        var result = links.mapValues { VTScreen.VTHyperlink(uri: $0) }
        for (key, id) in namedLinks {
            // "id;uri": the id has no `;` (it comes from the parameters before the URI).
            guard let separator = key.firstIndex(of: ";"), let uri = links[id], uri == key[key.index(after: separator)...]
            else { continue }
            result[id]?.id = String(key[..<separator])
        }
        return result
    }

    /// Screen rows (0 = the oldest history row) read as one selection in VT form (`VTScreen.vtText`); nil when the
    /// range leaves the screen.
    public func screenTextVT(_ rows: ClosedRange<Int>) -> String? {
        let history = screen.onAlternateScreen ? 0 : screen.scrollback.count
        let total = history + screen.rows
        guard rows.lowerBound >= 0, rows.upperBound < total else { return nil }
        func row(_ index: Int) -> VTRow { index < history ? screen.scrollback[index] : screen.grid[index - history] }
        let selected = ArraySlice(rows.map(row))
        let next = rows.upperBound + 1 < total ? row(rows.upperBound + 1) : nil
        return VTScreen.vtText(selected, next: next, hyperlinks: vtHyperlinks)
    }
}
