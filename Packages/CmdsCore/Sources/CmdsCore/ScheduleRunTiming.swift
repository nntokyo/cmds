import Foundation

/// When a schedule run may type into its pane, and when it gives up (docs/guide/schedules.md "Safety"). Pure rules,
/// unit-tested; the app's ScheduleRunner builds an `Observation` of the pane on every tick (less often while something
/// stays in the way, `PaneLooks`) and does what `step` says.
///
/// Safety rules kept here:
/// - Shell input only at a settled empty prompt of a shell in the foreground (`PaneReadiness.isShellReady`), with no
///   agent on the terminal.
/// - A prompt goes into Claude Code only when it is idle (`PaneReadiness.isAgentIdle`), into Codex only by the stricter
///   `PaneReadiness.isCodexIdle`; never when it asks for input or permission, shows a choice or its working line, with
///   an account switch in progress or a resume queued, or while its input box holds text a person typed
///   (`AgentInputBox`), and into Claude Code only while its input box is on screen (not a dialog); only into the
///   expected agent and session.
/// - Type once: every typing step moves the run on; nothing is retried.
public enum ScheduleRunTiming {
    /// How often active runs are checked.
    public static let tickInterval: TimeInterval = ClaudeAccountSwitchTiming.tickInterval
    /// How long after a person's last key press nothing is pasted (`Observation.personTyping`, #919).
    public static let personTypingQuiet: TimeInterval = 10
    /// Waiting for a shell prompt.
    public static let shellReadyTimeout: TimeInterval = 60
    /// Waiting for Claude Code to start after its command was typed.
    public static let agentStartTimeout: TimeInterval = 120
    /// Waiting for a busy agent to become idle.
    public static let idleWait: TimeInterval = 30 * 60
    /// A run still waiting for a busy agent this close to its schedule's next firing gives way to it (#728).
    public static let handOverLead: TimeInterval = 5
    /// Waiting for another run to finish with the pane, or for a free run slot (`turnStep`).
    public static let turnWait: TimeInterval = idleWait
    /// A catch-up run waiting for its pane's session to be resumed (after the Mac or cmds restarted).
    public static let resumeWait: TimeInterval = 15 * 60
    /// Waiting for a person to answer what a just started agent asks before its session begins (the folder trust
    /// question after an account switch, a sign-in).
    public static let startDialogWait: TimeInterval = 12 * 3600
    /// How long a run waits for the person to answer the account question while a switch resumes the session.
    public static let accountQuestionWait: TimeInterval = 24 * 3600
    /// Waiting for a limited account's reset.
    public static let accountWait: TimeInterval = 8 * 3600
    /// Waiting to see Claude Code start working after Return.
    public static let confirmTimeout: TimeInterval = 20
    /// The prompt's screen must not change for this long before typing a command.
    public static let shellSettleTime: TimeInterval = PaneReadiness.promptSettleTime
    /// Between pasting a prompt and pressing Return.
    public static let enterDelay: TimeInterval = 0.4
    /// How long Return waits for the input box to hold only the pasted text before the delivery fails (#858).
    public static let returnCheckGrace: TimeInterval = 3
    /// How long Return waits for a paste to be drawn at all (the box still empty) before the delivery fails.
    public static let returnDrawGrace: TimeInterval = 15
    /// After Return, how long a prompt the agent took is watched for Claude Code's failed sign-in answer (in its
    /// transcript) before the run counts as confirmed; seen within about two seconds (#790).
    public static let loginCheckDelay: TimeInterval = 5
    /// A pane the run did not create that runs another program this long is left alone (skipped).
    public static let otherProgramGrace: TimeInterval = 3

    /// How long a run, or a queued line between its paste and Return, waits while macOS is late to tell what runs in the
    /// pane (`Observation.lateFor`, #1311). After that the usual rules decide, and nothing is typed on a late look.
    public static let lateWait: TimeInterval = 60

    /// What keeps the prompt of a run that waits for its agent back (`PaneLooks`). Not what cmds itself is about to end
    /// (a switch, a resume, other typing, the folder trust question it answers).
    public static func obstacle(_ o: Observation) -> PaneLooks.Obstacle {
        guard o.foreground == .agent, !o.accountSwitchInProgress, !o.resumeQueued, !o.otherInputInProgress,
              !o.trustQuestionAnswerable else { return .passing }
        // The Antigravity CLI reports no turns: only its screen tells.
        if o.agent == .claude || o.agent == .codex, o.activity == .busy || o.subagentRunning { return .work }
        return o.choiceOnScreen || o.inputBoxMissing || o.inputHasText || o.personTyping || o.paneAccountLimited
            || o.activity == .needsInput ? .held : .passing
    }

