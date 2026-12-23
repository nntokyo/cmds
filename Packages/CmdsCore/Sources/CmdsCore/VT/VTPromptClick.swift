/// A click in the command line moves the shell's cursor there (`Surface.maybePromptClick`, `Screen.promptClickMove`), when its
/// integration takes that.
extension VTScreen {
    enum PromptClicks: Sendable {
        case none
        /// The shell gets the click, with its row in the terminal or from the prompt on.
        case absolute, relative
        /// Cursor keys, left and right only.
        case arrows
    }

    /// What the shell gets for a click at `point`, a cell of the screen; nil: nothing, the click is not in a command line.
    func promptClick(at point: VTSelection.Point, applicationCursorKeys: Bool) -> [UInt8]? {
        guard promptClicks != .none, cursorIsAtPrompt, point.row < screenRowCount else { return nil }
        var prompt = scrollback.count + cursorRow
        while prompt > 0, rowPrompt(prompt) == .none { prompt -= 1 }
        while prompt > 0, rowPrompt(prompt) == .continuation, rowPrompt(prompt - 1) != .none { prompt -= 1 }
        // One further below is the shell's to judge.
        guard point.row >= prompt else { return nil }
        switch promptClicks {
        case .none: return nil
        case .absolute: return Array("\u{1B}[<0;\(point.column + 1);\(point.row - viewportTop + 1)M".utf8)
        case .relative: return Array("\u{1B}[<0;\(point.column + 1);\(point.row - prompt + 1)M".utf8)
        case .arrows:
            let steps = promptSteps(to: point), key = (applicationCursorKeys ? "\u{1B}O" : "\u{1B}[") + (steps < 0 ? "D" : "C")
            return Array(String(repeating: key, count: abs(steps)).utf8)
        }
    }

    private func isWideTail(_ point: VTSelection.Point) -> Bool {
        let cells = screenRow(point.row).cells
        return point.column > 0 && cells.indices.contains(point.column) && cells[point.column].isWideTail
    }

    /// The characters typed between the cursor and `point`, negative to the left. Only over the rows one line wraps to; past its
    /// end it is the place after the last character. Unlike libghostty's, a wide character is one step.
    private func promptSteps(to point: VTSelection.Point) -> Int {
        let cursor = VTSelection.Point(row: scrollback.count + cursorRow, column: cursorColumn)
        let isOnInput = grid[cursorRow].cells[cursorColumn].semantic == .input
        guard isOnInput || semantic == .input else { return 0 }
        var target = point
        if isWideTail(target) { target.column -= 1 }
        guard target != cursor else { return 0 }

        /// Typed characters of `row` from `first` to `last`.
        func typed(_ row: VTRow, _ first: Int, _ last: Int) -> Int {
            // The blank left where a wide character did not fit is none.
            let last = Self.endsInSpacerHead(row) ? min(last, row.cells.count - 2) : last
            return row.cells.prefix(max(last + 1, 0)).dropFirst(first).count { $0.semantic == .input && !$0.isWideTail }
        }
        var steps = 0, index = cursor.row
        if cursor < target {
            while true {
                let row = screenRow(index), first = index == cursor.row ? cursor.column + 1 : 0
                // A line that wraps is marked only when a prompt does; libghostty stops there.
                if index != cursor.row, row.prompt == .prompt || row.prompt == .none && !row.continues { return steps }
                if index == target.row, row.cells.indices.contains(target.column), row.cells[target.column].semantic == .input {
                    return steps + typed(row, first, target.column)
                }
                steps += typed(row, first, columns - 1)
                guard row.wrapped, index < target.row else { return steps + (!row.wrapped && isOnInput ? 1 : 0) }
                index += 1
            }
        }
        while true {
            let row = screenRow(index), last = index == cursor.row ? cursor.column - 1 : columns - 1
            if index == target.row { return -(steps + typed(row, target.column, last)) }
            steps += typed(row, 0, last)
            guard index > 0, screenRow(index - 1).wrapped else { return -steps }
            index -= 1
        }
    }
}

#if os(macOS)
// macOS only, like VTPTY.
extension VTSession {
    /// A click at `viewport`, which is the shell's only when nothing is selected; whether the shell got it.
    public func promptClick(viewport: VTSelection.Point) -> Bool {
        let bytes: [UInt8]? = withTerminal { terminal in
            guard terminal.behaviour.clickMovesCursor, terminal.screen.selection == nil else { return nil }
            return terminal.screen.promptClick(at: VTSelection.Point(row: terminal.screen.viewportTop + viewport.row, column: viewport.column),
                                               applicationCursorKeys: terminal.applicationCursorKeys)
        }
        guard let bytes else { return false }
        return bytes.isEmpty || send(bytes)
    }
}
#endif
