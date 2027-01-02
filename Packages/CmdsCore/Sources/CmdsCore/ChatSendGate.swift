import Foundation

/// When the chat view (#593) may type into the agent in the pane (Claude Code or Codex), read off its screen (the live
/// rows at the bottom, with their styles where the engine gives them). Only on positive evidence of the agent's idle
/// prompt: anything else on screen (a permission dialog, a picker such as /resume or /model, the history search, an
/// editor it opened, the agent still starting) would take the paste or the Return as something else.
public enum ChatSendGate {
    public enum Verdict: Equatable, Sendable {
        /// The agent's input box in its normal mode, empty: the message may be pasted.
        case ready
        /// A numbered question (`AgentPromptOptions`): answered with its buttons, nothing else is sent.
        case question(AgentPromptOptions)
        /// The box holds text the person typed in the CLI: a paste would join it.
        case typed
        /// Claude Code's box is in another mode (`!` runs a shell command, `#` saves to memory, `&`): a message would
        /// not be one.
        case otherMode
        /// No input box: a dialog, a menu, a full-screen program, or not started yet.
        case notAtPrompt
    }

    /// Prompt marks of Claude Code's normal input mode.
    static let normalMarks: Set<Character> = ["❯", ">"]

    /// Characters that switch Claude Code's input to another mode when they start it.
    static let modeCharacters: Set<Character> = ["!", "#", "&"]

    /// agy works on a turn: its last line is "esc to cancel" ("? for shortcuts" at rest).
    public static func antigravityWorking(rows: [String]) -> Bool {
        guard let last = rows.last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else { return false }
        return last.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("esc to cancel")
    }

    /// Codex's own label for a long paste in its input, which it shows in place of the text.
    static let codexPastePlaceholder = "[Pasted Content "

    /// - Parameter codexRows: Codex only: how many of the last non-blank rows its input row is looked for in
    ///   (`AgentInputBox.codexRows`; more while it holds a longer message).
    /// - Parameter columns: the terminal's width (a question wrapped over rows is read whole by it).
    /// - Parameter menus: false: the caller knows that the numbered rows on screen are no question.
    public static func verdict(rows: [String], runs: [[StyleRun]]? = nil, agent: AgentKind = .claude,
                               codexRows: Int? = nil, columns: Int? = nil, menus: Bool = true) -> Verdict {
        let asks = menus && (agent != .codex || codexAsks(rows))
        if asks, let question = AgentPromptOptions.parse(lines: rows, columns: columns) { return .question(question) }
        if agent == .codex {
            // Codex draws no rules around its input; rules on screen mean something else is drawn there.
            guard AgentInputBox.claudeBox(rows) == nil, let row = AgentInputBox.codexRow(rows, window: codexRows ?? AgentInputBox.codexRows) else {
                return .notAtPrompt
            }
            // A dialog marks its chosen row or the field for an answer as Codex marks its input; its keys stand below.
            guard !PaneInputState.showsMenuHint(Array(rows[(row + 1)...]), agent: agent) else { return .notAtPrompt }
            if codexShellMode(rows, below: row) { return .typed }
            return AgentInputBox.containsTypedText(rows[row], runs: runs?[safe: row], skippingMark: true) ? .typed : .ready
        }
        // agy draws its input as Claude Code does: a `>` row between two rules (its hints below them).
        guard agent == .claude || agent == .antigravity, let box = AgentInputBox.claudeBox(rows) else { return .notAtPrompt }
        // Earlier lines scrolled away: the box holds text (its mode cannot be seen; `mayPressReturn`).
        if AgentInputBox.claudeBoxScrolled(rows, box: box) { return .typed }
        guard let mark = rows[box.lowerBound].first(where: { !$0.isWhitespace }) else { return .notAtPrompt }
        guard normalMarks.contains(mark) else { return .otherMode }
        return AgentInputBox.state(rows: rows, runs: runs) == .typed ? .typed : .ready
    }

    /// Codex's shell mode draws `!` in place of `›`, so the `›` row found is one of its history: nothing may be typed or sent, also not
    /// when that row holds the same words (#593).
    private static func codexShellMode(_ rows: [String], below row: Int) -> Bool {
        rows[(row + 1)...].contains { $0.hasPrefix("!") }
    }

