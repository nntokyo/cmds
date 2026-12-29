import AppKit
import CmdsCore

/// View › Resume Agent Sessions on Launch. Kept in `UserDefaults` (`AgentResumeMode`); an isolated instance
/// (`CMDS_SUPPORT_DIR`) never touches the defaults of the app in use: it starts from `CMDS_AGENT_RESUME`
/// (`ask`/`always`/`never`, default ask) and keeps changes in memory.
@MainActor
enum AgentResumeSettings {
    static let defaultsKey = "AgentResumeMode"
    static let environmentKey = "CMDS_AGENT_RESUME"
    private static var isolatedMode: AgentResumeMode?

    static var mode: AgentResumeMode {
        get {
            if CmdsEnv.supportDirectoryOverride() != nil {
                if let isolatedMode { return isolatedMode }
                let raw = ProcessInfo.processInfo.environment[environmentKey]?.lowercased() ?? ""
                return AgentResumeMode(rawValue: raw) ?? .ask
            }
            return UserDefaults.standard.string(forKey: defaultsKey).flatMap(AgentResumeMode.init(rawValue:)) ?? .ask
        }
        set {
            if CmdsEnv.supportDirectoryOverride() != nil {
                isolatedMode = newValue
            } else {
                UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey)
            }
        }
    }
}

/// Resuming AI agent sessions after a restart (docs/guide/ai-agents.md "Resuming sessions").
///
/// - Remembering: whenever a pane's agent reports usage with a session id (Claude Code status line, Codex session
///   file), the pane's `agentSession` is updated (cwd = the pane's directory when the session first appeared, host
///   for SSH panes). It is forgotten when the agent is seen to exit (its process ended); not when cmds quits.
/// - Offering: on launch each restored terminal pane with a saved session gets `resumeOffer` and a banner (mode
///   Ask), is queued right away (Always) or forgets it (Never). SSH panes also get an offer when their connection
///   drops while an agent ran.
/// - Resuming: a queued pane gets `AgentResume.command` typed into its own shell, once: when the shell is the
///   foreground process and its screen has settled (SSH panes: connected, and the remote prompt reported through
///   `remote.location` or a settled screen ending in a prompt character). Nothing is typed when the pane runs an agent.
/// - Recent sessions: every remembered session also goes into `agentHistory` (kept after the agent exits or the pane
///   closes, `agent-history.json`). File › Recent Agent Sessions shows the pane holding one, or resumes it in a new
///   workspace through the same offer and queue.
extension AppController {
    // MARK: Remembering

    /// Called for each usage update of a pane's agent.
    func rememberAgentSession(_ pane: Pane, usage: AgentUsage) {
        guard pane.kind == .terminal, AgentResume.supports(usage.agent),
              let id = usage.sessionID, AgentResume.isValidSessionID(id) else { return }
        // A local model's conversation (#1121) is never remembered: not saved, offered, listed, continued by a
        // schedule or moved by an account switch, since a resume (`claude --resume`, `codex resume`) would not go
        // through Ollama. Its id is kept, so it stays out after the mark ends.
        if pane.localModel != nil || localModelSessionIDs.contains(id) {
            noteLocalModelSession(id)
            if pane.agentSession != nil || pane.resumeOffer != nil {
                pane.agentSession = nil
                if pane.resumeOffer != nil { clearResumeOffer(pane) }
                scheduleSave()
            }
            return
        }
        endResumeTurn(pane)
        let host = pane.ssh?.launch.host
        let title = AgentResume.cleanTitle(pane.title)
        var record: AgentSession
        let isNew: Bool
        if var existing = pane.agentSession, existing.sessionID == id, existing.agent == usage.agent, existing.host == host {
            existing.lastSeen = max(existing.lastSeen, usage.updatedAt)
            existing.model = usage.model ?? existing.model
            existing.title = title ?? existing.title
            record = existing
            isNew = false
        } else {
            record = AgentSession(agent: usage.agent, sessionID: id, cwd: pane.workingDirectory, host: host, title: title,
                                  model: usage.model, lastSeen: usage.updatedAt)
            isNew = true
        }
        applyAccount(to: &record, in: pane)
        pane.agentSession = record
        readLaunchFlags(pane, session: record, isNew: isNew)
        followTag(pane, session: record, now: Date())
        // The agent runs again: no longer a session cut off by a quit (unless it is still to be told to continue).
        if !pane.continueAfterResume { pane.resumeInterrupted = false }
        if agentHistory.record(record) { agentHistoryDirty = true }
        // A live agent in the pane makes any offer moot (and must never get a resume command typed over it).
        if pane.resumeOffer != nil { clearResumeOffer(pane) }
        // Claude Code's copy of the conversation cmds resumed here, or another session (#858).
        if isNew {
            followLineage(pane, reported: record, now: usage.updatedAt)
        } else {
            pane.lineageAwaitsReport = false
            endResumingIfBack(pane, sessionID: id)
        }
        if isNew || record.lastSeen.timeIntervalSince(pane.agentSessionSavedAt ?? .distantPast) > 60 {
            pane.agentSessionSavedAt = record.lastSeen
            scheduleSave()
        }
    }

