import Foundation

/// Instructions kept for a pane whose agent is working, typed in when it is free (`cmds queue`, API `queue.*`;
/// docs/guide/queue.md). The app's PaneQueueRunner looks at the pane on every tick and does what
/// `PaneQueueTiming.step` says, which asks the same rules as a schedule run (`ScheduleRunTiming`): never into a
/// working agent, a question, a choice, another program, or an input box that holds text a person typed.
///
/// - One instruction at a time per pane, oldest first; each is typed once and then leaves the queue.
/// - The pane is named by its tag (`ScheduleIDs.paneTagPrefix`, saved with the session), so the queue finds it again
///   after cmds restarts. The file is `pane-queue.json` in the support directory, readable by the user only.
public struct PaneQueue: Codable, Equatable, Sendable {
    public static let fileName = "pane-queue.json"
    public static let currentVersion = 1
    public static let idPrefix = "q"
    /// Instructions waiting for one pane at most, and in all.
    public static let maxPerPane = 20
    public static let maxItems = 200
    /// Outcomes kept for `queue.list`.
    public static let maxRecent = 50

    public struct Item: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        /// The target pane's tag.
        public var paneTag: String
        public var text: String
        public var createdAt: Date
        /// The pane it was sent from (as it was then), if known.
        public var from: String?
        /// A one-line shell command for a terminal pane (#841): typed only at a shell's empty, settled prompt, never into
        /// an agent. An instruction is never typed into a shell.
        public var isShellCommand: Bool
        /// Taken out when not typed by then (`lapsed`), by the clock: also across a quit or while the Mac slept. nil:
        /// it waits (a pane not open: `closedPaneLifetime`).
        public var expiresAt: Date?
        /// Return is pressed for it (saved before the key is sent): never typed again, also when cmds quits before the
        /// agent is seen starting (#1209).
        public internal(set) var enteredAt: Date?

        public init(id: String, paneTag: String, text: String, createdAt: Date, from: String? = nil, shell: Bool = false,
                    expiresAt: Date? = nil) {
            self.id = id
            self.paneTag = paneTag
            self.text = text
            self.createdAt = createdAt
            self.from = from
            isShellCommand = shell
            self.expiresAt = expiresAt
        }