    /// What runs in the foreground of the pane's terminal.
    public typealias Foreground = PaneForeground

    /// What the app sees in the run's pane: the `PaneObservation` every typing check uses (its fields are read and
    /// written as the observation's own, `o.foreground`), plus what only a run looks at.
    @dynamicMemberLookup
    public struct Observation: Equatable, Sendable {
        public var pane = PaneObservation()
        public var paneExists = true
        /// The agent running in the foreground (its process), if known.
        public var agent: AgentKind?
        /// The pane reports usage of that agent (Claude Code's status line, Codex's session file).
        public var agentReported = false
        /// The session id that agent reports in the pane, if any.
        public var sessionID: String?
        /// Without a report: the session the pane remembers, when the agent in the foreground is the process that
        /// reported it (started before its last report). A report that got old drops the usage, not the agent.
        public var rememberedSessionID: String?
        /// The run's account is limited now; `accountFreeIn` is how long until its (or, with `auto`, the earliest)
        /// reset.
        public var accountLimited = false
        public var accountFreeIn: TimeInterval?
        public var accountSwitchInProgress = false
        /// The pane's own Claude account is limited and no switch is moving it (#858); for a run, `accountFreeIn` is
        /// then how long until its reset. A run's own account (for the workspace it opens) is `accountLimited`.
        public var paneAccountLimited = false
        public var resumeQueued = false
        /// The agent shows a choice (a permission prompt, the folder trust question): `showsChoice(screen:)`.
        public var choiceOnScreen = false
        /// The agent the run started asks whether to trust its folder, which another of the person's Claude accounts
        /// trusts (`ClaudeFolderTrust`), and the run has not answered it yet (#775).
        public var trustQuestionAnswerable = false
        /// Claude Code asks what to do with a session of another account (#787).
        public var otherAccountQuestion = false
        /// The pane's account switch is resuming the session (`AccountSwitch.Phase.resuming`, #858): the account
        /// question there is waited through (the person answers it), not a failure.
        public var accountResuming = false
        /// The pane reported a new session id whose transcript is still being checked for being a copy of its
        /// conversation (`SessionLineage`): the run waits rather than skipping it as another session.
        public var lineagePending = false
        /// Claude Code answered the prompt that its sign-in failed (its transcript, since Return, #790).
        public var loginExpiredSinceEnter = false
        /// The agent's working line is on screen (`PaneReadiness.showsWorking`).
        public var workingOnScreen = false
        /// The working agent only repeats a request, with no connection (`AgentTurnError.retrying`, #1481).
        public var noConnection = false
        /// After Return: Claude Code was seen working (busy, or its `UserPromptSubmit` hook).
        public var promptSubmitted = false
        /// After Return of a queued shell command (#841): the shell integration reported a command finished since.
        public var shellCommandSeen = false
        /// The shell in front is the pane's own (the one its terminal started), not a script, a nested or a root shell
        /// started from it (#841).
        public var ownShell = false
        /// The shell's prompt state from its integration (#841); nil: the terminal cannot tell.
        public var shellPrompt: ShellPromptState?
        /// The pane's shell has reported its prompt marks (a finished command, or a prompt now): integration is on.
        public var shellIntegration = false
        /// The agent's input box holds text a person typed (`AgentInputBox.hasTypedText`).
        public var inputHasText = false
        /// A person is typing: an input method holds uncommitted text (not on the screen), or a key was pressed (or
        /// text sent from the iPhone, the menu bar or a chat pane) less than `personTypingQuiet` ago. Nothing is
        /// pasted then, so a paste never lands in the middle of what they write (#919).
        public var personTyping = false
        /// Claude Code's input box is not on screen (`AgentInputBox.State.missing`): it shows a dialog or a question,
        /// which a paste and Return would answer.
        public var inputBoxMissing = false
        /// Something else is typing into the pane: a queued instruction for a schedule run, a schedule run for a
        /// queued instruction (`PaneQueue`).
        public var otherInputInProgress = false
        /// How long ago the agent last showed a dialog in place of its input box while the run waited for it; nil =
        /// never.
        public var sinceStartDialog: TimeInterval?
        /// How long ago the agent last showed a numbered choice while the run waited for it; nil = never. A screen
        /// without a box right after a person answered one is timed from then (#726).
        public var sinceChoice: TimeInterval?
        /// Time left until the schedule's next firing (a recurring schedule); nil = none known.
        public var untilNextRun: TimeInterval?
        /// macOS did not tell in time what runs in the pane (#1291, #1301), and how long that has gone on (`LateSpell`);
        /// nil = it did. What the observation then says about the pane's programs is a guess on the safe side.
        public var lateFor: TimeInterval?
        /// A look since the run or the queued line entered its state was late (`LateSpell.sawLate`).
        public var hadLateLook = false
        /// Late, and not for too long: look again rather than decide.
        public var isLate: Bool { lateFor.map { $0 < ScheduleRunTiming.lateWait } ?? false }

