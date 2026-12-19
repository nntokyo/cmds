import Foundation

/// How to move the viewport (#1047 stage 4), libghostty's `PageList.Scroll` without `pin` (a screen row does).
public enum VTViewportScroll: Equatable, Sendable {
    /// Follow the output: the viewport shows the grid (libghostty's "active area").
    case active
    /// The oldest history row at the top.
    case top
    /// Screen row `n` (0 = the oldest history row) at the top; at or below the grid's top row it follows the output.
    case row(Int)
    /// Up (negative) or down (positive) by rows, clamped to the top and the grid.
    case deltaRow(Int)
    /// Up (negative) or down (positive) by prompts of the shell integration (OSC 133), as far as there are.
    case deltaPrompt(Int)
}

/// The viewport (#1047 stage 4), libghostty's `PageList.viewport`: it follows the output (`active`) or is pinned to a
/// row, kept in absolute rows (`removedRows` plus its screen row) like the selection, so output arriving while it is
/// scrolled back keeps the same rows shown. A pinned row that leaves the history (pruned past the limit, a smaller
/// limit) leaves the viewport at the top, where libghostty moves the pin of a pruned page. Whenever the pinned row
/// reaches the grid (scrolling down to it, a resize, the history erased) the viewport follows the output again, as
/// `PageList` turns a pin in the active area into `active`. A full reset follows the output (a new screen); each
/// screen keeps its own viewport, and the alternate screen, with no history, always follows the output.
extension VTScreen {
    /// Whether the viewport follows the output.
    public var viewportIsActive: Bool { viewportPin == nil }

    /// The viewport's top row as a screen row (0 = the oldest history row); the grid's top row while it follows the
    /// output.
    public var viewportTop: Int {
        viewportScreenRow ?? historyRowCount
    }

    /// The pinned top row as a screen row; nil while following the output.
    var viewportScreenRow: Int? {
        viewportPin.map { min(max($0 - removedRows, 0), historyRowCount) }
    }

    /// The rows the viewport shows.
    public var viewportRows: ArraySlice<VTRow> {
        let top = viewportTop, history = historyRowCount
        if top >= history { return grid[...] }
        let fromHistory = (top..<min(history, top + rows)).map { scrollback[$0] }
        return ArraySlice(fromHistory + grid[0..<(rows - fromHistory.count)])
    }

    /// The viewport's rows as text, one line per row.
    public var viewportText: String { viewportRows.map(\.text).joined(separator: "\n") }

    /// The viewport's rows with their style runs (`styledRows` while it follows the output).
    public func viewportStyledRows() -> [StyledRow] {
        viewportRows.map(Self.styled)
    }

    /// Moves the viewport (`PageList.scroll`).
    public mutating func scrollViewport(_ scroll: VTViewportScroll) {
        let history = historyRowCount
        // No history (none kept, or the alternate screen): nothing to scroll back to.
        guard history > 0 else {
            viewportPin = nil
            return
        }
        switch scroll {
        case .active:
            viewportPin = nil
        case .top:
            pinViewport(0)
        case .row(let n):
            pinViewport(n)
        case .deltaRow(let n):
            pinViewport(viewportTop + n)
        case .deltaPrompt(let n):
            if let row = promptRow(delta: n) { pinViewport(row) }
        }
    }

    /// The viewport's top at screen row `row`, clamped to the top; at or below the grid's top row it follows the
    /// output.
    private mutating func pinViewport(_ row: Int) {
        let row = max(row, 0)
        viewportPin = row >= historyRowCount ? nil : removedRows + row
    }

    /// Back to following the output when the pinned row is in the grid, or there is no history (`fixupViewport`).
    mutating func normalizeViewport() {
        guard let row = viewportScreenRow else { return }
        if row >= historyRowCount { viewportPin = nil } else { viewportPin = removedRows + row }
    }

    /// The viewport's top after a resize: `row` is the screen row its text moved to (nil: no longer kept, the top).
    mutating func restoreViewport(_ moved: Position?) {
        let row = max(moved?.row ?? 0, 0)
        if onAlternateScreen {
            inactive.viewportRow = row >= scrollback.count ? nil : row
        } else {
            viewportPin = removedRows + row
            normalizeViewport()
        }
    }

    // MARK: Prompts

    /// The screen row `delta` prompts up or down from the viewport's top (`PageList.scrollPrompt`): the farthest
    /// found when there are fewer; nil when none is.
    private func promptRow(delta: Int) -> Int? {
        guard delta != 0 else { return nil }
        let top = viewportTop, count = screenRowCount
        // From the row before or after the viewport's top, so the viewport does not land on itself.
        var start: Int
        if delta < 0 {
            guard top > 0 else { return nil }
            start = top - 1
        } else {
            guard top + 1 < count else { return nil }
            start = top + 1
            // At a prompt, its continuation rows are skipped: the iterator cannot tell a cut-off prompt from them.
            if prompt(top) != .none {
                while prompt(start) == .continuation, start + 1 < count { start += 1 }
            }
        }
        var current: Int? = start
        var found: Int?
        for _ in 0..<abs(delta) {
            guard let from = current else { break }
            let next = delta > 0 ? nextPromptDown(from: from) : nextPromptUp(from: from)
            guard let next else { break }
            found = next.row
            current = next.current
        }
        return found
    }

    private func prompt(_ row: Int) -> VTRowPrompt { screenRow(row).prompt }

    /// `PromptIterator.nextRightDown` without a limit: the first row of the next prompt at or below `from`, and
    /// where to go on from.
    private func nextPromptDown(from: Int) -> (row: Int, current: Int?)? {
        let count = screenRowCount
        var row = from
        while row < count {
            if prompt(row) != .none {
                // Its continuation rows are part of it.
                var end = row + 1
                while end < count {
                    if prompt(end) != .continuation { return (row, end) }
                    end += 1
                }
                return (row, nil)
            }
            row += 1
        }
        return nil
    }

    /// `PromptIterator.nextLeftUp` without a limit: the first row of the prompt at or above `from` (a run of
    /// continuation rows without a prompt row above counts from its first row), and where to go on from.
    private func nextPromptUp(from: Int) -> (row: Int, current: Int?)? {
        var row = from
        while row >= 0 {
            switch prompt(row) {
            case .none:
                row -= 1
            case .prompt:
                return (row, row > 0 ? row - 1 : nil)
            case .continuation:
                var end = row
                var prior = row - 1
                while prior >= 0 {
                    switch prompt(prior) {
                    case .none: return (end, prior)
                    case .continuation: end = prior
                    case .prompt: return (prior, prior > 0 ? prior - 1 : nil)
                    }
                    prior -= 1
                }
                // No rows before (the history was cut off).
                return (row, nil)
            }
        }
        return nil
    }
}
