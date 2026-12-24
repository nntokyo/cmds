import Foundation

/// What a terminal pane's input shows, read off its screen without typing anything (#1305): for a script or an agent that
/// wants to send text there (`cmds read --json`, `pane.read_text` with `withInput`), and for the checks of
/// `pane.send_text`. A script used to type a character and look what happened; it landed in a person's text.
public enum PaneInputState: String, Codable, Sendable, CaseIterable {
    /// An empty input box, or a shell's empty prompt.
    case empty
    /// An empty box in which the agent shows a pale suggestion or hint. Typing replaces it.
    case suggestion
    /// Text that was not sent, or a box in another mode (`!`, `#`, `&`), where text means something else.
    case typed
    /// A question only the person answers: a permission prompt or a choice.
    case question
    /// The agent shows a dialog or a menu in place of its input box ("Run anyway?").
    case dialog
    /// Something else runs in front, or cmds cannot tell (an agent still starting, `claude -p`, a server without an agent).
    case unknown

    /// Text can go in without joining, answering or closing anything.
    public var takesText: Bool { self == .empty || self == .suggestion }

    /// - Parameter agent: the agent in front, nil for none.
    /// - Parameter runs: the rows' styles; without them a suggestion counts as typed (the safe side).
    /// - Parameter atEmptyPrompt: a shell in front reports an empty command line; nil: no shell in front, or it reports nothing.
    public static func read(agent: AgentKind?, rows: [String], runs: [[StyleRun]]? = nil, atEmptyPrompt: Bool? = nil) -> PaneInputState {
        guard let agent else { return atEmptyPrompt.map { $0 ? .empty : .typed } ?? .unknown }
        let screen = rows.joined(separator: "\n")
        if AgentPromptOptions.asksThePerson(screen: screen) { return .question }
        // One numbered row is enough only where no input box is: `❯ 1. …` in the box is text somebody typed, and Codex shows
        // earlier messages as `› 1. …`.
        if agent != .codex, AgentInputBox.claudeBox(rows) == nil, ScheduleRunTiming.showsChoice(screen: screen) { return .question }
        switch ChatSendGate.verdict(rows: rows, runs: runs, agent: agent) {
        case .question: return .question
        case .typed, .otherMode: return .typed
        case .ready: return showsSuggestion(rows, agent: agent) ? .suggestion : .empty
        case .notAtPrompt: return showsDialog(rows, agent: agent) ? .dialog : .unknown
        }
    }

    /// Signs of a dialog, where no input box is found. A missing box alone says little: `claude -p`, an agent still starting,
    /// a status line with rules in it, and an agent that ended on a server all look like that.
    static func showsDialog(_ rows: [String], agent: AgentKind) -> Bool {
        let shown = rows.filter { !$0.allSatisfy(\.isWhitespace) }.suffix(12)
        // agy says "esc to cancel" while it works.
        let hints = ["enter to confirm", "enter to select", "enter to continue", "esc to exit", "esc to close", "esc to go back"]
            + (agent == .antigravity ? [] : ["esc to cancel"])
        if shown.contains(where: { row in hints.contains { row.lowercased().contains($0) } }) { return true }
        // A choice without numbers: the marked row some rows below a question, and no rule right above it (that is a box).
        guard let marked = shown.lastIndex(where: { "❯›".contains($0.drop { " │┃|".contains($0) }.first ?? " ") }),
              marked > shown.startIndex, !AgentInputBox.isRule(shown[marked - 1]) else { return false }
        return shown[max(shown.startIndex, marked - 5)..<marked].contains { row in
            row.last { !" │┃|".contains($0) }.map { "?？".contains($0) } == true
        }
    }

    /// An agent on the other side of an `ssh` in the pane that reports nothing to cmds: only the screen tells. The input box
    /// of Claude Code (or Antigravity) is proof enough; anything else is `unknown` (a list on a server is not a question).
    public static func readRemote(rows: [String], runs: [[StyleRun]]? = nil) -> PaneInputState {
        let state = read(agent: .claude, rows: rows, runs: runs)
        return state.takesText || state == .typed ? state : .unknown
    }

    /// Whether the empty box shows any text at all.
    private static func showsSuggestion(_ rows: [String], agent: AgentKind) -> Bool {
        let box: Range<Int>
        if agent == .codex {
            guard let row = AgentInputBox.codexRow(rows) else { return false }
            box = row..<(row + 1)
        } else {
            guard let found = AgentInputBox.claudeBox(rows) else { return false }
            box = found
        }
        return box.contains { AgentInputBox.containsTypedText(rows[$0], runs: nil, skippingMark: $0 == box.lowerBound) }
    }
}

/// Whether text sent from outside (`cmds send`, MCP `terminal_send`) may go into a pane now (#1305). It stays out of a
/// person's way by default and only where typing would surely do harm; `ifEmpty` asks for more.
public enum PaneSendGate {
    public enum Refusal: String, Equatable, Sendable, CaseIterable {
        /// An input method holds text that is not on the screen yet.
        case composing = "converting"
        /// `ifEmpty`: a person pressed a key a moment ago.
        case personTyping = "person-typing"
        /// The agent asks something, or shows a dialog: text would answer or close it.
        case question, dialog
        /// `ifEmpty`: the input is not empty, or cannot be read.
        case notEmpty = "not-empty", unreadable = "unknown"

        /// "not typed (question): …": the word in brackets is for scripts and stays the same.
        public var message: String { "\(PaneSendGate.messageStart)\(rawValue)): \(reason)" }

        private var reason: String {
            switch self {
            case .composing: return "an input method is converting text in this pane"
            case .personTyping: return "someone typed in this pane in the last 10 seconds"
            case .question: return "the pane shows a question that a person answers; a person can answer it with --answer"
            case .dialog: return "the agent in this pane shows a dialog or a menu instead of its input box; a person can send to it with --answer"
            case .notEmpty: return "the input holds text that was not sent"
            case .unreadable: return "cmds cannot tell whether the input is empty"
            }
        }
    }

    /// How every refusal's message starts; `cmds send` exits 4 for it.
    public static let messageStart = "not typed ("

    /// Ctrl-C or Esc alone: an agent stops a program in a pane it opened with it, also one that shows a dialog. It never
    /// says yes to anything.
    public static func onlyStops(_ text: String) -> Bool { text == "\u{3}" || text == "\u{1b}" }

    /// - Parameter answer: the sender means to answer the question or act on the dialog.
    public static func refusal(state: PaneInputState, composing: Bool, personTyping: Bool, ifEmpty: Bool, answer: Bool) -> Refusal? {
        if composing { return .composing }
        if !answer {
            if state == .question { return .question }
            if state == .dialog { return .dialog }
        }
        guard ifEmpty else { return nil }
        if personTyping { return .personTyping }
        if state == .unknown { return .unreadable }
        return state.takesText ? nil : .notEmpty
    }
}