        public init() {}

        public subscript<Value>(dynamicMember keyPath: WritableKeyPath<PaneObservation, Value>) -> Value {
            get { pane[keyPath: keyPath] }
            set { pane[keyPath: keyPath] = newValue }
        }
    }

    /// Since when the looks at a pane have been late without a break (`Observation.lateFor`).
    public struct LateSpell: Equatable, Sendable {
        /// A longer gap between two looks (the Mac slept, the clock was set) starts the spell again.
        public static let longestGap: TimeInterval = 10
        private var since: Date?
        private var last: Date?
        /// Any look so far was late.
        public private(set) var sawLate = false

        public init() {}

        /// Whether to look now: after a late look only once `PaneLooks.interval` is over, since each may hold the main
        /// thread for half a second.
        public func due(at now: Date) -> Bool {
            guard since != nil, let last, now >= last else { return true }
            return now.timeIntervalSince(last) >= PaneLooks.interval
        }

        /// Notes one look; returns how long the spell has lasted, nil when this look was in time.
        public mutating func update(late: Bool, at now: Date) -> TimeInterval? {
            let gap = last.map { now.timeIntervalSince($0) } ?? 0
            last = now
            guard late else {
                since = nil
                return nil
            }
            sawLate = true
            let start = gap < 0 || gap > Self.longestGap ? now : since ?? now
            since = start
            return now.timeIntervalSince(start)
        }
    }

    /// The late looks one action waits out in all (a team answer, #1312), `PaneLooks.interval` each.
    public struct LateBudget: Equatable, Sendable {
        public private(set) var left: Int

        public init(looks: Int = 3) { left = looks }

        /// Notes a late look; false when it was one too many: stop.
        public mutating func spend() -> Bool {
            guard left > 0 else { return false }
            left -= 1
            return true
        }
    }

    /// What the run expects of its pane.
    public struct Expectation: Equatable, Sendable {
        /// The agent the prompt is for; nil = Claude Code, Codex or the Antigravity CLI (`sendText`).
        public var agent: AgentKind?
        /// The session the prompt is for; nil = whatever agent the run started (or the pane runs).
        public var sessionID: String?
        /// The run typed (or a queued resume will type) the command that starts the agent, so it may take
        /// `agentStartTimeout` to appear.
        public var startsAgent: Bool
        /// The run created the pane (else it is the user's pane holding the session).
        public var ownsPane: Bool
        /// The run types into the agent of a pane that offers a session to resume (cmds or the Mac restarted, and the
        /// time passed meanwhile or comes right after): the agent is not running yet, and the run waits `resumeWait`
        /// for it to be resumed.
        public var awaitsResume: Bool
        /// The pane's lineage (`SessionLineage`): Claude Code's copies of `sessionID`, which count as it (runs cmds
        /// makes for its pane after a switch or a restart; refreshed on every step).
        public var lineage: Set<String> = []

        /// Whether a session the pane reports is the one the run is for.
        public func expects(_ id: String) -> Bool {
            id == sessionID || lineage.contains(id)
        }

        public init(agent: AgentKind? = .claude, sessionID: String? = nil, startsAgent: Bool = false, ownsPane: Bool = false,
                    awaitsResume: Bool = false) {
            self.agent = agent
            self.sessionID = sessionID
            self.startsAgent = startsAgent
            self.ownsPane = ownsPane
            self.awaitsResume = awaitsResume
        }
    }

    public enum Step: Equatable, Sendable {
        case wait
        /// The account is free: go on to the pane.
        case proceed
        /// Type the shell command (with Return) now.
        case type
        /// Paste the prompt now.
        case paste
        /// The session to resume already runs in the foreground: no resume command, wait to paste into it.
        case useRunningAgent
        /// Press Return now.
        case enter
        /// Press Return on the folder trust question ("Yes, I trust this folder"), once (#775).
        case answerTrust
        /// The agent is ready, but the pane's Claude account is at its limit and no switch moves it (#858): nothing is
        /// typed. A message for the agent may be kept for the pane (its queue holds it); otherwise the run waits.
        case holdForPaneLimit
        case succeed(ScheduleReason)
        case fail(ScheduleReason)
        case skip(ScheduleReason)
    }

