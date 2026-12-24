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
    /// Claude Code or Antigravity without its input box: a dialog, a menu, or not started yet.
    case dialog
    /// Something else runs in front, or cmds cannot tell (an SSH pane without an agent).
    case unknown

    /// Text can go in without joining, answering or closing anything.
    public var takesText: Bool { self == .empty || self == .suggestion }

    /// - Parameter agent: the agent in front, nil for none.
    /// - Parameter runs: the rows' styles; without them a suggestion counts as typed (the safe side).
    /// - Parameter atEmptyPrompt: a shell is in front and its cursor sits right after the prompt; nil: no shell in front.
    public static func read(agent: AgentKind?, rows: [String], runs: [[StyleRun]]? = nil, atEmptyPrompt: Bool? = nil) -> PaneInputState {
        guard let agent else { return atEmptyPrompt.map { $0 ? .empty : .typed } ?? .unknown }
        let screen = rows.joined(separator: "\n")
        if AgentPromptOptions.asksThePerson(screen: screen) || ScheduleRunTiming.showsChoice(screen: screen) { return .question }
        switch ChatSendGate.verdict(rows: rows, runs: runs, agent: agent) {
        case .question: return .question
        case .typed, .otherMode: return .typed
        case .ready: return showsSuggestion(rows, agent: agent) ? .suggestion : .empty
        // Codex draws no box cmds can be sure of.
        case .notAtPrompt: return agent == .claude || agent == .antigravity ? .dialog : .unknown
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
            case .question: return "the pane shows a question that a person answers; a person can send the answer with --answer"
            case .dialog: return "the agent in this pane shows a dialog or a menu instead of its input box; a person can send to it with --answer"
            case .notEmpty: return "the input holds text that was not sent"
            case .unreadable: return "cmds cannot tell whether the input is empty"
            }
        }
    }

    /// How every refusal's message starts; `cmds send` exits 4 for it.
    public static let messageStart = "not typed ("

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
