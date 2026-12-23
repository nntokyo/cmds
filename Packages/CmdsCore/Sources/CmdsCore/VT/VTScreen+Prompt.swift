/// The shell integration's semantic marks (OSC 133) as libghostty keeps them (`Screen.cursorSetSemanticContent`,
/// `Terminal.semanticPrompt`, `cursorIsAtPrompt`) and the prompt state cmds' patch 0003 reads from them
/// (`ghostty_surface_prompt_state`).
extension VTScreen {
    /// What the cursor writes from now on. A prompt marks the cursor's row: `continuation` for `k=c`/`k=s`, a primary
    /// prompt otherwise.
    mutating func setSemantic(_ content: VTSemantic, endsAtEOL: Bool = false, continuation: Bool = false) {
        semantic = content
        semanticEndsAtEOL = content == .input && endsAtEOL
        if content == .prompt { grid[cursorRow].prompt = continuation ? .continuation : .prompt }
    }

    /// OSC 133;C: output starts. A prompt row the cursor is at the start of is being written over (fish has no
    /// continuation prompt marks and turns a new line into output), so it is not a prompt any more.
    mutating func startOutput() {
        setSemantic(.output)
        if grid[cursorRow].prompt != .none, cursorColumn == 0 { grid[cursorRow].prompt = .none }
    }

    /// OSC 133;L (and before A): a new line unless the cursor is at the start of one (the left margin, or column 0
    /// left of it).
    mutating func freshLine() {
        let left = cursorColumn < leftMargin ? 0 : leftMargin
        guard cursorColumn != left else { return }
        carriageReturn()
        newLine()
    }

    /// At a prompt: never on the alternate screen; on a row the integration marked, or while writing a prompt or a
    /// command line.
    var cursorIsAtPrompt: Bool {
        guard !onAlternateScreen else { return false }
        return grid[cursorRow].prompt != .none || semantic != .output
    }

    /// The prompt state at the cursor: at a prompt, in the command line, and the cells of that command line holding
    /// typed text. Rows are counted from the cursor's up to its primary prompt's row (into the history; at most 64
    /// more) and the input rows below it (at most 64). On the cursor's row, text right of an empty cursor cell that
    /// ends in the last two columns is a right prompt (zsh's RPROMPT) and does not count.
    public var shellPromptState: ShellPromptState {
        guard !onAlternateScreen else { return ShellPromptState(atPrompt: false, inInput: false, inputCells: 0) }
        let history = scrollback.count
        func row(_ index: Int) -> VTRow { index < history ? scrollback[index] : grid[index - history] }
        let cursor = history + cursorRow
        var count = 0
        var index = cursor, rowsSeen = 0
        while true {
            let current = row(index)
            count += Self.inputCells(current, cursorColumn: rowsSeen == 0 ? cursorColumn : nil)
            if current.prompt == .prompt || rowsSeen >= 64 || index == 0 { break }
            index -= 1
            rowsSeen += 1
        }
        index = cursor + 1
        rowsSeen = 0
        while index < history + rows {
            let cells = Self.inputCells(row(index), cursorColumn: nil)
            if cells == 0 || rowsSeen >= 64 { break }
            count += cells
            index += 1
            rowsSeen += 1
        }
        return ShellPromptState(atPrompt: cursorIsAtPrompt, inInput: semantic == .input, inputCells: count)
    }

    /// Input cells of `row` holding text other than a space (patch 0003's `promptInputCells`).
    static func inputCells(_ row: VTRow, cursorColumn: Int?) -> Int {
        let cells = row.cells
        var end = cells.count
        if let cursor = cursorColumn, cursor < cells.count, !isTyped(cells[cursor]) {
            var index = cells.count
            while index > cursor + 1 {
                index -= 1
                if isTyped(cells[index]) {
                    if index + 2 >= cells.count { end = cursor + 1 }
                    break
                }
            }
        }
        return cells[0..<end].filter { $0.semantic == .input && isTyped($0) }.count
    }

    private static func isTyped(_ cell: VTCell) -> Bool { !cell.glyph.isEmpty && cell.glyph != VTCellText(" ") }
}