    /// The next step of a run in `state`, which it entered `elapsed` ago.
    public static func step(state: ScheduleRunState, observation o: Observation, elapsed: TimeInterval,
                            expect: Expectation = Expectation()) -> Step {
        let next = usualStep(state: state, observation: o, elapsed: elapsed, expect: expect)
        guard o.paneExists else { return next }
        // A late look between paste and Return left a person time to send or change the pasted text.
        if state == .typing, o.personTyping, o.lateFor != nil || o.hadLateLook { return .fail(.inputChanged) }
        guard o.lateFor != nil else { return next }
        switch state {
        case .waitingForPane, .waitingForAgent, .typing: break
        default: return next
        }
        if o.isLate { return .wait }
        // Late for too long: the run may end or wait by the usual rules, but nothing is typed on such a look.
        switch next {
        case .type: return .fail(.shellNotReady)
        case .paste, .enter, .answerTrust: return .fail(.agentNotRunning)
        default: return next
        }
    }

    /// `step` for a look that was in time.
    private static func usualStep(state: ScheduleRunState, observation o: Observation, elapsed: TimeInterval,
                                  expect: Expectation) -> Step {
        switch state {
        case .waitingForAccount:
            guard o.accountLimited else { return .proceed }
            guard let freeIn = o.accountFreeIn, elapsed + freeIn <= accountWait else { return .fail(.accountStillLimited) }
            return .wait
        case .waitingForPane:
            return shellStep(o, elapsed: elapsed, expect: expect)
        case .waitingForAgent:
            return agentStep(o, elapsed: elapsed, expect: expect)
        case .typing:
            guard o.paneExists else { return .fail(.paneClosed) }
            // Return goes only to the Claude Code that got the paste.
            guard o.foreground == .agent else { return .fail(.agentNotRunning) }
            return elapsed >= enterDelay ? .enter : .wait
        case .confirming:
            // The prompt went in, but Claude Code cannot work on it: its sign-in expired (#790).
            if o.loginExpiredSinceEnter { return .fail(.claudeLoginExpired) }
            if o.promptSubmitted { return elapsed >= loginCheckDelay || !o.paneExists ? .succeed(.confirmed) : .wait }
            return elapsed >= confirmTimeout || !o.paneExists ? .succeed(.unconfirmed) : .wait
        case .succeeded, .failed, .skipped, .missed, .cancelled:
            return .wait
        }
    }

    private static func shellStep(_ o: Observation, elapsed: TimeInterval, expect: Expectation) -> Step {
        guard o.paneExists else { return .fail(.paneClosed) }
        // The session the run would resume is the agent in the foreground (its usage report got old, or it was
        // started by hand): the prompt goes to it, no command is typed.
        if o.foreground == .agent, let expected = expect.sessionID {
            if let wanted = expect.agent, let seen = o.agent, seen != wanted {
                return .skip(wanted == .codex ? .notCodex : .notClaude)
            }
            if let seen = o.sessionID ?? o.rememberedSessionID, expect.expects(seen) { return .useRunningAgent }
            if o.lineagePending { return .wait }
            if o.sessionID != nil { return .skip(.differentSession) }
        }
        // Never type a command into a running agent.
        if o.foreground == .agent || o.agentOnTerminal { return .skip(.agentRunning) }
        let timedOut = elapsed >= shellReadyTimeout
        switch o.foreground {
        case .unknown:
            return timedOut ? .fail(.shellNotReady) : .wait
        case .other:
            if !expect.ownsPane, elapsed >= otherProgramGrace { return .skip(.otherProgram) }
            return timedOut ? (expect.ownsPane ? .fail(.shellNotReady) : .skip(.otherProgram)) : .wait
        case .agent:
            return .skip(.agentRunning)
        case .shell:
            let ready = PaneReadiness.isShellReady(o.pane) && !o.resumeQueued && !o.accountSwitchInProgress
                && !o.otherInputInProgress
            if ready { return .type }
            return timedOut ? (expect.ownsPane ? .fail(.shellNotReady) : .skip(.otherProgram)) : .wait
        }
    }