        /// A shell command is saved as `command`, not `text`: cmds before #841 cannot read a file that holds one (it
        /// sets the file aside and starts empty), so it never types the command into an agent as an instruction.
        private enum CodingKeys: String, CodingKey { case id, paneTag, text, command, createdAt, from, expiresAt, enteredAt }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            paneTag = try c.decode(String.self, forKey: .paneTag)
            createdAt = try c.decode(Date.self, forKey: .createdAt)
            from = try c.decodeIfPresent(String.self, forKey: .from)
            expiresAt = try c.decodeIfPresent(Date.self, forKey: .expiresAt)
            enteredAt = try c.decodeIfPresent(Date.self, forKey: .enteredAt)
            if let command = try c.decodeIfPresent(String.self, forKey: .command) {
                text = command
                isShellCommand = true
            } else {
                text = try c.decode(String.self, forKey: .text)
                isShellCommand = false
            }
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encode(paneTag, forKey: .paneTag)
            try c.encode(text, forKey: isShellCommand ? .command : .text)
            try c.encode(createdAt, forKey: .createdAt)
            try c.encodeIfPresent(from, forKey: .from)
            try c.encodeIfPresent(expiresAt, forKey: .expiresAt)
            try c.encodeIfPresent(enteredAt, forKey: .enteredAt)
        }
    }

    /// How an instruction left the queue.
    public enum Outcome: String, Codable, Sendable {
        /// Typed, and the agent was seen starting on it.
        case delivered
        /// Typed with Return; the agent was not seen starting within `ScheduleRunTiming.confirmTimeout`.
        case unconfirmed
        /// Pasted, but the agent left the foreground before Return: nothing more was typed.
        case failed
        case cancelled
    }

    public struct Ended: Codable, Equatable, Sendable {
        public var id: String
        public var paneTag: String
        public var outcome: Outcome
        public var createdAt: Date
        public var endedAt: Date
        /// A shell command that failed after it was pasted (#841): its text may still be on the prompt line, not run.
        /// cmds does not clear it (it may not be cmds' text alone any more).
        public var leftAtPrompt: Bool?

        public init(id: String, paneTag: String, outcome: Outcome, createdAt: Date, endedAt: Date, leftAtPrompt: Bool = false) {
            self.leftAtPrompt = leftAtPrompt ? true : nil
            self.id = id
            self.paneTag = paneTag
            self.outcome = outcome
            self.createdAt = createdAt
            self.endedAt = endedAt
        }
    }

    public enum Problem: Error, Equatable, Sendable {
        case emptyText
        case textTooLong
        case controlCharacters
        /// A slash command an agent would take as pasted text (#895): the reason from `SlashCommands`.
        case pastedCommand(String)
        case paneFull
        case queueFull
        /// The pane runs an agent cmds cannot tell is free (its input box is not read), #919.
        case unsupportedAgent(AgentKind)
        /// Text for the Antigravity CLI that starts with `/`, `@` or `!` (#841): agy opens its command list, file picker or
        /// shell mode there, and Return could pick an entry of it instead of sending the text.
        case antigravityCommand
        /// `ssh` runs in front (#1305): cmds sees neither the agent nor the shell on the other side.
        case remoteProgram
        /// A shell command must be one line (#841).
        case shellLineBreak
        case shellTooLong

        public var message: String {
            switch self {
            case .emptyText: return "the text is empty"
            case .textTooLong: return "the text is longer than \(ScheduleLimits.maxPromptBytes) bytes"
            case .controlCharacters: return "the text has control characters (only line breaks and tabs are allowed)"
            case .pastedCommand(let reason): return reason
            case .paneFull: return "\(PaneQueue.maxPerPane) instructions already wait for this pane"
            case .queueFull: return "\(PaneQueue.maxItems) instructions already wait"
            case .unsupportedAgent(let kind):
                let name = kind == .antigravity ? "Antigravity (agy)" : "this agent (Gemini CLI, Aider, opencode…)"
                return "cmds cannot tell when \(name) is free to take an instruction, so it does not type into it; "
                    + "instructions can be kept for Claude Code, Codex and Antigravity panes"
            case .antigravityCommand:
                return "the Antigravity CLI takes text starting with /, @ or ! as a command, a file or a shell command, "
                    + "and Return could pick from its list instead; start the instruction with a word"
            case .remoteProgram:
                return "ssh runs in this pane, so cmds cannot tell when the agent or shell on the other side is free: the instruction "
                    + "would never be typed, and it is not kept. cmds send --if-empty --enter sends it at once if the input there is empty"
            case .shellLineBreak: return "a shell command is one line (no line breaks or tabs)"
            case .shellTooLong: return "a shell command is at most \(PaneQueue.maxShellCommandLength) characters"
            }
        }
    }

    public var version = PaneQueue.currentVersion
    /// Waiting instructions, oldest first.
    public private(set) var items: [Item] = []
    /// Ended instructions, newest first (never their text).
    public private(set) var recent: [Ended] = []

    public init() {}

    public static func url(supportDirectory: URL = CmdsEnv.supportDirectoryURL()) -> URL {
        supportDirectory.appendingPathComponent(fileName)
    }

    /// A shell command's length at most (characters).
    public static let maxShellCommandLength = 2_000

    /// Why `text` cannot be queued as a shell command (#841); nil when it can: one line, no control characters.
    public static func shellProblem(of text: String) -> Problem? {
        if text.trimmingCharacters(in: .whitespaces).isEmpty { return .emptyText }
        if text.count > maxShellCommandLength { return .shellTooLong }
        if text.unicodeScalars.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "\t" || $0 == "\u{2028}" || $0 == "\u{2029}" }) {
            return .shellLineBreak
        }
        if text.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) { return .controlCharacters }
        return nil
    }

    /// Why `text` cannot be queued; nil when it can. The text is typed as it is, then Return.
    public static func problem(of text: String) -> Problem? {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .emptyText }
        if text.utf8.count > ScheduleLimits.maxPromptBytes { return .textTooLong }
        let allowed: Set<Unicode.Scalar> = ["\n", "\t"]
        if text.unicodeScalars.contains(where: { $0.properties.generalCategory == .control && !allowed.contains($0) }) {
            return .controlCharacters
        }
        if let reason = SlashCommands.pastedCommandProblem(text) { return .pastedCommand(reason) }
        return nil
    }

    @discardableResult
    public mutating func add(text: String, paneTag: String, from: String? = nil, shell: Bool = false, expiresAt: Date? = nil,
                             now: Date) throws -> Item {
        if let problem = shell ? Self.shellProblem(of: text) : Self.problem(of: text) { throw problem }
        guard items.count < Self.maxItems else { throw Problem.queueFull }
        guard items.filter({ $0.paneTag == paneTag }).count < Self.maxPerPane else { throw Problem.paneFull }
        let id = ScheduleIDs.make(prefix: Self.idPrefix, taken: Set(items.map(\.id) + recent.map(\.id)))
        let item = Item(id: id, paneTag: paneTag, text: text, createdAt: now, from: from, shell: shell, expiresAt: expiresAt)
        items.append(item)
        return item
    }

    /// The instruction typed next into the pane with `paneTag`.
    public func head(of paneTag: String) -> Item? {
        items.first { $0.paneTag == paneTag }
    }

    /// 1 for the pane's next instruction, 2 for the one after it…; nil when `id` does not wait.
    public func position(of id: String) -> Int? {
        guard let item = items.first(where: { $0.id == id }) else { return nil }
        return items.filter { $0.paneTag == item.paneTag }.firstIndex { $0.id == id }.map { $0 + 1 }
    }

    /// Tags of the panes something waits for, in the order of their oldest instruction.
    public var paneTags: [String] {
        var seen = Set<String>()
        return items.map(\.paneTag).filter { seen.insert($0).inserted }
    }

    /// How long an instruction waits for a pane that is not open (#919): one whose pane was closed while cmds was not
    /// running, or whose session could not be restored. A pane closed in cmds (also by a replacing workspace import)
    /// takes its instructions with it at once.
    public static let closedPaneLifetime: TimeInterval = 24 * 3600

    /// Instructions for panes that are not open (`isOpen` false for the tag) and were added more than
    /// `closedPaneLifetime` ago.
    public func expired(now: Date, isOpen: (String) -> Bool) -> [Item] {
        items.filter { now.timeIntervalSince($0.createdAt) > Self.closedPaneLifetime && !isOpen($0.paneTag) }
    }

    /// Instructions whose `expiresAt` has come.
    public func lapsed(now: Date) -> [Item] {
        items.filter { $0.expiresAt.map { $0 <= now } == true }
    }

    /// Return is about to be pressed for `id`.
    public mutating func entered(id: String, at now: Date) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].enteredAt = now
    }

    /// After loading: what had its Return before cmds quit is over. Returns those instructions.
    public mutating func endEntered(now: Date) -> [Item] {
        items.filter { $0.enteredAt != nil }.compactMap { end(id: $0.id, .unconfirmed, now: now) }
    }

    /// Takes `id` out of the queue and records how it ended. nil when it does not wait.
    @discardableResult
    public mutating func end(id: String, _ outcome: Outcome, now: Date, leftAtPrompt: Bool = false) -> Item? {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        let item = items.remove(at: index)
        recent.insert(Ended(id: item.id, paneTag: item.paneTag, outcome: outcome, createdAt: item.createdAt, endedAt: now,
                            leftAtPrompt: leftAtPrompt), at: 0)
        if recent.count > Self.maxRecent { recent.removeLast(recent.count - Self.maxRecent) }
        return item
    }

    public static func load(from url: URL) -> StoredFile.LoadResult<PaneQueue> {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return StoredFile.load(PaneQueue.self, from: url, decoder: decoder)
    }

    public func save(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(self).write(to: url, options: [.atomic])
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

/// Why a pane's next instruction is not typed yet (`queue.list`).
public enum PaneQueueHold: String, Codable, Sendable {
    /// The agent is working (or a subagent is, or its screen has not settled yet).
    case busy
    /// The agent has no connection and repeats its request (`AgentTurnError.retrying`, #1481).
    case noConnection
    /// The agent asks for input or permission (its hook says so).
    case needsInput
    /// A numbered choice is on screen (a permission prompt, a question) (#824).
    case choiceOnScreen
    /// Claude Code's input box is not on screen: a dialog, or a screen cmds cannot read (#824).
    case noInputBox
    /// The agent's input box holds text a person typed.
    case typedInput
    /// A shell is in the foreground: no agent runs in the pane.
    case agentNotRunning
    /// Another program is in the foreground, or cmds cannot tell which agent runs.
    case otherProgram
    /// `ssh` came to the front after the instruction was kept (#1305): it goes in only once ssh ends here.
    case remoteProgram
    /// A schedule run uses the pane while its agent does not work, an account switch is in progress or a resume is queued.
    case otherInput
    /// The pane's Claude account (or Codex account, #919) is at its limit and no switch is moving it: the agent could
    /// not answer (#858).
    case accountLimited
    /// No pane has the tag now (closed, or not restored).
    case paneNotFound
    /// A shell command waits: an agent runs in the pane (#841).
    case agentInPane
    /// A shell command waits for the shell's empty, settled prompt (#841).
    case notAtPrompt
    /// A shell command waits: the shell in front is not the pane's own (a script, a nested or root shell), #841.
    case notOwnShell
    /// A shell command waits: the pane's shell does not report its prompt (shell integration is off), #841.
    case noShellIntegration

    public var english: String {
        switch self {
        case .busy: return "the agent is working"
        case .noConnection: return "the agent has no connection and keeps trying"
        case .needsInput: return "the agent asks for input or permission"
        case .choiceOnScreen: return "the agent shows a numbered choice (a permission prompt or a question)"
        case .noInputBox: return "the agent's input box is not on screen (a dialog, or a screen cmds cannot read)"
        case .typedInput: return "a person is typing, or its input box holds typed text"
        case .agentNotRunning: return "no agent runs in the pane"
        case .otherProgram: return "another program runs in the pane"
        case .remoteProgram: return "ssh runs in the pane: the instruction does not reach the other side, it waits until ssh ends"
        case .otherInput: return "a schedule run, account switch or resume is using the pane"
        case .accountLimited: return "the pane's agent account is at its limit (it waits for a switch or the reset)"
        case .paneNotFound: return "the pane is not open"
        case .agentInPane: return "an agent runs in the pane (a shell command waits for its shell)"
        case .notAtPrompt: return "the shell is not at an empty prompt yet"
        case .notOwnShell: return "the shell in front is not the pane's own (a script, a nested or root shell)"
        case .noShellIntegration: return "the pane's shell does not report its prompt (shell integration is off)"
        }
    }
}

/// When a pane's next instruction is typed. Pure rules over `ScheduleRunTiming`; unlike a schedule run, an instruction
/// waits as long as it takes (it never fails for a busy agent) and stays when no agent runs in the pane.
public enum PaneQueueTiming {
    public enum Phase: Equatable, Sendable {
        /// Waiting for the agent to be free.
        case waiting
        /// Pasted; Return follows.
        case typing
        /// Return pressed; watching the agent start.
        case confirming
    }

    public enum Step: Equatable, Sendable {
        case hold(PaneQueueHold)
        /// Paste the text now.
        case paste
        /// Nothing to do on this tick.
        case wait
        /// Press Return now.
        case enter
        case end(PaneQueue.Outcome)
    }

    /// The next step for the pane's head instruction, in `phase` since `elapsed`. `shell`: the item is a shell command
    /// (`shellStep`).
    public static func step(phase: Phase, observation o: ScheduleRunTiming.Observation, elapsed: TimeInterval,
                            shell: Bool = false) -> Step {
        if shell { return shellStep(phase: phase, observation: o, elapsed: elapsed) }
        switch phase {
        case .waiting:
            guard o.paneExists else { return .hold(.paneNotFound) }
            // Not typed into an agent that cannot answer: it waits for a switch or the reset (#858).
            if o.paneAccountLimited, !o.accountSwitchInProgress { return .hold(.accountLimited) }
            // Elapsed 0: an instruction outlasts `ScheduleRunTiming.idleWait`.
            let step = ScheduleRunTiming.step(state: .waitingForAgent, observation: o, elapsed: 0,
                                              expect: ScheduleRunTiming.Expectation(agent: nil))
            return step == .paste ? .paste : .hold(hold(o))
        case .typing:
            switch ScheduleRunTiming.step(state: .typing, observation: o, elapsed: elapsed) {
            case .enter: return .enter
            case .fail: return .end(.failed)
            default: return .wait
            }
        case .confirming:
            switch ScheduleRunTiming.step(state: .confirming, observation: o, elapsed: elapsed) {
            case .succeed(let reason): return .end(reason == .confirmed ? .delivered : .unconfirmed)
            case .fail: return .end(.failed)
            default: return .wait
            }
        }
    }

    /// What `hold` means for the next look at the pane (`PaneLooks`), with the `agent` seen and what it reports.
    public static func obstacle(_ hold: PaneQueueHold, agent: AgentKind?, report: PaneLooks.Report) -> PaneLooks.Obstacle {
        switch hold {
        case .busy, .noConnection:
            // Else a working line on screen, or a screen that has to settle. The Antigravity CLI reports no turns: only its
            // screen tells.
            let works = report.activity == .busy || report.subagentRunning
            return works && (agent == .claude || agent == .codex) ? .work : .passing
        case .needsInput, .choiceOnScreen, .noInputBox, .typedInput, .agentNotRunning, .otherProgram, .remoteProgram,
             .accountLimited, .agentInPane, .notOwnShell, .noShellIntegration: return .held
        case .otherInput, .paneNotFound, .notAtPrompt: return .passing
        }
    }

    /// The agents whose input box cmds reads, so it knows when to type (#919: others are refused at `add`). The
    /// Antigravity CLI by its screen (`ChatSendGate`, #841): its box, and "esc to cancel" while it works.
    public static func typesInto(_ agent: AgentKind) -> Bool { agent == .claude || agent == .codex || agent == .antigravity }
    /// `text` would open one of agy's lists or modes (`PaneQueue.Problem.antigravityCommand`).
    public static func opensAntigravityList(_ text: String) -> Bool {
        text.first { !$0.isWhitespace }.map { "/@!".contains($0) } ?? false
    }
    /// A shell command (#841): pasted only when a shell is in front at an empty prompt that has settled, with no agent
    /// on the terminal and nothing else typing; Return only while the shell is still in front (the runner also checks
    /// that the prompt line ends with the command). Delivered when the shell integration reports a command finished
    /// after Return, or another program came to the front; else unconfirmed after `confirmTimeout`.
    static func shellStep(phase: Phase, observation o: ScheduleRunTiming.Observation, elapsed: TimeInterval) -> Step {
        switch phase {
        case .waiting:
            guard o.paneExists else { return .hold(.paneNotFound) }
            if o.foreground == .agent || o.agentOnTerminal { return .hold(.agentInPane) }
            if o.otherInputInProgress || o.accountSwitchInProgress || o.resumeQueued { return .hold(.otherInput) }
            // Keys or an input method's composition the screen does not show yet.
            if o.personTyping { return .hold(.typedInput) }
            switch o.foreground {
            case .other: return .hold(.otherProgram)
            case .shell:
                // Only the pane's own shell, at a command line the shell itself reported empty: a script waiting in
                // `read`, a root shell or text a person typed can look like a bare prompt on screen.
                guard o.ownShell else { return .hold(.notOwnShell) }
                guard o.shellIntegration else { return .hold(.noShellIntegration) }
                // Settled, but not by the prompt's last character: the shell reported the prompt, whatever it ends in.
                guard o.shellPrompt?.isEmptyCommandLine == true,
                      o.pane.screenUnchangedFor >= PaneReadiness.promptSettleTime else {
                    return .hold(.notAtPrompt)
                }
                return .paste
            case .unknown, .agent: return .hold(.notAtPrompt)
            }
        case .typing:
            if o.isLate, o.paneExists, !o.personTyping { return .wait }
            guard o.paneExists, o.foreground == .shell, o.ownShell, !o.agentOnTerminal,
                  o.shellPrompt?.inInput == true, !o.personTyping else { return .end(.failed) }
            return elapsed >= ScheduleRunTiming.enterDelay ? .enter : .wait
        case .confirming:
            if o.shellCommandSeen || (o.paneExists && o.foreground != .shell && o.foreground != .unknown) {
                return .end(.delivered)
            }
            return elapsed >= ScheduleRunTiming.confirmTimeout || !o.paneExists ? .end(.unconfirmed) : .wait
        }
    }

    /// Why nothing is pasted, most telling reason first.
    public static func hold(_ o: ScheduleRunTiming.Observation) -> PaneQueueHold {
        guard o.foreground == .agent else {
            return o.foreground == .shell && !o.agentOnTerminal ? .agentNotRunning : .otherProgram
        }
        guard o.agent.map(typesInto) ?? false else { return .otherProgram }
        if o.accountSwitchInProgress || o.resumeQueued { return .otherInput }
        // Before a schedule run: that one waits for the agent too, or the agent works on what it sent (#1402).
        if o.activity == .busy || o.workingOnScreen || o.subagentRunning { return o.noConnection ? .noConnection : .busy }
        if o.otherInputInProgress { return .otherInput }
        // The screen first: it is what a person sees, and what tells a misreading apart (#818).
        if o.choiceOnScreen { return .choiceOnScreen }
        if o.inputBoxMissing { return .noInputBox }
        if o.activity == .needsInput { return .needsInput }
        if o.inputHasText || o.personTyping { return .typedInput }
        return .busy
    }
}

/// Result of `queue.list` (`cmds queue list`).
public struct PaneQueueList: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var id: String
        /// The pane now (nil when it is not open) and its workspace's title.
        public var pane: String?
        public var workspaceTitle: String?
        public var text: String
        /// ISO 8601.
        public var createdAt: String
        /// 1 = typed next into its pane.
        public var position: Int
        /// Why the pane's next instruction waits (`PaneQueueHold`); nil while it is being typed, and for the ones behind it.
        public var hold: PaneQueueHold?
        /// A shell command (`--shell`, #841); nil: an instruction for the pane's agent.
        public var shell: Bool?

        public init(id: String, pane: String?, workspaceTitle: String?, text: String, createdAt: String, position: Int,
                    hold: PaneQueueHold?, shell: Bool = false) {
            self.shell = shell ? true : nil
            self.id = id
            self.pane = pane
            self.workspaceTitle = workspaceTitle
            self.text = text
            self.createdAt = createdAt
            self.position = position
            self.hold = hold
        }
    }

    public struct Ended: Codable, Equatable, Sendable {
        public var id: String
        public var pane: String?
        public var outcome: PaneQueue.Outcome
        /// ISO 8601.
        public var endedAt: String
        /// A shell command's text may still be on the prompt line, not run (`PaneQueue.Ended.leftAtPrompt`).
        public var leftAtPrompt: Bool?

        public init(id: String, pane: String?, outcome: PaneQueue.Outcome, endedAt: String, leftAtPrompt: Bool = false) {
            self.leftAtPrompt = leftAtPrompt ? true : nil
            self.id = id
            self.pane = pane
            self.outcome = outcome
            self.endedAt = endedAt
        }
    }

    public var waiting: [Entry]
    public var recent: [Ended]

    public init(waiting: [Entry], recent: [Ended]) {
        self.waiting = waiting
        self.recent = recent
    }
}