    /// Reads the options the pane's agent process was started with, for the resume command (#919), when that process is
    /// not the one they were last read from, or for a new session. Beside the main thread, a moment after the report:
    /// macOS once took 45 seconds to tell another program's arguments (#1291). Nothing changes when no such process is
    /// found: a later report tries again.
    private func readLaunchFlags(_ pane: Pane, session: AgentSession, isNew: Bool) {
        if isNew { pane.agentFlagsProcess = nil }
        guard pane.ssh == nil, !pane.isReadingAgentFlags, let group = pane.terminal?.foregroundProcessGroupID,
              let started = PaneProcessProbe.startDate(of: group) else { return }
        if !isNew, let last = pane.agentFlagsProcess, last.pid == group, last.startedAt == started { return }
        pane.isReadingAgentFlags = true
        let (agent, id) = (session.agent, session.sessionID)
        DispatchQueue.global(qos: .utility).async { [weak self, weak pane] in
            let flags = PaneProcessProbe.launchFlags(onTerminalOf: group, agent: agent)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let pane else { return }
                    pane.isReadingAgentFlags = false
                    guard let flags else { return }
                    let now = flags.isEmpty ? nil : flags
                    // The session as an account switch or an offer took it before.
                    if pane.accountSwitch?.session?.sessionID == id { pane.accountSwitch?.session?.flags = now }
                    if pane.resumeOffer?.sessionID == id { pane.resumeOffer?.flags = now }
                    // Another session meanwhile: its next report reads them.
                    guard var session = pane.agentSession, session.agent == agent, session.sessionID == id else { return }
                    pane.agentFlagsProcess = (group, started)
                    guard now != session.flags else { return }
                    session.flags = now
                    pane.agentSession = session
                    if self.agentHistory.record(session) { self.agentHistoryDirty = true }
                    self.scheduleSave()
                }
            }
        }
    }

    /// The agent was seen to exit on its own: nothing to resume later.
    func forgetAgentSession(_ pane: Pane) {
        // A switch quitting Claude Code, or resuming the session, goes on with the same conversation (#858).
        if !(pane.accountSwitch.map { $0.isInProgress || $0.isResuming } ?? false) { clearLineage(pane) }
        guard let session = pane.agentSession else { return }
        // Kept a moment: a hung-up agent says it ended just before its shell's end shows it was cut off (#942).
        pane.forgottenSession = (session, Date())
        pane.agentSession = nil
        pane.agentSessionSavedAt = nil
        scheduleSave()
    }

    /// An SSH pane lost its connection while an agent ran: offer to resume after reconnecting.
    /// `byItself` false: only offered, also with Resume Always (`ShellRestartCount`).
    func offerResumeAfterDisconnect(_ pane: Pane, byItself: Bool = true) {
        guard let session = pane.agentSession, pane.resumeOffer == nil, AgentResume.command(for: session) != nil else { return }
        pane.resumeOffer = session
        if byItself, AgentResumeSettings.mode == .always { pane.resumeRequestedAt = Date() }
        updateResumeBanner(pane)
        startResumeTimerIfNeeded()
    }

    /// Session restore: applies the saved sessions of a workspace (pane indexes in reading order).
    func restoreAgentSessions(_ saved: [SessionState.PaneAgentSession]?, in workspace: Workspace,
                              mode: AgentResumeMode? = nil, atLaunch: Bool = false) {
        guard let saved, !saved.isEmpty else { return }
        let mode = mode ?? AgentResumeSettings.mode
        let panes = workspace.orderedPanes
        var logins: [String: String?] = [:]
        for entry in saved {
            guard let pane = panes[safe: entry.paneIndex], pane.kind == .terminal, pane.preview == nil,
                  entry.session.host == pane.ssh?.launch.host, AgentResume.command(for: entry.session) != nil else { continue }
            guard mode != .never else { continue }
            pane.sessionLineage = entry.lineage ?? []
            // A switch was resuming it (#858): resumed under the switch's account again, as its newest copy, never
            // moved back to its owner; and resumed whatever the mode (the switch was asked for already).
            let resuming = entry.switchResuming.flatMap { saved in claudeAccounts.account(named: saved.to).map { (saved, $0) } }
            var session = resuming == nil ? sessionUnderOwner(entry.session, logins: &logins) : entry.session
            if let (saved, account) = resuming {
                if pane.sessionLineage.contains(session.sessionID), let newest = pane.sessionLineage.last { session.sessionID = newest }
                session.account = account.name
                session.configDir = ClaudeAccounts.expandedPath(account.configDir)
                pane.claudeAccount = account.name
                var change = AccountSwitch(from: saved.from, to: account.name, session: session, phase: .resuming(since: saved.since))
                change.automatic = saved.automatic == true
                pane.accountSwitch = change
            }
            if session.account != entry.session.account, session.account != nil { pane.claudeAccount = session.account }
            // Sessions saved before the history existed show up in it too.
            if agentHistory.record(session) { agentHistoryDirty = true }
            pane.agentSession = session
            pane.agentSessionSavedAt = session.lastSeen
            pane.resumeOffer = session
            if mode == .always || resuming != nil { pane.resumeRequestedAt = Date() }
            pane.resumeAtLaunch = atLaunch && resuming == nil && pane.resumeRequestedAt != nil
            // As saved; from an older cmds (no mark), as the transcript's last turn says (a local Claude Code session).
            let cutOff = entry.interrupted ?? (session.agent == .claude && session.host == nil
                ? ClaudeTurnState.cutOff(sessionID: session.sessionID, configDir: session.configDir) ?? false : false)
            if cutOff { pane.resumeInterrupted = true }
            pane.restartNotes = RestartNotes(inARow: entry.restartNotes ?? 0)
            // Resume Always: nobody may be there to say "continue" (cmds updated while agents worked), nor to create
            // again the jobs the session had scheduled (they died with the old process).
            // A switch that was resuming still says why it moved (its own note was lost with the restart).
            let reason: ResumeNote.Reason = resuming.map {
                .accountSwitch(from: AccountSwitch.displayName($0.0.from), to: $0.1.name)
            } ?? .restart
            if mode == .always || resuming != nil { prepareResumeNote(pane, session: session, reason: reason, cutOff: cutOff) }
        }
        if panes.contains(where: { $0.accountSwitch?.isResuming == true }) { startAccountSwitchTimer() }
        // After all offers exist, so each banner counts the others (Resume All).
        panes.filter { $0.resumeOffer != nil }.forEach(updateResumeBanner)
        startResumeTimerIfNeeded()
    }

    /// A restored Claude Code session under the account signed in as its owner, when it was saved under another login:
    /// resumed there, Claude Code would stop at "This session belongs to another account" (#790, #787).
    /// `logins`: each config directory's login, read once per restore.
    private func sessionUnderOwner(_ session: AgentSession, logins: inout [String: String?]) -> AgentSession {
        guard session.agent == .claude, session.host == nil, claudeAccounts.accounts.count > 1,
              let path = ClaudeTurnState.transcriptPath(sessionID: session.sessionID, configDir: session.configDir),
              let owner = ClaudeSessionOwner.owner(transcriptAt: path) else { return session }
        var cache = logins
        defer { logins = cache }
        let login: (String) -> String? = { dir in
            if let known = cache[dir] { return known }
            let read = ClaudeSessionOwner.login(configDir: dir)
            cache[dir] = read
            return read
        }
        guard let account = ClaudeSessionOwner.accountToResume(sessionID: session.sessionID, owner: owner,
                                                               current: session.configDir,
                                                               accounts: claudeAccounts.accounts, login: login)
        else { return session }
        var moved = session
        moved.account = account.name
        moved.configDir = ClaudeAccounts.expandedPath(account.configDir)
        return moved
    }

    /// The session to save for a pane: a pending offer (not resumed yet) or the session seen this run.
    func savedAgentSession(_ pane: Pane) -> AgentSession? {
        // An agent on a local model (#1121): resuming it would not go through Ollama.
        guard pane.localModel == nil else { return nil }
        return pane.resumeOffer ?? pane.agentSession
    }

    // MARK: Queries (agent.sessions)

    func agentSessionList(paneID: String?) throws -> AgentSessionList {
        let only = try paneID.map { try resolvePane($0).id }
        var entries: [AgentSessionEntry] = []
        for workspace in workspaces {
            for pane in workspace.orderedPanes where only == nil || pane.id == only {
                let state: AgentSessionState
                let session: AgentSession
                if let offer = pane.resumeOffer {
                    state = pane.resumeRequestedAt == nil ? .offered : .waiting
                    session = offer
                } else if let current = pane.agentSession {
                    state = pane.agentUsage != nil ? .running : (pane.resumedSessionID == current.sessionID ? .resumed : .remembered)
                    session = current
                } else {
                    continue
                }
                entries.append(AgentSessionEntry(workspace: workspace.id, pane: pane.id, state: state, session: session,
                                                 command: AgentResume.typedCommand(for: session),
                                                 interrupted: pane.resumeInterrupted ? true : nil))
            }
        }
        return AgentSessionList(mode: AgentResumeSettings.mode, sessions: entries)
    }

    var pendingResumeCount: Int {
        workspaces.reduce(0) { $0 + $1.panes.values.filter { $0.resumeOffer != nil }.count }
    }

    // MARK: Resuming

    /// `agent.resume`: queues the offered session of `paneID` (default: focused pane), or of every pane with `all`.
    /// Panes without an offer are reported as skipped; nothing is ever typed into them.
    @discardableResult
    func resumeAgentSessions(paneID: String?, all: Bool, byPerson: Bool = false) throws -> AgentResumeResult {
        var result = AgentResumeResult()
        let panes: [Pane]
        if all {
            panes = workspaces.flatMap(\.orderedPanes).filter { $0.resumeOffer != nil }
        } else {
            panes = [try resolvePane(paneID)]
        }
        for pane in panes {
            if let reason = requestResume(pane, byPerson: byPerson) {
                result.skipped.append(.init(pane: pane.id, reason: reason))
            } else {
                result.queued.append(pane.id)
            }
        }
        return result
    }

    /// Resume All of a workspace (banner button).
    func resumeAgentSessions(inWorkspace workspaceID: String) {
        guard let workspace = workspace(id: workspaceID) else { return }
        for pane in workspace.orderedPanes where pane.resumeOffer != nil { _ = requestResume(pane) }
    }

    /// Queues one pane. Returns why it cannot be resumed, or nil when queued (or already waiting).
    /// `byPerson` false: the API, which a script may call again and again (`ShellRestartCount`).
    func requestResume(_ pane: Pane, byPerson: Bool = true) -> String? {
        guard let offer = pane.resumeOffer else {
            if pane.agentUsage != nil { return "an agent is running in this pane" }
            return pane.agentSession == nil ? "no remembered agent session in this pane" : "already resumed"
        }
        guard AgentResume.command(for: offer) != nil else { return "the session id cannot be resumed" }
        if pane.agentUsage != nil {
            clearResumeOffer(pane)
            return "an agent is running in this pane"
        }
        if pane.resumeRequestedAt == nil { pane.resumeRequestedAt = Date() }
        pane.resumeAtLaunch = false // asked for: not held back (#1357)
        if byPerson { pane.shellRestarts.resumedByPerson() }
        // Asking to resume an SSH pane that is not connected connects it (the user asked; never on launch).
        if let ssh = pane.ssh, !ssh.connected { try? connectSSH(paneID: pane.id) }
        updateResumeBanner(pane)
        startResumeTimerIfNeeded()
        return nil
    }

    /// Dismiss: forget the offer (and the session, so it is not offered after the next launch either).
    func dismissResume(_ pane: Pane) {
        guard pane.resumeOffer != nil else { return }
        let wasWaiting = pane.resumeRequestedAt != nil
        clearResumeOffer(pane)
        // Cancelling a queued resume keeps the session for the next launch; dismissing an offer forgets it.
        if !wasWaiting { forgetAgentSession(pane) }
        scheduleSave()
    }

    /// The pane's agent reported, or nothing is resumed there: the next pane's turn (#1357).
    func endResumeTurn(_ pane: Pane) {
        if resumeTurns.ended(pane.id) { startResumeTimerIfNeeded() }
    }

    func clearResumeOffer(_ pane: Pane) {
        pane.resumeOffer = nil
        pane.resumeRequestedAt = nil
        pane.resumeAtLaunch = false
        pane.resumeScreen.reset()
        updateResumeBanner(pane)
        // The number of offers in the workspace changed: refresh the other banners' Resume All.
        workspace(id: pane.workspaceID)?.panes.values.filter { $0 !== pane && $0.resumeOffer != nil }.forEach(updateResumeBanner)
    }

    /// The banner's `Claude Code session “Fix login” (Opus, 3 hours ago)`; `AgentSession.summary()` is the CLI's English one.
    static func localizedSummary(_ session: AgentSession, now: Date = Date()) -> String {
        let name = AgentResume.displayName(session.agent)
        var details: [String] = []
        if let model = session.model, !model.isEmpty { details.append(model) }
        details.append(now.timeIntervalSince(session.lastSeen) < 60 ? String(localized: "just now")
                       : RelativeDateTimeFormatter().localizedString(for: session.lastSeen, relativeTo: now))
        let detail = details.joined(separator: String(localized: ", ", comment: "list separator"))
        if let title = AgentResume.cleanTitle(session.title) {
            return String(localized: "\(name) session “\(title)” (\(detail))")
        }
        return String(localized: "\(name) session (\(detail))")
    }

    /// What the bar's button types, also for a session that comes back in another folder than the one it was started in (#1345).
    private func shownResumeCommand(_ pane: Pane, _ offer: AgentSession) -> String? {
        if let shown = pane.shownResume, shown.session == offer.sessionID, shown.cwd == offer.cwd { return shown.command }
        let command = AgentResume.command(for: AgentResume.placed(offer))
        pane.shownResume = command.map { (offer.sessionID, offer.cwd, $0) }
        return command
    }

    func updateResumeBanner(_ pane: Pane) {
        // An account switch (AppController+Accounts) takes the bar first.
        if showAccountBanner(pane) { return }
        guard let offer = pane.resumeOffer, AgentResume.command(for: offer) != nil, let command = shownResumeCommand(pane, offer) else {
            pane.container.setBanner(nil)
            return
        }
        let summary = Self.localizedSummary(offer)
        let banner: AgentResumeBannerView
        if pane.resumeRequestedAt != nil {
            banner = AgentResumeBannerView(state: .waiting(summary: summary))
        } else {
            let others = workspace(id: pane.workspaceID)?.panes.values
                .filter { $0 !== pane && $0.resumeOffer != nil && $0.resumeRequestedAt == nil }.count ?? 0
            banner = AgentResumeBannerView(state: .offered(summary: summary, command: command, others: others))
        }
        banner.onResume = { [weak self, weak pane] in
            guard let self, let pane else { return }
            _ = self.requestResume(pane)
        }
        banner.onResumeAll = { [weak self, weak pane] in
            guard let self, let pane else { return }
            self.resumeAgentSessions(inWorkspace: pane.workspaceID)
        }
        banner.onDismiss = { [weak self, weak pane] in
            guard let self, let pane else { return }
            self.dismissResume(pane)
        }
        pane.container.setBanner(banner)
    }

    /// Looks at the panes that wait for a resume, soon: also when they were looked at slowly
    /// (`PaneReadiness.resumeLookInterval`).
    func startResumeTimerIfNeeded() {
        guard workspaces.contains(where: { $0.panes.values.contains { $0.resumeRequestedAt != nil } }) else { return }
        armResumeTimer(PaneReadiness.resumeLookInterval(waited: 0))
    }

    /// One look, `interval` from now at the latest; `resumeTick` arms the next.
    private func armResumeTimer(_ interval: TimeInterval) {
        let at = Date(timeIntervalSinceNow: interval)
        if let resumeTimer, resumeTimer.isValid, resumeTimer.fireDate <= at { return }
        resumeTimer?.invalidate()
        let timer = Timer(fire: at, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.resumeTick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        resumeTimer = timer
    }

    private func resumeTick(now: Date = Date()) {
        resumeTimer = nil
        var panes: [String: Pane] = [:]
        var waiting: [ResumeTurns.Waiting] = []
        let shown = Set(isTiling ? tiledWorkspaceIDs : [selectedWorkspaceID].compactMap { $0 })
        for workspace in workspaces {
            let visible = shown.contains(workspace.id) ? Set(workspace.visiblePanes.map(\.id)) : []
            for pane in workspace.orderedPanes where pane.resumeRequestedAt != nil && pane.resumeOffer != nil {
                panes[pane.id] = pane
                waiting.append(.init(pane: pane.id, atLaunch: pane.resumeAtLaunch, visible: visible.contains(pane.id),
                                     since: max(pane.resumeRequestedAt ?? now, pane.terminal == nil ? .distantPast : pane.terminalStartedAt)))
            }
        }
        // Worked on as a copy: a look may end another pane's resume (`clearResumeOffer`).
        var turns = resumeTurns
        let next = turns.tick(waiting, now: now) { id in
            guard let pane = panes[id] else { return .moot }
            switch resumeReadiness(pane, now: now) {
            case .wait: return .notReady
            case .agentRunning:
                // Rule: never type over a running agent; the offer is moot.
                clearResumeOffer(pane)
                resumeNotTyped(pane, agentRunning: true)
                return .moot
            case .ready:
                guard performResume(pane) else { return .notReady }
                return pane.resumedSessionID != nil && pane.agentUsage == nil && pane.resumeOffer == nil ? .typed : .moot
            }
        }
        resumeTurns = turns
        if let next { armResumeTimer(next) }
    }

    /// Rules: `PaneReadiness.resumeGate` / `resumeStep` (always at an empty prompt: never into an editor, a password
    /// question or a half-typed command).
    private func resumeReadiness(_ pane: Pane, now: Date) -> PaneReadiness.ResumeStep {
        guard !pane.isClosing, let terminal = pane.terminal else { return .wait } // SSH pane not connected yet
        let remote = pane.ssh.map { ssh in
            PaneReadiness.Remote(connected: ssh.connected, sinceStart: now.timeIntervalSince(pane.terminalStartedAt),
                                 promptReported: (pane.lastPromptReportAt ?? .distantPast) > pane.terminalStartedAt)
        }
        let (foreground, group) = pane.inputForeground(terminal, now: now) // not read for SSH panes
        if let gate = PaneReadiness.resumeGate(foreground: foreground, agentReported: pane.agentUsage != nil,
                                               remote: remote) {
            // Another program in front: its prompt counts as new once the shell is back.
            if group != nil, gate == .wait { pane.resumeScreen.reset() }
            return gate
        }
        let screen = terminal.visibleText()
        guard !PaneReadiness.isBlank(screen) else { return .wait }
        let observation = pane.inputObservation(terminal, screen: screen, foreground: foreground,
                                                stability: &pane.resumeScreen, now: now)
        return PaneReadiness.resumeStep(observation, remote: remote)
    }

    /// Types the resume command once. A local pane is checked for agent processes on its tty first; false: it cannot be
    /// told yet, look again (#1291).
    private func performResume(_ pane: Pane) -> Bool {
        // A Claude Code session never used (no transcript) starts anew instead of `--resume` failing.
        guard let offer = pane.resumeOffer, let command = AgentResume.typedCommand(for: offer), let terminal = pane.terminal else {
            clearResumeOffer(pane)
            resumeNotTyped(pane, agentRunning: false)
            return true
        }
        if pane.ssh == nil, let group = terminal.foregroundProcessGroupID {
            // Late (#1291): the offer stays, and the next look decides.
            guard let running = PaneProcessProbe.agentOnTerminalInTime(of: group) else { return false }
            if running {
                clearResumeOffer(pane)
                resumeNotTyped(pane, agentRunning: true)
                return true
            }
        }
        // Consumed before typing: whatever happens next, this offer is never typed again.
        clearResumeOffer(pane)
        pane.agentSession = offer
        pane.resumedSessionID = offer.sessionID
        startLineage(pane, session: offer, now: Date())
        terminal.typeText(Self.testClaudeLine(command) + "\r")
        if offer.agent == .claude, pane.ssh == nil {
            pane.resumeWatch = ResumeWatch(typedAt: Date())
            armResumeWatch(1)
        }
        scheduleSave()
        return true
    }

    /// Looks at the panes where a resume was typed and the agent has not reported (`ResumeWatch`, #1345): one look pending at a time.
    private func armResumeWatch(_ interval: TimeInterval) {
        let at = Date(timeIntervalSinceNow: interval)
        if let resumeWatchTimer, resumeWatchTimer.isValid, resumeWatchTimer.fireDate <= at { return }
        resumeWatchTimer?.invalidate()
        let timer = Timer(fire: at, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.watchResumes() }
        }
        RunLoop.main.add(timer, forMode: .common)
        resumeWatchTimer = timer
    }

    private func watchResumes(now: Date = Date()) {
        resumeWatchTimer = nil
        var next: TimeInterval?
        for pane in workspaces.flatMap(\.orderedPanes) {
            guard var watch = pane.resumeWatch, let terminal = pane.terminal, !pane.isClosing else { continue }
            // A hook counts too: the status line may not reach cmds.
            let reported = pane.agentUsage != nil || pane.resumeOffer != nil || (pane.agentSignals.hookAt ?? .distantPast) > watch.typedAt
            if !reported { noteStartQuestion(pane, now: now) }
            let step = watch.look(reported: reported,
                                  foreground: pane.inputForeground(terminal, now: now).foreground,
                                  trustQuestion: ClaudeFolderTrust.question(screen: terminal.visibleText()) != nil, now: now)
            pane.resumeWatch = watch
            switch step {
            case .wait(let interval): next = min(next ?? .infinity, interval)
            case .tellQuestion:
                let before = pane.attentionDate
                raiseAttention(pane: pane, title: "Claude Code",
                               body: String(localized: "asks whether to trust the folder. Its session is resumed when you answer.", comment: "notification (#1345), after the title Claude Code"),
                               kind: .question)
                pane.resumeWatchMark = pane.attentionDate == before ? nil : pane.attentionDate
                next = min(next ?? .infinity, 1)
            case .done, .ended:
                pane.resumeWatch = nil
                // Not another question's mark, and not when the watch only ran out: the question may still be there.
                if let mark = pane.resumeWatchMark, pane.attentionKind == .question, pane.attentionDate == mark, reported || step == .ended {
                    clearAttention(pane)
                }
                pane.resumeWatchMark = nil
                // An account switch looks after its own resume (`watchResuming`); only the question is told here.
                guard step == .ended, pane.accountSwitch?.isResuming != true, let session = pane.agentSession, session.sessionID == pane.resumedSessionID else { continue }
                pane.resumeOffer = session
                updateResumeBanner(pane)
                raiseAttention(pane: pane, title: String(localized: "Agent not resumed", comment: "notification (#1217): the shell was cut off under its agent again and again"),
                               body: String(localized: "Claude Code ended before its session was back. The pane has a button to try again.", comment: "notification (#1345)"),
                               level: .error)
            }
        }
        if let next { armResumeWatch(next) }
    }

    /// Tests of an isolated instance (DEBUG): `CMDS_TEST_CLAUDE` stands in for Claude Code in a typed resume or start
    /// (never the real one). Unchanged otherwise.
    static func testClaudeLine(_ line: String) -> String {
        #if DEBUG
        if CmdsEnv.supportDirectoryOverride() != nil, let fake = ProcessInfo.processInfo.environment["CMDS_TEST_CLAUDE"] {
            return line.replacingOccurrences(of: #"(?<=^|\s)claude(?=\s|$)"#, with: fake, options: .regularExpression)
        }
        #endif
        return line
    }
}