    private static func agentStep(_ o: Observation, elapsed: TimeInterval, expect: Expectation) -> Step {
        guard o.paneExists else { return .fail(.paneClosed) }
        if let wanted = expect.agent, let seen = o.agent, seen != wanted {
            return .skip(wanted == .codex ? .notCodex : .notClaude)
        }
        let agentUp = o.foreground == .agent
        guard agentUp else {
            // Still starting (or a queued resume has not typed yet).
            if expect.startsAgent || o.resumeQueued {
                return elapsed >= agentStartTimeout ? .fail(.agentDidNotStart) : .wait
            }
            // Right after a restart: the pane's shell is still starting, its session is resumed in a moment (or by
            // the person).
            if expect.awaitsResume, elapsed < resumeWait { return .wait }
            return o.foreground == .shell && !o.agentOnTerminal ? .skip(.agentNotRunning) : .skip(.otherProgram)
        }
        // Only a person can choose there; waiting hours for it skipped every firing in between unnoticed (#787).
        // Told apart from the same words shown as output by the missing input box (#787, review).
        // While a switch resumes the session, the person answers it: the run waits (#858).
        if o.otherAccountQuestion, o.inputBoxMissing, o.agent == .claude || o.agent == nil {
            return o.accountResuming && elapsed < accountQuestionWait ? .wait : .fail(.sessionOfOtherAccount)
        }
        if let expected = expect.sessionID {
            if let seen = o.sessionID ?? o.rememberedSessionID {
                if seen != expected, !expect.expects(seen) {
                    return o.lineagePending ? .wait : .skip(.differentSession)
                }
            } else {
                // Typing only into the session the run is for: wait for Claude Code to report it. It reports nothing
                // while it asks something first (the folder trust question under a new account): a person answers
                // that, and the start is timed from then.
                // The folder trust question under another account, for a folder the person trusted under one of
                // theirs: answered, the start is timed again from the next screen (#775).
                if o.trustQuestionAnswerable, expect.startsAgent { return .answerTrust }
                if o.choiceOnScreen { return elapsed >= startDialogWait ? .fail(.agentDidNotStart) : .wait }
                // No box and no question: most likely a screen cmds cannot read, not one for a person. Waited as long
                // as an idle agent without a box, not hours: the run holds the pane meanwhile (#726).
                if o.inputBoxMissing {
                    return min(elapsed, o.sinceChoice ?? elapsed) >= idleWait ? .fail(.inputBoxNotFound) : .wait
                }
                let waited = min(elapsed, o.sinceStartDialog ?? elapsed)
                return waited >= agentStartTimeout ? .fail(.agentDidNotStart) : .wait
            }
        }
        // The pane's Claude account (or Codex account, #919) is at its limit and no switch moves it (#858): the prompt would only get the limit
        // error. Waited for the switch or the reset within `accountWait`; the schedule's next run takes over when it
        // comes round first. (A message for the agent is kept for the pane instead: its queue holds it the same way.)
        if o.paneAccountLimited, !o.accountSwitchInProgress, o.agent == .claude || o.agent == .codex {
            if !expect.ownsPane, let left = o.untilNextRun, left <= handOverLead, left > -handOverLead {
                return .skip(.accountStillLimited)
            }
            guard let freeIn = o.accountFreeIn, elapsed + freeIn <= accountWait else { return .fail(.accountStillLimited) }
            return .holdForPaneLimit
        }
        let idle: Bool
        switch o.agent {
        case .claude?: idle = PaneReadiness.isAgentIdle(o.pane)
        case .codex?: idle = PaneReadiness.isCodexIdle(o.pane, sessionReported: o.agentReported)
        // The Antigravity CLI reports no turns to cmds: its screen decides (#841), settled, no "esc to cancel".
        case .antigravity?: idle = PaneReadiness.isAntigravityIdle(o.pane)
        // Not known which agent runs: never typed into.
        case .other?, nil: idle = false
        }
        // Idle in every way but the input box: the box decides.
        let otherwiseIdle = idle && o.activity != .needsInput && !o.choiceOnScreen && !o.workingOnScreen
            && !o.accountSwitchInProgress && !o.resumeQueued && !o.inputHasText && !o.personTyping && !o.otherInputInProgress
        if otherwiseIdle, !o.inputBoxMissing { return .paste }
        // The agent is still at work when the schedule comes round again (every 30 minutes into a long job): the next
        // run takes over, this one is skipped. Not a failure, and no "previous run still active" skip after it (#728).
        // Only for a run into an existing pane: a run that opened its own workspace would leave it behind. A firing
        // already passed (the Mac woke up, it is not handled yet) is not one to give way to.
        if !otherwiseIdle, !expect.ownsPane, let left = o.untilNextRun, left <= handOverLead, left > -handOverLead {
            return .skip(.agentBusy)
        }
        guard elapsed >= idleWait else { return .wait }
        // Say what kept the prompt back, so a screen cmds cannot read is not taken for work.
        return .fail(otherwiseIdle ? .inputBoxNotFound : .agentBusy)
    }

