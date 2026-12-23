import Foundation
#if os(macOS)
// macOS only, like VTPTY.

/// What the app reads from a pane besides drawing it (#1047 stage 4, `TerminalSurface`'s text side), from the own
/// engine in the forms `GhosttySurface` gives for libghostty: viewport rows with trailing blanks dropped, the history
/// above them, screen rows counted from the top of the history, soft-wrapped rows joined where libghostty's text
/// reader joins them. Each call reads one consistent snapshot under the session's lock. The viewport follows the
/// output unless it was scrolled back (`scrollViewport`, `VTScreen+Viewport`).
extension VTSession {
    /// Rows and columns of the screen.
    public var gridSize: (rows: Int, cols: Int) {
        withTerminal { ($0.screen.rows, $0.screen.columns) }
    }

    /// The cursor's cell in the grid (shown or not), wherever the viewport is.
    public var cursorPosition: (row: Int, col: Int) {
        withTerminal { ($0.screen.cursorRow, $0.screen.cursorColumn) }
    }

    /// The cursor's cell in the viewport; nil while the viewport is scrolled back so far it is not in it.
    public var viewportCursorPosition: (row: Int, col: Int)? {
        withTerminal { Self.viewportCursor(of: $0.screen) }
    }

    /// The cursor's cell in the viewport; nil while it is scrolled out of view.
    static func viewportCursor(of screen: VTScreen) -> (row: Int, col: Int)? {
        let row = screen.historyRowCount + screen.cursorRow - screen.viewportTop
        return row >= 0 && row < screen.rows ? (row, screen.cursorColumn) : nil
    }

    /// Moves the viewport (`PageList.scroll`); returns whether its top row changed.
    @discardableResult
    public func scrollViewport(_ scroll: VTViewportScroll) -> Bool {
        updateTerminal { terminal in
            let before = (terminal.screen.viewportTop, terminal.screen.viewportIsActive)
            terminal.screen.scrollViewport(scroll)
            return before != (terminal.screen.viewportTop, terminal.screen.viewportIsActive)
        }
    }

    /// Whether the viewport follows the output.
    public var viewportIsActive: Bool { withTerminal { $0.screen.viewportIsActive } }

    /// The shell's prompt state at the cursor from its integration's marks (OSC 133), as libghostty reads it.
    public var shellPromptState: ShellPromptState {
        withTerminal { $0.screen.shellPromptState }
    }

    /// The process group in the foreground of the pty (tcgetpgrp).
    public var foregroundProcessGroupID: pid_t? { pty.foregroundProcessGroup }

    /// One line per viewport row, not joined across soft wraps, so line N is row N.
    public func visibleText() -> String {
        withTerminal { $0.screen.viewportText }
    }

    /// The viewport's rows with their style runs.
    public func visibleStyledRows() -> [StyledRow] {
        withTerminal { $0.screen.viewportStyledRows() }
    }

    /// The scrollbar's figures: the offset is the viewport's top row (the history's length while it follows the
    /// output); the alternate screen has no history.
    public func scrollbar() -> TerminalScrollbar {
        withTerminal { terminal in
            let screen = terminal.screen
            // The alternate screen has a history of its own in libghostty, empty, with nothing pruned from it.
            let alternate = screen.onAlternateScreen
            let history = alternate ? 0 : screen.scrollback.count
            return TerminalScrollbar(total: history + screen.rows, offset: screen.viewportTop, rows: screen.rows,
                                     pruned: alternate ? 0 : screen.scrollback.pruned)
        }
    }

    /// The last `maxRows` history rows above the viewport, oldest first.
    public func historyRows(maxRows: Int) -> [String] {
        withTerminal { terminal in
            Self.rowsAboveViewport(terminal.screen, maxRows: maxRows).map(\.text)
        }
    }

    /// `historyRows` with their style runs.
    public func historyStyledRows(maxRows: Int) -> [StyledRow] {
        withTerminal { terminal in
            Self.rowsAboveViewport(terminal.screen, maxRows: maxRows).map(VTScreen.styled)
        }
    }

    private static func rowsAboveViewport(_ screen: VTScreen, maxRows: Int) -> [VTRow] {
        guard maxRows > 0, !screen.onAlternateScreen else { return [] }
        let top = screen.viewportTop
        return (max(0, top - maxRows)..<top).map { screen.scrollback[$0] }
    }

    /// Screen rows (0 = the oldest history row), one line each; nil when the range leaves the screen.
    public func screenRows(_ range: Range<Int>) -> [String]? {
        withTerminal { terminal in
            guard range.lowerBound >= 0, range.upperBound <= terminal.screen.screenRowCount else { return nil }
            return range.map { terminal.screen.screenRow($0).text }
        }
    }

    /// Screen rows `rows` as text, soft-wrapped rows joined into their line; nil when the range leaves the screen.
    public func screenText(_ rows: ClosedRange<Int>) -> String? {
        withTerminal { terminal in
            guard rows.lowerBound >= 0, rows.upperBound < terminal.screen.screenRowCount else { return nil }
            return Self.joined(rows.lowerBound..<rows.upperBound + 1, of: terminal.screen)
        }
    }

    /// `screenText(_:)`, or with `ansi` the same rows with the VT sequences of their colours, attributes and links as
    /// `ghostty_surface_read_text_vt` writes them (`VTScreen.vtText`: rows end with "\r\n", the blank rows at the
    /// end are kept); nil when the range leaves the screen.
    public func screenText(_ rows: ClosedRange<Int>, ansi: Bool) -> String? {
        guard ansi else { return screenText(rows) }
        return withTerminal { $0.screenTextVT(rows) }
    }

    /// The whole screen as text (history and viewport, soft wraps joined, blank lines at the end dropped), its last
    /// `maxLines` lines.
    public func scrollbackText(maxLines: Int) -> String {
        guard maxLines > 0 else { return "" }
        return withTerminal { terminal in
            var lines = Self.joined(0..<terminal.screen.screenRowCount, of: terminal.screen).components(separatedBy: "\n")
            while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
                lines.removeLast()
            }
            return lines.suffix(maxLines).joined(separator: "\n")
        }
    }

    /// Rows as lines: a row that wraps onto the next keeps its trailing blanks and has no line break after it. One row at
    /// a time: a whole history unpacked is tens of megabytes.
    static func joined(_ rows: Range<Int>, of screen: VTScreen) -> String {
        var out = "", next = rows.first.map(screen.screenRow)
        for index in rows {
            guard let row = next else { break }
            next = index + 1 < rows.upperBound ? screen.screenRow(index + 1) : nil
            if row.wrapped, let next {
                var cells = row.cells[...]
                // The blank left at the edge when a wide character did not fit is not part of the line (libghostty's
                // spacer head; the reflow reads it the same way).
                if next.cells.first?.width == 2, let last = cells.last, VTScreen.isPlainBlank(last) {
                    cells = cells.dropLast()
                }
                for cell in cells where !cell.isWideTail { out += cell.glyph.isEmpty ? " " : cell.text }
            } else {
                out += row.text
                if next != nil { out += "\n" }
            }
        }
        return out
    }
}
#endif