    /// Numbered rows are Codex's question when it names its keys below them or they end the screen. Else they are a message, sent or being
    /// typed: Codex's status line stands below its input (#593).
    private static func codexAsks(_ rows: [String]) -> Bool {
        if PaneInputState.showsMenuHint(rows, agent: .codex) { return true }
        return rows.last { !$0.allSatisfy(\.isWhitespace) }.map { AgentPromptOptions.optionLine($0) != nil } ?? false
    }

    /// After the paste, before Return: the box (still in its normal mode, no question shown) holds the pasted text.
    /// Anything else (a permission dialog appeared meanwhile, the agent left) leaves the text unsent. For Codex, whose
    /// input row looks like the `›` rows of its history, the row must also start with the message (or show Codex's
    /// label for a long paste). `columns`: the terminal's width, for the rows a long line wraps onto.
    public static func mayPressReturn(rows: [String], runs: [[StyleRun]]? = nil, agent: AgentKind = .claude,
                                      message: String = "", columns: Int? = nil) -> Bool {
        if agent == .antigravity {
            // Only its own input row holding the message: a dialog that came up meanwhile and draws a `>` row between
            // rules (an approval, a menu) must not get the Return.
            guard verdict(rows: rows, runs: runs, agent: agent) == .typed, !antigravityWorking(rows: rows),
                  let box = AgentInputBox.claudeBox(rows), !AgentInputBox.claudeBoxScrolled(rows, box: box) else { return false }
            let shown = rows[box.lowerBound].drop { $0 == " " }.dropFirst().drop { $0 == " " }
            // A long message: agy shows its last rows under "↑ 4 more lines" (#841). They must be the message's end.
            if shown.hasPrefix("↑"), shown.hasSuffix("more lines") || shown.hasSuffix("more line") {
                let tail = rows[(box.lowerBound + 1)..<box.upperBound].joined()
                let end = squeezed(tail)
                return end.count >= startLength && squeezed(message).hasSuffix(end)
            }
            let first = message.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
            let start = first.trimmingCharacters(in: .whitespaces).prefix(startLength)
            return !start.isEmpty && shown.hasPrefix(start)
        }
        guard agent == .codex else {
            guard verdict(rows: rows, runs: runs, agent: agent) == .typed else { return false }
            // A box scrolled past its first line hides the mode's mark: not for a message that could have switched it.
            if let box = AgentInputBox.claudeBox(rows), AgentInputBox.claudeBoxScrolled(rows, box: box),
               let first = message.first, modeCharacters.contains(first) { return false }
            return true
        }
        // `!` begins a shell command in Codex too.
        guard message.first(where: { !$0.isWhitespace }) != "!" else { return false }
        let window = AgentInputBox.codexRows + max(0, screenRows(of: message, columns: columns) - 1)
        guard verdict(rows: rows, runs: runs, agent: .codex, codexRows: window) == .typed,
              let row = AgentInputBox.codexRow(rows, window: window), !codexShellMode(rows, below: row) else { return false }
        let shown = rows[row].drop { $0 == " " }.dropFirst().drop { $0 == " " }
        if shown.hasPrefix(codexPastePlaceholder) { return true }
        let first = message.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
        let start = first.trimmingCharacters(in: .whitespaces).prefix(startLength)
        return !start.isEmpty && shown.hasPrefix(start)
    }

    /// Rows `message` takes in Codex's input: each line after its two-cell mark, wrapped at `columns` (one row per
    /// line when the width is unknown).
    static func screenRows(of message: String, columns: Int?) -> Int {
        message.split(separator: "\n", omittingEmptySubsequences: false).reduce(0) { total, line in
            guard let columns, columns > 2 else { return total + 1 }
            let width = TerminalCells.width(of: String(line)) + 2
            return total + max(1, (width + columns - 1) / columns)
        }
    }

    /// `text` without its whitespace: a wrapped or indented row compares with the message as typed.
    static func squeezed(_ text: String) -> String { String(text.filter { !$0.isWhitespace }) }

    /// How much of the message's first line must open Codex's input row: short enough to fit a narrow pane's row.
    static let startLength = 16
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
