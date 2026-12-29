import AppKit
import CmdsCore

/// A run in progress (`ScheduleRunner.active`).
@MainActor
final class ActiveScheduleRun {
    /// What is left to type: a shell command (at an empty prompt), then a prompt (into an idle agent).
    enum Stage {
        /// `resume`: the session to record in the pane once its resume command is typed.
        case shell(command: String, resume: AgentSession?)
        case agent(prompt: String)
    }

    var record: ScheduleRun
    /// The schedule as it was when the run started.
    let schedule: Schedule
    var stateSince: Date
    var stages: [Stage] = []
    var expect = ScheduleRunTiming.Expectation()
    /// `startWorkspace` with `account: auto` (the account is chosen when the run gets past waitingForAccount).
    var automaticAccount = false
    /// The pane's screen and since when it has looked like that (reset on every state change).
    var screen = ScreenStability()
    /// Since when macOS has been late to tell what runs in the pane (#1311).
    var late = ScheduleRunTiming.LateSpell()
    /// The prompt waits for an input box that is not found (#1320).
    var boxMissing = false
    var enterAt: Date?
    /// The prompt pasted and not yet sent, and since when Return waits for the box to hold only it (#858).
    var pasted: String?
    var returnHeldSince: Date?
    /// The transcript of the Claude Code session the prompt went to, once found (#790).
    var transcriptPath: String?
    /// Since when the run waits for another run to finish with its pane (`ScheduleRunner.claim`).
    var turnSince: Date?
    /// When the agent last showed a dialog in place of its input box while the run waited for it.
    var startDialogAt: Date?
    /// When the agent last showed a numbered choice while the run waited for it (#726).
    var choiceAt: Date?
    /// Whether the folder trust question on screen is one to answer (#775), worked out when it first shows, so the
    /// accounts' `.claude.json` files are read once per run.
    var trustAnswerable: Bool?
    /// Where the session was resumed (`AgentResume.placed`, which reads its transcript): looked up once, when the question shows.
    var trustFolder: String?
    /// Returns pressed on it, and when last: a Return lost while Claude Code was not reading yet is tried once more.
    var trustAnswers = 0
    /// The run waited because its pane's Claude account was limited (#858).
    var heldByPaneLimit = false
    /// The run offered its message to the pane's queue because of that limit (once).
    var triedKeepForPaneLimit = false
    var trustAnsweredAt: Date?
    /// When its pane is looked at again while the run waits for the agent.
    var looks = PaneLooks()

    init(record: ScheduleRun, schedule: Schedule, now: Date) {
        self.record = record
        self.schedule = schedule
        stateSince = now
    }
}

/// Driving runs: `ScheduleRunTiming.step` decides from an `Observation` of the pane; this file only looks and types.
/// How each action begins: startWorkspace below, `continueSession` in ScheduleRunner+ContinueSession.swift, `sendText`
/// in ScheduleRunner+SendText.swift.
extension ScheduleRunner {
    // MARK: Starting

    @discardableResult
    func startRun(_ schedule: Schedule, cause: ScheduleRun.Cause, dueAt: Date) -> ScheduleRun {
        if let refusal = refusal(of: schedule) {
            let record = recordEndedRun(of: schedule, cause: cause, dueAt: dueAt,
                                        state: refusal == .invalidSchedule ? .failed : .skipped, reason: refusal, notify: true)
            log(record)
            return record
        }
        let now = now()
        let record = ScheduleRun(id: newRunID(), scheduleID: schedule.id, scheduleName: schedule.name, cause: cause,
                                 dueAt: dueAt, startedAt: now, state: .waitingForAccount)
        let run = ActiveScheduleRun(record: record, schedule: schedule, now: now)
        run.record.account = runAccount(run)
        active.append(run)
        log(run.record)
        emit(.run(run.record))
        step(run, now: now)
        startTickTimerIfNeeded()
        return run.record
    }

    /// Why a run of `schedule` does not start: one active run per schedule (a schedule never runs twice at once), a
    /// valid schedule. More runs than `maxActiveRuns` wait for a slot in `begin`; only beyond one per schedule
    /// (`maxStoredSchedules`: Run Now works on a schedule that is off, #740) is a run refused.
    private func refusal(of schedule: Schedule) -> ScheduleReason? {
        if active.contains(where: { $0.record.scheduleID == schedule.id }) { return .previousRunActive }
        if active.count >= ScheduleLimits.maxStoredSchedules + ScheduleLimits.maxActiveRuns { return .tooManyRuns }
        return ScheduleValidation.problems(schedule.draft).isEmpty ? nil : .invalidSchedule
    }

