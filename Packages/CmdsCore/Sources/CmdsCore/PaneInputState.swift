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
        // Two rules in output with a `>` or `#` row between them look like a box. A real one has no question or dialog below it.
        if agent != .codex, let box = AgentInputBox.claudeBox(rows) {
            let below = Array(rows[(box.upperBound + 1)...])
            if AgentPromptOptions.asksThePerson(screen: below.joined(separator: "\n")) { return .question }
            if showsDialog(below, agent: agent) {
                // Or the options themselves stand between the rules, their keys below.
                let options = AgentPromptOptions.optionLine(rows[box.lowerBound]) != nil && AgentPromptOptions.asksThePerson(screen: screen)
                return options ? .question : .dialog
            }
        }
        let listIsText = numberedRowsAreText(rows, agent: agent)
        if !listIsText, AgentPromptOptions.asksThePerson(screen: screen) { return .question }
        // One numbered row is enough only where no input box is.
        if agent != .codex, AgentInputBox.claudeBox(rows) == nil, ScheduleRunTiming.showsChoice(screen: screen) { return .question }
        // Codex marks the chosen row of a list as it marks its input.
        // A menu's keys are below it; above the input they are output.
        if agent == .codex, showsMenuHint(AgentInputBox.codexRow(rows).map { Array(rows[($0 + 1)...]) } ?? rows, agent: agent) { return .dialog }
        switch ChatSendGate.verdict(rows: rows, runs: runs, agent: agent, menus: !listIsText) {
        case .question: return .question
        case .typed, .otherMode: return .typed
        case .ready: return showsSuggestion(rows, agent: agent) ? .suggestion : .empty
        case .notAtPrompt: return showsDialog(rows, agent: agent) ? .dialog : .unknown
        }
    }

    /// The input is on screen, so numbered rows above or in it were sent or are being typed: a menu takes the input's place.
    /// Not for what an agent may answer (`AgentPromptOptions.asksThePerson` alone decides there).
    static func numberedRowsAreText(_ rows: [String], agent: AgentKind) -> Bool {
        if agent == .codex {
            // In a menu the last `›` row is the chosen option.
            return AgentInputBox.codexRow(rows).map {
                AgentPromptOptions.optionLine(rows[$0]) == nil && !showsMenuHint(Array(rows[($0 + 1)...]), agent: agent)
            } ?? false
        }
        guard let box = AgentInputBox.claudeBox(rows) else { return false }
        // A choice drawn between rules like a box says which keys it takes; agy's may not.
        return AgentPromptOptions.optionLine(rows[box.lowerBound]) == nil || (agent == .claude && !showsMenuHint(rows, agent: agent))
    }

    /// The keys a dialog or menu names at its end, also when a narrow pane breaks them over two rows.
    static func showsMenuHint(_ rows: [String], agent: AgentKind) -> Bool {
        let end = rows.filter { !$0.allSatisfy(\.isWhitespace) }.suffix(4).joined().filter { !$0.isWhitespace }.lowercased()
        // agy says "esc to cancel" while it works.
        let hints = ["entertoconfirm", "entertoselect", "entertocontinue", "entertosubmit", "esctoexit", "esctoclose", "esctogoback", "esctodismiss"]
            + (agent == .antigravity ? ["enterconfirm", "enterselect"] : ["esctocancel"])
        return hints.contains { end.contains($0) }
    }

    /// Signs of a dialog, where no input box is found. A missing box alone says little: `claude -p`, an agent still starting,
    /// a status line with rules in it, and an agent that ended on a server all look like that.
    static func showsDialog(_ rows: [String], agent: AgentKind) -> Bool {
        if showsMenuHint(rows, agent: agent) { return true }
        let shown = rows.filter { !$0.allSatisfy(\.isWhitespace) }.suffix(12)
        // A choice without numbers: the marked row some rows below a question, and no rule right above it (that is a box).
        let marks = agent == .antigravity ? "❯›>" : "❯›"
        guard let marked = shown.lastIndex(where: { marks.contains($0.drop { " │┃|".contains($0) }.first ?? " ") }),
              marked > shown.startIndex, !AgentInputBox.isRule(shown[marked - 1]) else { return false }
        return shown[max(shown.startIndex, marked - 5)..<marked].contains { row in
            row.last { !" │┃|".contains($0) }.map { "?？".contains($0) } == true
        }
    }

    /// An agent on the other side of an `ssh` in the pane that reports nothing to cmds: only the screen tells. The input box
    /// of Claude Code (or Antigravity) is proof enough; anything else is `unknown` (a list on a server is not a question).
    public static func readRemote(rows: [String], runs: [[StyleRun]]? = nil) -> PaneInputState {
        guard !boxIsStale(rows) else { return .unknown }
        let state = read(agent: .claude, rows: rows, runs: runs)
        return state.takesText || state == .typed ? state : .unknown
    }

    /// Something was printed below the box since it was drawn: a server's prompt after the agent there was killed. Claude
    /// Code indents what it shows below its box.
    public static func boxIsStale(_ rows: [String]) -> Bool {
        guard let box = AgentInputBox.claudeBox(rows) else { return false }
        let below = rows[(box.upperBound + 1)...]
        if below.contains(where: { $0.first.map { !$0.isWhitespace } == true }) { return true }
        // A prompt that starts with one space (powerline); Claude Code's own rows start with two.
        guard let last = below.last(where: { !$0.allSatisfy(\.isWhitespace) }), !last.hasPrefix("  ") else { return false }
        return last.last { !$0.isWhitespace }.map { "$#❯➜λ»\u{E0B0}".contains($0) } == true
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
        /// The text may come from an agent, but macOS is slow to tell which program sends it (#1301).
        case late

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
            case .late: return "macOS is slow to tell which program sends this, and an agent may not answer a question or a dialog; try again in a moment"
            }
        }
    }

    /// How every refusal's message starts; `cmds send` exits 4 for it.
    public static let messageStart = "not typed ("

    /// Ctrl-C or Esc alone: an agent stops a program in a pane it opened with it, also one that shows a dialog. It never
    /// says yes to anything.
    public static func onlyStops(_ text: String) -> Bool { text == "\u{3}" || text == "\u{1b}" }

    /// Whether the sender may act on a question or dialog. `asked`: it passed `--answer`; an agent never answers for the
    /// person, whatever it asks for. `opener`: an agent that opened the pane.
    public static func mayAnswer(asked: Bool, byAgent: Bool, opener: Bool, text: String) -> Bool {
        asked ? !byAgent : opener && onlyStops(text)
    }

    /// How long after a key press text an input method holds counts while the terminal does not have the keyboard (the person
    /// looks something up in another app). Text left behind for good must not hold the pane for ever.
    static let conversionLeftFor: TimeInterval = 600

    /// `hasKeyboard`: the terminal has the keyboard; `keyAge`: since the last key a person pressed there.
    public static func isConverting(holdsText: Bool, hasKeyboard: Bool, keyAge: TimeInterval?) -> Bool {
        holdsText && (hasKeyboard || keyAge.map { $0 < conversionLeftFor } == true)
    }

    /// After a send the screen needs a moment to show the text: until then the input may only look empty.
    public static let sentTextSettles: TimeInterval = 1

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
