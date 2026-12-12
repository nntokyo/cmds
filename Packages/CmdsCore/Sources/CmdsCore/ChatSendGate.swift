import Foundation

/// When the chat view (#593) may type into Claude Code in the pane, read off its screen (the live rows at the bottom,
/// with their styles where the engine gives them). Only on positive evidence of Claude Code's idle prompt: anything
/// else on screen (a permission dialog, a picker such as /resume or /model, the history search, an editor it opened,
/// Claude Code still starting) would take the paste or the Return as something else.
public enum ChatSendGate {
    public enum Verdict: Equatable, Sendable {
        /// Claude Code's input box in its normal mode, empty: the message may be pasted.
        case ready
        /// A numbered question (`AgentPromptOptions`): answered with its buttons, nothing else is sent.
        case question(AgentPromptOptions)
        /// The box holds text the person typed in the CLI: a paste would join it.
        case typed
        /// The box is in another mode (`!` runs a shell command, `#` saves to memory, `&`): a message would not be one.
        case otherMode
        /// No input box: a dialog, a menu, a full-screen program, or not started yet.
        case notAtPrompt
    }

    /// Prompt marks of Claude Code's normal input mode.
    static let normalMarks: Set<Character> = ["❯", ">"]

    public static func verdict(rows: [String], runs: [[StyleRun]]? = nil) -> Verdict {
        if let question = AgentPromptOptions.parse(lines: rows) { return .question(question) }
        guard let box = AgentInputBox.claudeBox(rows),
              let mark = rows[box.lowerBound].first(where: { !$0.isWhitespace }) else { return .notAtPrompt }
        guard normalMarks.contains(mark) else { return .otherMode }
        return AgentInputBox.state(rows: rows, runs: runs) == .typed ? .typed : .ready
    }

    /// After the paste, before Return: the box (still in its normal mode, no question shown) holds the pasted text.
    /// Anything else (a permission dialog appeared meanwhile, Claude Code left) leaves the text unsent.
    public static func mayPressReturn(rows: [String], runs: [[StyleRun]]? = nil) -> Bool {
        verdict(rows: rows, runs: runs) == .typed
    }
}