    /// The account the run uses (and waits for): the action's, else the limit trigger's, else (Claude Code
    /// continueSession) the session's. A Codex session has none.
    private func runAccount(_ run: ActiveScheduleRun) -> String? {
        var triggerAccount: String?
        if case .limitReset(let account, _, _) = run.schedule.trigger { triggerAccount = account }
        switch run.schedule.action {
        case .startWorkspace(let action):
            run.automaticAccount = action.account?.lowercased() == ClaudeAccounts.automatic
            return run.automaticAccount ? nil : action.account
        case .continueSession(let action):
            guard action.agent == .claude else { return nil }
            if let account = action.account { return account }
            // "When work resets": the session continues under work (if it moved to another account, it is skipped).
            if let triggerAccount { return triggerAccount }
            // Its pane only (#858): the session may run there as Claude Code's copy under the new account, while the
            // history still names the old one, whose limit could keep the run waiting for hours.
            if action.ownPaneOnly { return ownPane(action)?.claudeAccount }
            switch sessionPane(action) {
            case .pane(let pane):
                return pane.claudeAccount ?? sessionRecord(action.sessionID, agent: .claude, in: pane)?.account
            case .none:
                // Resumed in a new workspace under the account Recent Sessions remembers (#777): waited for, checked.
                return controller.agentHistory.local(.claude, id: action.sessionID)?.account
            case .ambiguous:
                return nil
            }
        case .sendText:
            // "When work resets": waits until it has.
            return triggerAccount
        }
    }