    /// Claude Code shows a numbered choice with its selection marker (`❯ 1. Yes`): a permission prompt or a question
    /// such as "Do you trust the files in this folder?". Pasting and Return would answer it, so the run waits.
    /// Some of these raise no `Notification` hook (the trust question comes before any hook runs).
    /// Claude Code hides its input box while it asks: with the box on screen, a numbered line above it is an earlier
    /// prompt shown as `> 1. …`, not a question (#818). Rows in the box and below still count (the safe side: a dialog
    /// drawn between rules like a box, or text typed as `1. …`, keeps cmds from typing).
    public static func showsChoice(screen: String) -> Bool {
        let rows = screen.components(separatedBy: "\n")
        let from = AgentInputBox.claudeBox(rows).map { $0.lowerBound } ?? 0
        return rows[from...].contains { line in
            let trimmed = line.drop { $0 == " " || $0 == "│" || $0 == "┃" || $0 == "|" }
            guard let marker = trimmed.first, marker == "❯" || marker == ">" || marker == "›" else { return false }
            let rest = trimmed.dropFirst().drop { $0 == " " }
            guard let digit = rest.first, digit.isNumber else { return false }
            return rest.dropFirst().hasPrefix(".")
        }
    }

    /// A run whose pane another run is using waits for its turn (two schedules for one pane due in the same minute),
    /// `waited` so far; it is skipped (`paneInUse`) only when the pane stays in use for `turnWait`.
    public static func turnStep(paneInUse: Bool, waited: TimeInterval) -> Step {
        guard paneInUse else { return .proceed }
        return waited >= turnWait ? .skip(.paneInUse) : .wait
    }

    /// A run that would be one too many at work (`inProgress` others are past waiting for their account or turn; at
    /// most `ScheduleLimits.maxActiveRuns`) waits for a free slot: after the Mac was off, every schedule whose time
    /// passed catches up at once, and none of them is dropped for that. Skipped (`tooManyRuns`) after `turnWait`.
    public static func slotStep(inProgress: Int, waited: TimeInterval) -> Step {
        guard inProgress >= ScheduleLimits.maxActiveRuns else { return .proceed }
        return waited >= turnWait ? .skip(.tooManyRuns) : .wait
    }

    public enum SessionPane: Equatable, Sendable {
        case pane(String)
        /// No pane holds the session.
        case none
        /// Several panes hold it and none of them is the schedule's own: the run is skipped (`ambiguousSession`).
        case ambiguous
    }

    /// The pane a `continueSession` run uses. `running`: panes where the agent runs the session now; `remembering`:
    /// other panes that remember or offer it; `preferred`: the schedule's own pane (`ContinueSession.pane`). A pane
    /// running the session wins over one remembering it (never a second copy of a running session); among them the
    /// preferred pane, else the only one.
    public static func sessionPane(preferred: String?, running: [String], remembering: [String]) -> SessionPane {
        for panes in [running, remembering] where !panes.isEmpty {
            if let preferred, panes.contains(preferred) { return .pane(preferred) }
            return panes.count == 1 ? .pane(panes[0]) : .ambiguous
        }
        return .none
    }

    /// The account to wait for with `auto`: none is free; `resets` are the accounts' reset times. nil = no account
    /// frees up within `accountWait` from `now`, so the run is skipped at once.
    public static func autoAccountFreeIn(resets: [Date], now: Date) -> TimeInterval? {
        guard let earliest = resets.min() else { return nil }
        let wait = max(0, earliest.timeIntervalSince(now))
        return wait <= accountWait ? wait : nil
    }

    /// A failure only a person can fix, still the same: told again each time 12 hours more have passed since the
    /// streak began (#801).
    public static func repeatsNotice(run: Date, previous: Date, streakStart: Date, every: TimeInterval = 12 * 3600) -> Bool {
        floor(run.timeIntervalSince(streakStart) / every) > floor(previous.timeIntervalSince(streakStart) / every)
    }
}