// MARK: What a resumed session is told

extension AppController {
    /// Works out off the main thread what `pane`'s session is told once resumed (`ResumeNote`: continue, and its
    /// scheduled jobs from the transcript), then has the schedule runner type it when the agent is idle. Local Claude
    /// Code only; nothing for a restart of an idle session without jobs.
    func prepareResumeNote(_ pane: Pane, session: AgentSession, reason: ResumeNote.Reason, cutOff: Bool,
                           stopped: [String] = []) {
        guard session.agent == .claude, session.host == nil else { return }
        let sessionID = session.sessionID, configDir = session.configDir
        // When the old process was stopped: as cmds quit for a restart (#980); a switch quits Claude Code just now.
        let endedAt = reason == .restart ? SessionStore.lastSavedAt : Date()
        let title = reason == .restart
            ? String(localized: "Continue after cmds restarted", comment: "schedule history: an agent cut off by a restart was told to continue")
            : String(localized: "Continue after the account switch", comment: "schedule history: an agent moved to another Claude account was told to continue")
        Task.detached(priority: .utility) {
            // A session never used has no conversation: it is started anew (`AgentResume.typedCommand`) with another
            // id, so a run for this id would only be skipped as "a different session" (#722). Nothing to continue.
            guard AgentResume.hasConversation(session) else { return }
            let path = ClaudeTurnState.transcriptPath(sessionID: sessionID, configDir: configDir)
            var jobs = path.map { ResumeNote.jobs(transcriptLines: ResumeNote.jobLines(path: $0), now: Date(), endedAt: endedAt) } ?? []
            // An account switch names what its quit cut off from the processes (`stopped`); otherwise (a restart, or a
            // restart while a switch was resuming) only the transcript tells (#980).
            if !stopped.isEmpty {
                jobs.removeAll { if case .background = $0.kind { return true } else { return false } }
            }
            let found = jobs
            await MainActor.run { [weak self, weak pane] in
                guard let self, let pane, !pane.isClosing else { return }
                var jobs = found
                // A one-time job or a wait with a known end time: cmds wakes the session then (#980).
                for index in jobs.indices where jobs[index].restorable(now: Date()) {
                    jobs[index].restored = self.restoreWakeUp(jobs[index], pane: pane, session: session)
                }
                guard let note = ResumeNote.prompt(reason: reason, cutOff: cutOff, jobs: jobs, stopped: stopped) else { return }
                if reason == .restart {
                    guard pane.restartNotes.tell(at: Date()) else {
                        pane.resumeInterrupted = false
                        let restarts = pane.restartNotes.inARow + 1  // this one was not told
                        let lost = jobs.isEmpty ? "" : " " + String(localized: "Its scheduled or background jobs ended with the restart.", comment: "notification (#1209)")
                        self.raiseAttention(pane: pane, title: String(localized: "Not told to continue", comment: "notification (#1209): an agent cut off by restarts again and again"),
                                            body: String(localized: "cmds restarted \(restarts) times in a row and cut this agent’s work off. Tell it to continue if its work is not what restarts cmds.", comment: "notification (#1209)") + lost, level: .warning)
                        return
                    }
                    self.scheduleSave()
                }
                pane.continueNote = note
                pane.continueTitle = title
                pane.continueAfterResume = true
                self.scheduleRunner.continueAfterRestart()
            }
        }
    }
}