    func startTickTimerIfNeeded() {
        guard tickTimer == nil, !active.isEmpty else { return }
        let timer = Timer(timeInterval: ScheduleRunTiming.tickInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        tickTimer = timer
    }

    private func tick() {
        let now = now()
        for run in active { step(run, now: now) }
        continueAfterRestart()  // sessions waiting for a free run slot
        let boxless = active.filter { $0.record.state == .waitingForAgent && $0.boxMissing }.compactMap(\.record.pane)
        controller.inputBoxMissing(in: Set(boxless), for: .schedule, now: now)
        if active.isEmpty {
            tickTimer?.invalidate()
            tickTimer = nil
        }
    }

    // MARK: Stepping

    private func step(_ run: ActiveScheduleRun, now: Date) {
        guard active.contains(where: { $0 === run }) else { return }
        yieldToQueuedResume(run, now: now)
        // The agent's start is timed from its turn (#1357).
        if run.record.state == .waitingForAgent, let pane = run.record.pane, controller.resumeTurns.isHeld(pane) { run.stateSince = now }
        let report = run.record.pane.flatMap(controller.pane(id:))?.looksReport ?? PaneLooks.Report()
        guard run.looks.due(at: now, report: report) else { return }
        let observation = observe(run, now: now)
        run.looks.looked(at: now, report: report,
                         saw: observation.lateFor != nil ? .late : run.record.state == .waitingForAgent ? ScheduleRunTiming.obstacle(observation) : .passing)
        let decision = ScheduleRunTiming.step(state: run.record.state, observation: observation,
                                              elapsed: now.timeIntervalSince(run.stateSince), expect: run.expect)
        // The pane's account is at its limit (held, too long to wait, or handed over): a message for the agent waits in
        // the pane's queue instead, which holds it until a switch or the reset, however long (#858). Tried once (a full
        // queue leaves the run to its own rules).
        let stoppedByPaneLimit = decision == .holdForPaneLimit || (observation.paneAccountLimited
            && (decision == .fail(.accountStillLimited) || decision == .skip(.accountStillLimited)))
        if stoppedByPaneLimit, !run.triedKeepForPaneLimit {
            run.triedKeepForPaneLimit = true
            if keepForPane(run) { return }
        }
        if decision != .holdForPaneLimit, run.heldByPaneLimit {
            // The switch moved the pane, or the limit reset: the waits for the agent are timed from now, and the next
            // tick decides with them (this decision used the time held, #858).
            run.heldByPaneLimit = false
            run.stateSince = now
            run.looks.reset()
            return
        }
        switch decision {
        case .holdForPaneLimit:
            run.heldByPaneLimit = true
        case .wait:
            return
        case .proceed:
            begin(run, now: now)
        case .type:
            typeCommand(run, now: now)
        case .paste:
            pastePrompt(run, now: now)
            if let pane = run.record.pane { controller.inputBoxTyped(paneID: pane) }
        case .useRunningAgent:
            // No resume command: the session runs in the pane already (#45 phase 5).
            run.stages.removeFirst()
            run.expect.startsAgent = false
            scheduleLog.info("run \(run.record.id, privacy: .public): the session already runs in the pane, no resume typed")
            move(run, to: .waitingForAgent, now: now)
        case .enter:
            pressReturn(run, agent: observation.agent, now: now)
        case .answerTrust:
            answerTrust(run, now: now)
        case .succeed(let reason):
            finish(run, .succeeded, reason)
        case .fail(let reason):
            // `auto`: no account frees up in time.
            // (Not when only the pane's account is limited, #858.)
            if reason == .accountStillLimited, run.automaticAccount, run.record.state == .waitingForAccount {
                return finish(run, .skipped, .allAccountsLimited)
            }
            if reason == .agentBusy, keepForPane(run) { return }
            finish(run, .failed, reason)
        case .skip(let reason):
            if reason == .agentRunning {
                // What was seen, to tell why (ids and flags only).
                scheduleLog.info("run \(run.record.id, privacy: .public) skipped: agent \(observation.agent?.rawValue ?? "-", privacy: .public) reported \(observation.sessionID != nil) remembered \(observation.rememberedSessionID != nil) expected \(run.expect.sessionID != nil)")
            }
            finish(run, .skipped, reason)
        }
    }

    /// Before typing the resume into a pane, a resume the user queued meanwhile does it instead.
    private func yieldToQueuedResume(_ run: ActiveScheduleRun, now: Date) {
        guard run.record.state == .waitingForPane, case .shell(_, let resume?)? = run.stages.first,
              let pane = run.record.pane.flatMap(controller.pane(id:)), pane.resumeRequestedAt != nil,
              pane.resumeOffer?.sessionID == resume.sessionID else { return }
        run.stages.removeFirst()
        run.expect.startsAgent = true
        move(run, to: .waitingForAgent, now: now)
    }

    func move(_ run: ActiveScheduleRun, to state: ScheduleRunState, now: Date) {
        run.record.state = state
        run.stateSince = now
        run.screen.reset()
        run.looks.reset()
        run.late = ScheduleRunTiming.LateSpell()
        run.startDialogAt = nil
        run.choiceAt = nil
        log(run.record)
        emit(.run(run.record))
    }

    /// What the run's pane shows now (or, while waiting for an account, whether it is free).
    private func observe(_ run: ActiveScheduleRun, now: Date) -> ScheduleRunTiming.Observation {
        var o = ScheduleRunTiming.Observation()
        if run.record.state == .waitingForAccount {
            observeAccount(run, into: &o, now: now)
            return o
        }
        guard let paneID = run.record.pane, let pane = controller.pane(id: paneID), !pane.isClosing,
              let terminal = pane.terminal else {
            o.paneExists = false
            return o
        }
        let waitsToType = run.record.state == .waitingForPane || run.record.state == .waitingForAgent
        o = pane.typingObservation(terminal, stability: &run.screen, late: &run.late, checksAgentOnTerminal: waitsToType,
                                   enterAt: run.enterAt, now: now)
        // An instruction kept for the pane is being typed (`PaneQueueRunner`): wait for it.
        o.otherInputInProgress = controller.paneQueue.isTyping(in: pane)
        // The pane's Claude account is at its limit and no switch moves it (#858), or its Codex account (#919).
        if run.record.state == .waitingForAgent, o.agent == .claude, let limit = controller.paneAccountLimit(pane, now: now) {
            o.paneAccountLimited = true
            o.accountFreeIn = limit.resetsAt.timeIntervalSince(now)
        } else if run.record.state == .waitingForAgent, o.agent == .codex, let blocked = controller.paneCodexLimit(pane, now: now) {
            // The same for a Codex pane whose account has used up its limit (#919); no reset time: the run fails.
            o.paneAccountLimited = true
            o.accountFreeIn = blocked.blocked.resetsAt?.timeIntervalSince(now)
        }
        run.boxMissing = InputBoxWait.isMissing(o, before: run.boxMissing)
        if run.record.state == .waitingForAgent, o.foreground == .agent, o.choiceOnScreen || o.inputBoxMissing {
            run.startDialogAt = now
            if o.choiceOnScreen { run.choiceAt = now }
        }
        o.trustQuestionAnswerable = o.choiceOnScreen && trustQuestionAnswerable(run, pane: pane, terminal: terminal, now: now)
        // A failed sign-in is told by the transcript, not the screen (wrapped, scrolled or quoted lines, #790).
        if run.record.state == .confirming, o.agent == .claude, let enterAt = run.enterAt, let session = pane.agentSession {
            if run.transcriptPath == nil {
                run.transcriptPath = ClaudeTurnState.transcriptPath(sessionID: session.sessionID, configDir: session.configDir)
            }
            o.loginExpiredSinceEnter = run.transcriptPath.map {
                ClaudeTurnState.authenticationFailed(path: $0, since: enterAt.addingTimeInterval(-1))
            } ?? false
        }
        // Not a numbered choice: told by its text (#787).
        o.otherAccountQuestion = waitsToType && o.foreground == .agent
            && ClaudeFolderTrust.otherAccountQuestion(screen: terminal.visibleText())
        // A switch resuming the session, and Claude Code's copies of it in the pane (#858).
        o.accountResuming = pane.accountSwitch?.isResuming == true
        if case .continueSession(let action) = run.schedule.action, action.ownPaneOnly {
            run.expect.lineage = Set(pane.sessionLineage)
            o.lineagePending = pane.lineageCheck != nil
        }
        o.sinceStartDialog = run.startDialogAt.map { now.timeIntervalSince($0) }
        o.sinceChoice = run.choiceAt.map { now.timeIntervalSince($0) }
        o.untilNextRun = schedules.first { $0.id == run.schedule.id && $0.enabled }?.nextFireAt
            .map { $0.timeIntervalSince(now) }
        return o
    }

    private func observeAccount(_ run: ActiveScheduleRun, into o: inout ScheduleRunTiming.Observation, now: Date) {
        if case .codexLimitReset = run.schedule.trigger {
            // Codex is still limited (a later reset was seen meanwhile): wait for it.
            guard let reset = codexLimits?.exhaustedReset, reset > now else { return }
            o.accountLimited = true
            o.accountFreeIn = reset.timeIntervalSince(now)
            return
        }
        let accounts = controller.claudeAccounts.accounts
        if run.automaticAccount {
            guard ClaudeAccounts.firstAvailable(in: accounts, now: now) == nil else { return }
            o.accountLimited = true
            o.accountFreeIn = ScheduleRunTiming.autoAccountFreeIn(resets: accounts.compactMap { $0.limit?.resetsAt }, now: now)
            return
        }
        guard let name = run.record.account, let account = accounts.first(where: { $0.hasName(name) }),
              let limit = account.limit, limit.isActive(at: now) else { return }
        o.accountLimited = true
        o.accountFreeIn = limit.resetsAt.timeIntervalSince(now)
    }

    // MARK: Actions

    /// The account is free: open the workspace, or find the session's pane.
    private func begin(_ run: ActiveScheduleRun, now: Date) {
        // At most `maxActiveRuns` at work: the others wait here, in the order they started.
        let inProgress = active.filter { $0 !== run && $0.record.state != .waitingForAccount }.count
        switch ScheduleRunTiming.slotStep(inProgress: inProgress, waited: now.timeIntervalSince(run.turnSince ?? now)) {
        case .proceed: break
        case .wait:
            if run.turnSince == nil { run.turnSince = now }
            return
        default: return finish(run, .skipped, .tooManyRuns)
        }
        let accounts = controller.claudeAccounts.accounts
        if run.automaticAccount {
            guard let account = ClaudeAccounts.firstAvailable(in: accounts, now: now) else {
                return finish(run, .skipped, .allAccountsLimited)
            }
            run.record.account = account.name
        } else if let name = run.record.account, !accounts.contains(where: { $0.hasName(name) }) {
            // The run's account was removed (a session's own account that is not one of the user's accounts is fine).
            if run.accountIsRequired { return finish(run, .failed, .accountRemoved) }
            run.record.account = nil
        }
        let account = run.record.account.flatMap { name in accounts.first { $0.hasName(name) } }
        switch run.schedule.action {
        case .startWorkspace(let action):
            guard let cwd = existingFolder(action.cwd) else { return finish(run, .failed, .folderMissing) }
            openWorkspace(for: run, title: action.title ?? run.schedule.name, cwd: cwd, account: account)
            // In its group (#543); a name the sidebar would refuse leaves it without one (the editor checks it).
            if let group = action.group, let id = run.record.workspace { try? controller.setGroup(group, for: [id]) }
            guard let command = action.command else { return finish(run, .succeeded, .workspaceOpened) }
            plan(run, [.shell(command: command, resume: nil)] + (action.prompt.map { [.agent(prompt: $0)] } ?? []),
                 expect: ScheduleRunTiming.Expectation(sessionID: nil, startsAgent: true, ownsPane: true), now: now)
        case .continueSession(let action):
            beginContinue(run, action, account: account, now: now)
        case .sendText(let action):
            beginSend(run, action, now: now)
        }
    }

    /// What the run types, in order, and what it expects of its pane: it waits for an empty shell prompt when the first
    /// stage is a command, else for the agent.
    func plan(_ run: ActiveScheduleRun, _ stages: [ActiveScheduleRun.Stage], expect: ScheduleRunTiming.Expectation, now: Date) {
        run.stages = stages
        run.expect = expect
        if case .shell? = stages.first {
            move(run, to: .waitingForPane, now: now)
        } else {
            move(run, to: .waitingForAgent, now: now)
        }
    }

    /// The run uses `pane` (an existing pane: a `sendText` target, the pane holding a session). False while another
    /// active run uses it: the run stays as it is and `begin` asks again on the next tick, so runs for one pane go
    /// one after another in the order they started (a waiting run has no pane yet, so it holds none); it is skipped
    /// only when the pane stays in use for `ScheduleRunTiming.turnWait`.
    func claim(_ pane: Pane, for run: ActiveScheduleRun) -> Bool {
        let now = now()
        let inUse = active.contains { $0 !== run && $0.record.pane == pane.id }
        switch ScheduleRunTiming.turnStep(paneInUse: inUse, waited: now.timeIntervalSince(run.turnSince ?? now)) {
        case .proceed:
            run.record.workspace = pane.workspaceID
            run.record.pane = pane.id
            return true
        case .wait:
            if run.turnSince == nil {
                run.turnSince = now
                scheduleLog.info("run \(run.record.id, privacy: .public) waits for its turn in pane \(pane.id, privacy: .public)")
            }
            return false
        default:
            run.record.workspace = pane.workspaceID
            run.record.pane = pane.id
            finish(run, .skipped, .paneInUse)
            return false
        }
    }

    /// A new background workspace for the run (never selected; the keyboard stays where it is); its pane is the run's.
    func openWorkspace(for run: ActiveScheduleRun, title: String, cwd: String, account: ClaudeAccount?) {
        let info = controller.createWorkspace(title: title, cwd: cwd, account: account, select: false)
        run.record.workspace = info.id
        run.record.pane = info.panes.first?.id
    }

    /// Types the stage's command once. The run moves on whatever happens next: nothing is typed twice.
    private func typeCommand(_ run: ActiveScheduleRun, now: Date) {
        guard case .shell(let command, let resume)? = run.stages.first,
              let pane = run.record.pane.flatMap(controller.pane(id:)), let terminal = pane.terminal else {
            return finish(run, .failed, .paneClosed)
        }
        run.stages.removeFirst()
        if let resume {
            // The resume banner must not type it as well; the pane now holds this session (under the run's account).
            if pane.resumeOffer != nil { controller.clearResumeOffer(pane) }
            pane.agentSession = resume
            pane.resumedSessionID = resume.sessionID
            if let name = resume.account { pane.claudeAccount = name }
            controller.scheduleSave()
        }
        terminal.typeText(AppController.testClaudeLine(command) + "\r")
        guard !run.stages.isEmpty else { return finish(run, .succeeded, .commandTyped) }
        move(run, to: .waitingForAgent, now: now)
    }

    private func pastePrompt(_ run: ActiveScheduleRun, now: Date) {
        guard case .agent(let prompt)? = run.stages.first, let terminal = terminal(of: run) else {
            return finish(run, .failed, .paneClosed)
        }
        run.stages.removeFirst()
        // One paste (bracketed when Claude Code asks for it), so line breaks stay in the prompt; Return follows.
        // `sendText` would turn each line break into Return and send the prompt in pieces (#762).
        terminal.pastePrompt(prompt)
        run.pasted = prompt
        move(run, to: .typing, now: now)
    }

    private func pressReturn(_ run: ActiveScheduleRun, agent: AgentKind?, now: Date) {
        guard let terminal = terminal(of: run) else { return finish(run, .failed, .paneClosed) }
        // Read the box again (#858): text a resumed agent put back, or a person typed, after the paste would be sent
        // with it. A few seconds for the screen to settle, then the run fails with the text left in place.
        if let pasted = run.pasted, case let check = terminal.returnCheck(after: pasted, agent: agent), !check.go {
            let since = run.returnHeldSince ?? now
            run.returnHeldSince = since
            if now.timeIntervalSince(since) < check.grace { return }
            scheduleLog.notice("run \(run.record.id, privacy: .public): input box changed before Return, not sent")
            return finish(run, .failed, .inputChanged)
        }
        run.pasted = nil
        terminal.sendText("\r")
        run.enterAt = now
        move(run, to: .confirming, now: now)
    }

    /// The folder trust question of an agent the run started under an account, for a folder another of the
    /// person's accounts trusts (#775): Return on "Yes, I trust this folder", the option shown selected. Once per run;
    /// the start is timed again from now.
    private func answerTrust(_ run: ActiveScheduleRun, now: Date) {
        guard let terminal = terminal(of: run) else { return finish(run, .failed, .paneClosed) }
        terminal.sendText("\r")
        run.trustAnswers += 1
        run.trustAnsweredAt = now
        scheduleLog.info("run \(run.record.id, privacy: .public): answered the folder trust question (trusted under another account)")
        // The start is timed again from the answer (no new state: the history keeps one record).
        run.stateSince = now
        run.startDialogAt = nil
        run.choiceAt = nil
        run.screen.reset()
    }

    /// Whether the run may answer the trust question on the pane's screen: it started the agent of the run's session,
    /// the question names the session's folder, the agent's account does not trust it and another account does. At
    /// most twice, 5 s apart. Reads the accounts' `.claude.json` once, when the question first shows.
    private func trustQuestionAnswerable(_ run: ActiveScheduleRun, pane: Pane, terminal: TerminalSurface, now: Date) -> Bool {
        guard run.record.state == .waitingForAgent, run.expect.startsAgent, run.expect.agent == .claude,
              run.trustAnswerable != false, run.trustAnswers < 2,
              run.trustAnsweredAt.map({ now.timeIntervalSince($0) >= 5 }) ?? true,
              case let screen = terminal.visibleText(),
              // Never while Claude Code's account question shows: that one is the person's (#858).
              ClaudeSessionOwner.accountQuestion(screen: screen) == nil,
              let shown = ClaudeFolderTrust.question(screen: screen),
              let session = pane.resumeOffer ?? pane.agentSession,
              let folder = run.trustFolder ?? AgentResume.placed(session).cwd else { return false }
        run.trustFolder = folder
        guard ClaudeFolderTrust.names(shown, folder: folder) else { return false }
        if let known = run.trustAnswerable { return known }
        let answerable = folderTrustedElsewhere(session, folder: folder, pane: pane, expected: run.expect.sessionID)
        run.trustAnswerable = answerable
        return answerable
    }

    private func folderTrustedElsewhere(_ session: AgentSession, folder: String, pane: Pane, expected: String?) -> Bool {
        guard expected == nil || session.sessionID == expected else { return false }
        let accounts = controller.claudeAccounts.accounts
        // The account the agent runs under: the session's config directory (set by the switch), else the pane's.
        let own = session.configDir
            ?? pane.claudeAccount.flatMap { name in accounts.first { $0.hasName(name) } }?.configDir
            ?? ClaudeAccounts.defaultConfigDir
        guard !ClaudeFolderTrust.trusts(folder: folder, configDir: own) else { return false }
        return ClaudeFolderTrust.trustedElsewhere(folder: folder, configDirs: [ClaudeAccounts.defaultConfigDir] + accounts.map(\.configDir),
                                                  except: own)
    }

    func finish(_ run: ActiveScheduleRun, _ state: ScheduleRunState, _ reason: ScheduleReason, notify shouldNotify: Bool = true) {
        guard let index = active.firstIndex(where: { $0 === run }) else { return }
        active.remove(at: index)
        run.record.state = state
        run.record.reason = reason
        run.record.endedAt = now()
        log(run.record)
        addToHistory(run.record)
        emit(.run(run.record))
        emit(.schedules(id: run.record.scheduleID))
        // What the prompt showed of the account's sign-in (#797).
        if let pane = run.record.pane.flatMap(controller.pane(id:)), pane.agentUsage?.agent == .claude || reason == .claudeLoginExpired {
            if reason == .claudeLoginExpired { controller.noteSignIn(failed: true, in: pane) }
            if reason == .confirmed { controller.noteSignIn(failed: false, in: pane) }
        }
        if turnOffIfPaneGone(run.record) { return }  // told as turned off, not as one more skip (#770)
        if shouldNotify { notify(run.record, schedule: schedule(id: run.schedule.id) ?? run.schedule) }
    }

    // MARK: Helpers

    private func terminal(of run: ActiveScheduleRun) -> TerminalSurface? {
        guard let pane = run.record.pane.flatMap(controller.pane(id:)), !pane.isClosing else { return nil }
        return pane.terminal
    }

    func existingFolder(_ path: String) -> String? {
        let expanded = (path as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: expanded, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
        return expanded
    }

    /// Ids, states and reason codes only; never prompts or commands.
    private func log(_ run: ScheduleRun) {
        scheduleLog.info("run \(run.id, privacy: .public) of \(run.scheduleID, privacy: .public): \(run.state.rawValue, privacy: .public) \(run.reason?.rawValue ?? "", privacy: .public) pane \(run.pane ?? "-", privacy: .public)")
    }
}

extension ActiveScheduleRun {
    /// The schedule names the account itself (its absence is an error); a session's remembered account may be gone.
    var accountIsRequired: Bool {
        switch schedule.action {
        case .startWorkspace(let action): return action.account != nil
        case .continueSession(let action):
            if action.account != nil { return true }
            if action.agent == .claude, case .limitReset = schedule.trigger { return true }
            return false
        case .sendText:
            if case .limitReset = schedule.trigger { return true }
            return false
        }
    }
}

extension ScheduleRunner {
    /// `PaneQueue.Item.from` of the prompt a schedule kept for its pane.
    static func keptSource(_ scheduleID: String) -> String { "schedule:" + scheduleID }

    /// A prompt for an agent that stayed busy for `idleWait` is kept for its pane (`cmds queue`), typed once the agent
    /// is free, instead of being lost for the day (#738). One per schedule: a later run, an edit or removing the
    /// schedule takes it out (`dropKeptPrompt`). Only for the agents the queue can see idle (`PaneQueueTiming.typesInto`).
    /// False when it cannot be kept (another agent, the queue is full): the run fails as before.
    func keepForPane(_ run: ActiveScheduleRun) -> Bool {
        guard case .sendText(let action) = run.schedule.action, action.to == .agent, let paneID = run.record.pane,
              let pane = controller.pane(id: paneID),
              let agent = pane.agentUsage?.agent, PaneQueueTiming.typesInto(agent) else { return false }
        let source = Self.keptSource(run.schedule.id)
        controller.paneQueue.cancelWaiting(from: source)
        guard (try? controller.paneQueue.add(text: action.text, paneID: paneID, from: source)) != nil else { return false }
        finish(run, .succeeded, .keptForPane)
        return true
    }

    /// Takes out the prompt the schedule kept for its pane, if it still waits: the schedule types again now (the
    /// newer run takes its place), was changed, or is gone (#738).
    func dropKeptPrompt(of scheduleID: String) {
        controller.paneQueue.cancelWaiting(from: Self.keptSource(scheduleID))
    }
}
