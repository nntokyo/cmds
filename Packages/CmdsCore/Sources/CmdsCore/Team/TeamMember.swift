import Foundation

/// The team board (`cmds team`, MCP `team_status`, #839): one entry per agent pane (and, on request, per terminal) for
/// a manager that keeps several panes moving. Design: docs/internals/orchestration-detail.md.

/// What the board knows a member by: the evidence its fields come from. A manager can tell "no error seen" from "errors
/// cannot be seen for this kind" (#841).
public enum MemberKind: String, Codable, Sendable, CaseIterable {
    case claude, codex, antigravity
    /// Another agent CLI, known by its process name (`AgentProcessClassifier.otherAgentName`).
    case agent
    /// A shell, or a program that is not an agent.
    case terminal

    public init(_ agent: AgentKind) {
        switch agent {
        case .claude: self = .claude
        case .codex: self = .codex
        case .antigravity: self = .antigravity
        case .other: self = .agent
        }
    }

    public var isAgent: Bool { self != .terminal }
}

public enum MemberState: String, Codable, Sendable, CaseIterable {
    /// A turn (agent) or a program (terminal) runs.
    case working
    /// The turn is over; a subagent runs.
    case background
    /// A question, a permission prompt or a numbered choice waits (`TeamMember.ask` says which).
    case asks
    /// The last turn ended in an error, or the last command failed.
    case error
    /// Waits for the next instruction.
    case idle
    /// The pane's agent exited; its shell is back.
    case stopped
    /// An account switch moves the pane's session (waiting for idle, quitting or resuming; #858): no instruction is
    /// typed meanwhile, and it is neither idle nor stuck. `TeamMember.switchingTo` names the account.
    case switching
}

/// Which kind of answer a pane that `asks` waits for. Only the user answers a permission prompt; a manager may answer
/// a question. `unknown` counts as `permission` everywhere (docs/internals/orchestration.md, "Permission prompts").
public enum AskKind: String, Codable, Sendable {
    case permission, question, unknown

    /// The safe reading: may anyone but the user answer it?
    public var mayBeAnsweredByAgent: Bool { self == .question }
}

public struct TurnError: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case api, network, login, limit
        /// A terminal's last command exited with `exitCode`.
        case exit
    }

    public var kind: Kind
    public var exitCode: Int?
    /// The line that matched (agents only), at most `TeamBoard.lineLimit` characters: pane text.
    public var line: String?

    public init(kind: Kind, exitCode: Int? = nil, line: String? = nil) {
        self.kind = kind
        self.exitCode = exitCode
        self.line = line
    }

    /// `api`, `exit 1`.
    public var label: String { kind == .exit ? "exit \(exitCode ?? 1)" : kind.rawValue }
}

public struct TeamMember: Codable, Equatable, Sendable {
    public var pane: String
    public var tag: String?
    public var workspace: String
    public var workspaceTitle: String
    public var group: String?
    /// An SSH pane's host: its processes cannot be read.
    public var host: String?
    public var kind: MemberKind
    /// "Claude", "Codex", "Antigravity", "Gemini CLI"; nil for a terminal.
    public var agent: String?
    public var account: String?
    /// While `switching`: the account the session moves to.
    public var switchingTo: String?
    public var state: MemberState
    public var since: Date
    public var error: TurnError?
    public var ask: AskKind?
    public var contextPercent: Double?
    /// At or above Settings › Orchestration's context threshold (#865); nil where the kind reports no figure.
    public var contextHigh: Bool?
    public var costUSD: Double?
    public var limits: [UsageLimit]?
    public var queued: Int
    /// Pane text (the start of the agent's last reply, a title topic, a terminal's title): see `TeamBoard.last`.
    public var last: String?
    /// A terminal's foreground program while one runs (its short name, never its arguments).
    public var program: String?
    public var lastCommand: FinishedCommand?
    /// Simulators and emulators this pane's programs used last and that still run (#861, `DeviceUsers`), by name.
    public var devices: [String]?
    /// Claude Code's question while the pane `asks/question` (#838): what `cmds team answer` needs. Pane text.
    public var question: TeamQuestion?
    /// An agent started on a local model (#1121, `ollama launch`): the model. It uses no account (no limits, no cost).
    /// Added later: absent from older apps' answers.
    public var localModel: String?
    public var isSelf: Bool

    public init(pane: String, tag: String? = nil, workspace: String, workspaceTitle: String, group: String? = nil,
                host: String? = nil, kind: MemberKind, agent: String? = nil, account: String? = nil, switchingTo: String? = nil, state: MemberState,
                since: Date, error: TurnError? = nil, ask: AskKind? = nil, contextPercent: Double? = nil, contextHigh: Bool? = nil,
                costUSD: Double? = nil, limits: [UsageLimit]? = nil, queued: Int = 0, last: String? = nil,
                program: String? = nil, lastCommand: FinishedCommand? = nil, devices: [String]? = nil, isSelf: Bool = false) {
        self.pane = pane
        self.tag = tag
        self.workspace = workspace
        self.workspaceTitle = workspaceTitle
        self.group = group
        self.host = host
        self.kind = kind
        self.agent = agent
        self.account = account
        self.switchingTo = switchingTo
        self.state = state
        self.since = since
        self.error = error
        self.ask = ask
        self.contextPercent = contextPercent
        self.contextHigh = contextHigh
        self.costUSD = costUSD
        self.limits = limits
        self.queued = queued
        self.last = last
        self.program = program
        self.lastCommand = lastCommand
        self.devices = devices
        self.isSelf = isSelf
    }

    /// The same member without anything read from pane text (`last`, the error's line), for callers not allowed it.
    public var withoutPaneText: TeamMember {
        var copy = self
        copy.last = nil
        copy.error?.line = nil
        copy.question = nil
        return copy
    }

    /// `working`, `error/api`, `asks/permission`.
    public var stateLabel: String {
        if isSelf { return "self" }
        if state == .error, let error { return "error/\(error.label)" }
        if state == .asks, let ask { return "asks/\(ask.rawValue)" }
        if state == .switching, let switchingTo { return "switching→\(switchingTo)" }
        return state.rawValue
    }
}

/// A question on an agent's screen (`ClaudeQuestionScreen`), as the board shows it.
public struct TeamQuestion: Codable, Equatable, Sendable {
    public struct Option: Codable, Equatable, Sendable {
        public var number: Int
        public var label: String
    }

    public var heading: String
    public var text: String?
    public var options: [Option]
    /// The option for an answer of one's own ("Type something else"): `team answer --text` types into it.
    public var ownAnswer: Int?
    /// One question with one choice, nothing typed yet: the only form `team answer` takes.
    public var answerable: Bool

    public init(_ screen: ClaudeQuestionScreen) {
        heading = screen.heading
        text = screen.question
        options = screen.options.map { Option(number: $0.number, label: $0.label) }
        ownAnswer = screen.ownAnswerNumber
        answerable = screen.isSimpleChoice
    }
}

public struct TeamBoardInfo: Codable, Sendable {
    public var members: [TeamMember]
    public var at: Date
    /// False when pane text was left out (an MCP caller without Settings › Orchestration's permission).
    public var paneText: Bool

    public init(members: [TeamMember], at: Date, paneText: Bool = true) {
        self.members = members
        self.at = at
        self.paneText = paneText
    }
}