extension AppController {
    /// A one-time schedule that types `job.wakeLine` into `pane`'s session at `job.dueAt` (#980), in place of a
    /// session-only one-time job or a background wait that died with the old process. Once per session, time and line:
    /// a second restart before then finds it already there. True when the schedule exists.
    func restoreWakeUp(_ job: ResumeNote.Job, pane: Pane, session: AgentSession) -> Bool {
        guard let due = job.dueAt else { return false }
        let line = job.wakeLine()
        let exists = scheduleRunner.schedules.contains { schedule in
            guard schedule.enabled, case .once(let at) = schedule.trigger, abs(at.timeIntervalSince(due)) < 1,
                  case .continueSession(let action) = schedule.action else { return false }
            return action.sessionID == session.sessionID && action.prompt == line
        }
        if exists { return true }
        let what: String
        switch job.kind {
        case .once(let cron): what = cron
        default: what = String(localized: "wait", comment: "schedule name: a background wait cut off by a restart")
        }
        let name = String(String(localized: "Wake-up after restart (\(what))",
                                 comment: "schedule name: cmds wakes a session at the time of a job or wait a restart cut off").prefix(ScheduleLimits.maxNameLength))
        let draft = ScheduleDraft(name: name, trigger: .once(at: due),
                                  action: .continueSession(ContinueSession(agent: session.agent, sessionID: session.sessionID,
                                                                           cwd: session.cwd, prompt: line, pane: pane.id,
                                                                           ownPaneOnly: true)),
                                  notify: .failures, warn: false)
        do {
            _ = try scheduleRunner.add(draft, origin: .app)
            return true
        } catch {
            scheduleLog.error("wake-up after restart not restored: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    /// `agent.resume_notes`: per remembered local Claude Code session, whether it counts as cut off and the note it
    /// would get after a restart (null: nothing to say). Read only.
    /// `schedule.session_jobs`: the session-only recurring `CronCreate` jobs the pane's local Claude Code session holds
    /// (#458), in full, so they can become cmds schedules.
    func sessionJobs(paneID: String) async throws -> JSONValue {
        let pane = try resolvePane(paneID)
        guard let session = pane.agentSession ?? pane.resumeOffer, session.agent == .claude, session.host == nil else {
            throw RPCError.invalidParams("no local Claude Code session is remembered in pane \(pane.id)")
        }
        let jobs = await Task.detached(priority: .utility) { () -> [ResumeNote.Job] in
            guard let path = ClaudeTurnState.transcriptPath(sessionID: session.sessionID, configDir: session.configDir) else { return [] }
            return ResumeNote.jobs(transcriptLines: ResumeNote.jobLines(path: path), now: Date())
        }.value
        let crons: [JSONValue] = jobs.compactMap { job in
            guard case .cron(let cron) = job.kind else { return nil }
            return .object(["id": job.id.map(JSONValue.string) ?? .null, "cron": .string(cron), "prompt": .string(job.prompt)])
        }
        return .object(["pane": .string(pane.id), "sessionID": .string(session.sessionID), "jobs": .array(crons)])
    }

    func resumeNotesPreview(paneID: String?) async throws -> JSONValue {
        let only = try paneID.map { try resolvePane($0).id }
        let sessions: [(pane: String, session: AgentSession)] = workspaces.flatMap(\.orderedPanes).compactMap { pane in
            guard only == nil || pane.id == only, let session = pane.resumeOffer ?? pane.agentSession,
                  session.agent == .claude, session.host == nil else { return nil }
            return (pane.id, session)
        }
        let results = await Task.detached(priority: .utility) { () -> [JSONValue] in
            sessions.map { entry in
                let path = ClaudeTurnState.transcriptPath(sessionID: entry.session.sessionID, configDir: entry.session.configDir)
                let cutOff = ClaudeTurnState.cutOff(sessionID: entry.session.sessionID, configDir: entry.session.configDir) ?? false
                let jobs = path.map { ResumeNote.jobs(transcriptLines: ResumeNote.jobLines(path: $0), now: Date()) } ?? []
                let note = ResumeNote.prompt(reason: .restart, cutOff: cutOff, jobs: jobs)
                return .object(["pane": .string(entry.pane), "sessionID": .string(entry.session.sessionID),
                                "cutOff": .bool(cutOff), "jobs": .number(Double(jobs.count)),
                                "note": note.map(JSONValue.string) ?? .null])
            }
        }.value
        return .object(["sessions": .array(results)])
    }
}
