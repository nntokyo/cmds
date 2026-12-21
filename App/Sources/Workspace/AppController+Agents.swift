import Foundation
import CmdsCore
import os

private let agentLog = Logger(subsystem: "tokyo.n-n.cmds", category: "agents")

/// Coding agents in terminal panes: usage reports (`agent.report`, `agent.claude_status`), Claude Code hooks,
/// metadata scans and the agent state derived from them.
extension AppController {
    /// Account limits per agent kind, and per account for Claude Code, without windows that have reset since.
    /// Claude's accounts in the order of Settings › Accounts, then the default folder and SSH hosts.
    func activeAgentLimits(now: Date = Date()) -> [AgentLimits] {
        let order = Dictionary(claudeAccounts.accounts.enumerated().map { ($1.name, $0) }) { first, _ in first }
        let claude = claudeLimitsByAccount.values.compactMap { $0.active(at: now) }.sorted {
            let a = $0.account.flatMap { order[$0] } ?? Int.max, b = $1.account.flatMap { order[$0] } ?? Int.max
            return a != b ? a < b : ($0.account ?? "") < ($1.account ?? "")
        }
        let others = agentLimitsByKind.values.filter { $0.agent != .claude }.compactMap { $0.active(at: now) }
        return (others + claude).sorted { $0.agent < $1.agent }
    }

    /// The account limits that apply to `pane`'s agent: for Claude Code its own account's (an SSH pane's are its
    /// host's), for other agents the kind's.
    func accountLimits(of pane: Pane, agent: AgentKind, now: Date = Date()) -> AgentLimits? {
        // An agent on a local model (#1121) uses no account.
        guard pane.localModel == nil else { return nil }
        let limits = agent == .claude ? claudeLimitsByAccount[Self.claudeLimitsKey(of: pane)] : agentLimitsByKind[agent]
        return limits?.active(at: now)
    }

    /// The account a Claude Code pane's figures are kept under: its cmds Claude account, an SSH pane's host ("@host",
    /// another machine's sign-in), "" for Claude Code's default folder.
    static func claudeLimitsKey(of pane: Pane) -> String {
        if let ssh = pane.ssh { return "@" + ssh.launch.host }
        return pane.claudeAccount ?? ""
    }

    /// Result of the socket method `agent.list`.
    func agentList() -> AgentList {
        let panes = workspaces.flatMap { workspace in
            workspace.agentPanes.compactMap { pane in
                pane.agentUsage.map { AgentPaneUsage(workspace: workspace.id, pane: pane.id, usage: $0) }
            }
        }
        return AgentList(panes: panes, limits: activeAgentLimits())
    }

    /// `agent.report`: usage of the agent in a terminal pane (Claude Code's status line via `cmds hook claude-status`).
    /// With `pid` (the agent process) the usage is dropped as soon as that process exits. `configDir`: Claude Code's
    /// `CLAUDE_CONFIG_DIR` ("" = not set), which names the pane's account (AppController+Accounts).
    func reportAgentUsage(paneID: String?, usage: AgentUsage, pid: Int32?, configDir: String? = nil, peer: pid_t? = nil) throws {
        let pane = try resolvePane(paneID)
        guard pane.kind == .terminal else { throw RPCError.invalidParams("pane \(pane.id) is not a terminal") }
        let now = Date()
        var usage = usage
        usage.updatedAt = now
        usage.stale = nil
        // A local model's agent (#1121): its figures are not an account's (no limits noted, no cost).
        if let local = pane.localModel { usage = LocalModelLaunch.scrubbed(usage, model: local.launch.model) }
        // The account first: the figures belong to the account this report names (#1095).
        // Not for a local model's agent (#1121): Ollama starts it in no account's folder.
        if usage.agent == .claude, pane.localModel == nil { noteClaudeConfigDir(pane, configDir: configDir) }
        if !usage.limits.isEmpty {
            let key = usage.agent == .claude ? Self.claudeLimitsKey(of: pane) : ""
            noteAgentLimits(AgentLimits(agent: usage.agent, limits: usage.limits, plan: usage.plan, updatedAt: now,
                                        account: key.isEmpty ? nil : key))
        }
        var process: AgentProcessRef?
        if let pid {
            if case .report(let known?)? = pane.agentSource, known.pid == pid { process = known }
            else { process = AgentProcessRef(pid: pid) }
        }
        let appeared = pane.agentUsage?.agent != usage.agent
        if let previous = pane.agentUsage, Self.reportShowsWork(previous, usage) { pane.agentSignals.reportChangedAt = now }
        pane.agentUsage = usage
        pane.agentSource = .report(process: process)
        agentTurnReported(pane, usage: usage, now: now)
        // Only the pane's own agent may move it toward an automatic compaction (#865).
        pane.agentReportIsOwn = peer.map { reportIsOwn(pane, peer: $0, usage: usage, pid: pid) } ?? false
        pane.agentSignals.hasUsage = true
        rememberAgentSession(pane, usage: usage)
        noteStatusLineLimits(pane, usage: usage, now: now)
        updateAgentActivity(pane, now: now, emitChange: !appeared)
        if appeared { emit(.pane(workspaceID: pane.workspaceID, paneID: pane.id)) }
        scheduleAgentRefresh()
        restoreChatIfWanted(pane)
    }

    /// `PaneProcessProbe.runs` for a report's sender, kept for `AgentReportMemo.ownFor` while the same session reports
    /// with the same agent process in front of the same terminal (#1165): a sender outside the pane is walked up to
    /// its oldest parent with one sysctl per process, on every report. Another session reporting here, another agent
    /// process or another foreground process looks again.
    private func reportIsOwn(_ pane: Pane, peer: pid_t, usage: AgentUsage, pid: Int32?) -> Bool {
        guard pane.ssh == nil, let group = pane.terminal?.foregroundProcessGroupID else { return false }
        let key = AgentReportMemo.OwnKey(sessionID: usage.sessionID, agent: usage.agent, group: group, pid: pid)
        let now = ProcessInfo.processInfo.systemUptime
        if let known = pane.reportMemo.own, known.key == key, now - known.at < AgentReportMemo.ownFor { return known.verdict }
        let verdict = PaneProcessProbe.runs(peer, inTerminalOf: pane)
        pane.reportMemo.own = (key, verdict, now)
        return verdict
    }

    /// `agent.report`'s usage: decoded again only when it differs from the pane's last report apart from `updatedAt`
    /// (#1165), which the CLI stamps on each one and `reportAgentUsage` replaces anyway.
    func reportedUsage(_ raw: JSONValue, paneID: String?) throws -> AgentUsage {
        guard case .object(var fields) = raw else { throw RPCError.invalidParams("usage must be an AgentUsage object") }
        fields["updatedAt"] = nil
        let key = JSONValue.object(fields)
        let pane = try? resolvePane(paneID)
        if let known = pane?.reportMemo.usage, known.raw == key { return known.usage }
        guard let usage = try? raw.decode(AgentUsage.self) else {
            throw RPCError.invalidParams("usage must be an AgentUsage object")
        }
        pane?.reportMemo.usage = (key, usage)
        return usage
    }

    /// The figures moved between two status-line reports: the agent called the model (reports are also sent when
    /// nothing happens, e.g. on a refresh interval).
    static func reportShowsWork(_ old: AgentUsage, _ new: AgentUsage) -> Bool {
        old.costUSD != new.costUSD || old.contextTokens != new.contextTokens || old.outputTokens != new.outputTokens
            || old.contextUsedPercent != new.contextUsedPercent || old.apiDurationMs != new.apiDurationMs
    }

    /// `agent.claude_hook`: a Claude Code hook payload (`cmds hook claude`, or `cmds-remote.sh hook claude` on a
    /// server, forwarded as is). The transcript is never read (it may be a path on another machine); `Stop` uses
    /// `last_assistant_message`. Notification / Stop notify; every event updates the pane's agent state.
    func claudeHook(paneID: String?, input: JSONValue) throws {
        let pane = try resolvePane(paneID)
        let data = try JSONEncoder().encode(input)
        guard let event = ClaudeHook.event(fromHookInput: data, readTranscript: false) else { return }
        let now = Date()
        if case .subagent(let agent) = event {
            // Subagents (AppController+Subagents): a local pane's transcript is followed, only if it has the shape of
            // a Claude Code subagent transcript; the pane's own state is left alone.
            handleSubagentHook(pane: pane, agent: agent, now: now)
            return
        }
        pane.agentSignals.hookBusyFollowsSpinner = false
        // The idle notice (`atPrompt`) leaves the pane idle, as `Stop` did: `ClaudeHook.Event.hookState`.
        let state = event.hookState
        switch event {
        case .needsInput, .atPrompt: break
        case .finished:
            agentTurnFinished(pane, now: now)
        case .working:
            // A checkpoint as the turn starts (#1096). Named by the pane, never by the prompt: prompts never leave
            // Claude Code (`ClaudeHook.forwardedInput`).
            if input["hook_event_name"]?.stringValue == "UserPromptSubmit" {
                agentTurnBegan(pane, agent: .claude, now: now)
                takeCheckpoint(pane, title: String(localized: "Before a prompt in \(pane.title)", comment: "Checkpoint name (#1096): pane title"))
            }
        case .ended:
            pane.agentSignals.endedAt = now
            agentTurnEnded(pane, now: now)
            // Claude Code exited: its status-line usage goes with it (like a watched process exiting).
            if pane.agentUsage?.agent == .claude {
                pane.agentUsage = nil
                pane.agentSource = nil
                pane.agentSignals.hasUsage = false
                forgetAgentSession(pane)
                scheduleAgentRefresh()
            }
            dropSubagents(of: pane)
        case .subagent:
            return // handled above
        }
        noteHook(pane, state: state, notification: event.notification, now: now)
    }

    /// `agent.codex_hook`: a Codex hook payload as `cmds hook codex` forwards it. Codex runs hooks with its own
    /// environment, the shared app-server daemon's for most TUIs, so `paneID` (its `CMDS_PANE_ID`) is only a hint:
    /// the pane is the one running that Codex session (`CodexHook.targetPane`). Events no pane can be told for are
    /// dropped. PermissionRequest / Stop notify; every event updates the pane's agent state.
    func codexHook(paneID: String?, input: JSONValue) throws {
        guard let payload = CodexHook.payload(fromForwarded: input) else { return }
        let panes = codexPaneDirectories.map { id, cwd in
            CodexHook.Pane(paneID: id, cwd: cwd,
                           sessionID: self.pane(id: id).flatMap { $0.agentUsage?.agent == .codex ? $0.agentUsage?.sessionID : nil })
        }
        guard let target = CodexHook.targetPane(sessionID: payload.sessionID, cwd: payload.cwd, envPane: paneID, panes: panes),
              let pane = pane(id: target) else { return }
        let now = Date()
        pane.agentSignals.hookBusyFollowsSpinner = true
        let state: AgentSignals.HookState
        switch payload.event {
        case .needsInput: state = .needsInput
        case .finished, .interrupted: state = .finished
        case .working: state = .busy
        }
        noteHook(pane, state: state, notification: payload.event.notification, now: now)
    }

    /// Something waits for the metadata scan's figures (#1158): an agent at work, a Codex (its state comes from the
    /// scan), or a request to the socket API in the last `ScanPace.requestWindow` (the CLI, MCP, an orchestrating
    /// agent polling while no window shows). The scan keeps its full pace then.
    func needsTimelyScan(uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        if uptime - lastAPIRequestAt < ScanPace.requestWindow { return true }
        return workspaces.contains { workspace in
            workspace.panes.values.contains { pane in
                pane.agentActivity == .busy || pane.codexRolloutPath != nil || pane.agentUsage?.agent == .codex
                    || pane.agentSource == .codexSession
            }
        }
    }

    /// Records a hook's state for the pane (nil: the agent ended): working again clears an older notification; a
    /// notification raises attention.
    private func noteHook(_ pane: Pane, state: AgentSignals.HookState?, notification: ClaudeHook.Notification?, now: Date) {
        // The agent moved on: the screens kept for periodic checks are read again (#1158).
        pane.chatScreenCache.reset()
        pane.limitScreenCache.reset()
        pane.agentSignals.hook = state
        pane.agentSignals.hookAt = now
        if state == .busy {
            pane.agentSignals.workingHookAt = now
            clearNotification(of: pane, before: now)
        }
        if let notification {
            updateAgentActivity(pane, now: now, emitChange: false)
            raiseAttention(pane: pane, title: notification.title, body: notification.body)
        } else {
            updateAgentActivity(pane, now: now)
        }
    }

    /// Re-derives the pane's agent state from its signals. Working again after a notification clears that
    /// notification (attention and sidebar text). Emits a pane change only when the state changed.
    func updateAgentActivity(_ pane: Pane, now: Date = Date(), emitChange: Bool = true) {
        let activity = pane.agentSignals.activity(at: now)
        if activity == .busy, let busyAt = pane.agentSignals.lastBusyAt {
            // Evidence from right after the notification still belongs to the turn that raised it.
            clearNotification(of: pane, before: busyAt.addingTimeInterval(-AgentSignals.reportGrace))
        }
        guard activity != pane.agentActivity else { return }
        pane.agentActivity = activity
        if activity != .none { pane.agentEverSeen = true }
        followElementPoint(pane, activity: activity)
        if emitChange { emit(.pane(workspaceID: pane.workspaceID, paneID: pane.id)) }
    }

    /// The user typed in the pane: its notification has been seen (attention is already cleared by focusing).
    func paneDidReceiveKeyInput(_ pane: Pane) {
        if pane.ssh != nil { sshKeyPressed(pane) }
        // Not one that arrived while typing (the user may not have read it yet).
        clearNotification(of: pane, before: Date().addingTimeInterval(-1))
    }

    /// Clears the pane's attention and the workspace's notification text when they came from this pane before `date`.
    func clearNotification(of pane: Pane, before date: Date) {
        guard let workspace = workspace(id: pane.workspaceID) else { return }
        var changed = false
        if pane.attention, (pane.attentionDate ?? .distantPast) < date {
            clearAttention(pane)
            changed = true
        }
        if workspace.notificationPaneID == pane.id, (workspace.notificationDate ?? .distantPast) < date {
            workspace.clearNotificationText()
            changed = true
        }
        if changed { emit(.workspace(id: workspace.id)) }
    }

    /// Sidebar "Clear Notification": drops the workspace's notification text and the attention of all its panes.
    func clearNotification(workspaceID: String?) throws {
        let workspace = try resolveWorkspace(workspaceID)
        for pane in workspace.panes.values where pane.attention { clearAttention(pane) }
        workspace.clearNotificationText()
        emit(.workspace(id: workspace.id))
    }

    /// `agent.claude_status`: Claude Code's status-line JSON forwarded as is (`cmds-remote.sh hook claude-status`).
    /// No process to watch: the usage goes when the SSH connection drops, else after `unwatchedAgentTimeout`.
    func claudeStatus(paneID: String?, input: JSONValue, peer: pid_t? = nil) throws {
        // Read from the parsed request as it is (#1165).
        guard let usage = ClaudeStatusLine.usage(from: input) else {
            throw RPCError.invalidParams("input is not Claude Code status-line JSON")
        }
        try reportAgentUsage(paneID: paneID, usage: usage, pid: nil, peer: peer)
    }

    /// Codex's used-up windows changed (`AgentLimits.exhaustedReset`).
    static let codexLimitsDidChange = Notification.Name("cmdsCodexLimitsDidChange")

    /// At launch: the Codex (#227) and Antigravity (#290) limits of the last run that have not reset yet
    /// (`AgentLimitsStore`).
    func restoreAgentLimits(now: Date = Date()) {
        for agent in AgentLimitsStore.agents where agentLimitsByKind[agent] == nil {
            if let limits = AgentLimitsStore.load(supportDirectory: CmdsEnv.supportDirectoryURL(), agent: agent, now: now) {
                agentLimitsByKind[agent] = limits
            }
        }
    }

    private func saveAgentLimits(_ limits: AgentLimits) {
        do {
            try AgentLimitsStore.save(limits, supportDirectory: CmdsEnv.supportDirectoryURL())
        } catch {
            agentLog.error("saving \(limits.agent.rawValue, privacy: .public) limits failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// An agent's account limits as reported (status line); kept across launches for the agents in
    /// `AgentLimitsStore.agents` when they changed.
    func noteAgentLimits(_ limits: AgentLimits, now: Date = Date()) {
        if AgentLimitsStore.agents.contains(limits.agent), AgentLimitsStore.changed(agentLimitsByKind[limits.agent], limits) {
            saveAgentLimits(limits)
        }
        if limits.agent == .claude {
            claudeLimitsByAccount[limits.account ?? ""] = limits
        } else {
            agentLimitsByKind[limits.agent] = limits
        }
        // Claude Code's limits are per pane (its screen, its status line: `handleLimitHit`). Codex's per account: one
        // limit for all its windows. Not agy: its quota is per model group, so a used-up group says nothing of a pane.
        guard limits.agent == .codex, let reset = limits.exhaustedReset, reset > now,
              codexLimitPosted.map({ $0 <= now || abs($0.timeIntervalSince(reset)) > Self.sameLimitReset }) ?? true else { return }
        codexLimitPosted = reset
        let panes = workspaces.flatMap(\.orderedPanes).filter {
            $0.agentUsage?.agent == .codex && $0.agentSignals.workedSince(now.addingTimeInterval(-Self.limitHitRecentWork))
        }
        guard !panes.isEmpty else { return }
        NotificationCenter.default.post(name: Self.agentLimitHit, object: nil, userInfo: ["panes": panes.map(\.id), "resetsAt": reset])
    }

    /// Two resets of an account's limit this close are the same limit (reported again, rounded differently).
    static let sameLimitReset: TimeInterval = 15 * 60

    /// `agent.limits` (#290): an agent outside cmds' panes (agy in another terminal) reports only its account's limits.
    func reportAgentLimits(_ usage: AgentUsage, now: Date = Date()) throws {
        guard !usage.limits.isEmpty else { throw RPCError.invalidParams("usage has no limits") }
        noteAgentLimits(AgentLimits(agent: usage.agent, limits: usage.limits, plan: usage.plan, updatedAt: now))
        scheduleAgentRefresh()
    }

    /// Applies a metadata scan: drops usage of agents that exited, marks idle ones stale, takes Codex usage from its
    /// session files (a pane reporting through `agent.report` keeps that) and the newest Codex limits.
    /// The caller sends the usage update (`applyResourceUsage`) right after.
    func applyAgentScan(_ codex: CodexWatchResult, now: Date = Date()) {
        if let limits = codex.limits, limits.updatedAt > (agentLimitsByKind[.codex]?.updatedAt ?? .distantPast) {
            let resetChanged = limits.exhaustedReset != agentLimitsByKind[.codex]?.exhaustedReset
            noteAgentLimits(limits)
            // Schedules that follow Codex's limit (ScheduleRunner).
            if resetChanged { NotificationCenter.default.post(name: Self.codexLimitsDidChange, object: nil) }
        }
        codexPaneDirectories = Dictionary(uniqueKeysWithValues: codex.panes.map { ($0, codex.directories[$0]) })
        for workspace in workspaces {
            for pane in workspace.orderedPanes where pane.kind == .terminal {
                pane.codexRolloutPath = codex.paths[pane.id]
                restoreChatIfWanted(pane)
                checkLocalModelEnded(pane, now: now)
                var usage = pane.agentUsage
                var source = pane.agentSource
                switch source {
                case .report(let process)?:
                    let exited = process.map { !$0.isAlive } ?? false
                    let gone = exited || (process == nil && now.timeIntervalSince(usage?.updatedAt ?? now) > Self.unwatchedAgentTimeout)
                    if gone { (usage, source) = (nil, nil) }
                    // Only a process seen exiting ends the session; an idle remote agent may still be running.
                    if exited {
                        forgetAgentSession(pane)
                        pane.agentSignals.endedAt = now
                        dropSubagents(of: pane)
                    }
                case .codexSession?:
                    if !codex.panes.contains(pane.id) {
                        (usage, source) = (nil, nil)
                        forgetAgentSession(pane)
                        pane.agentSignals.endedAt = now
                    }
                case nil:
                    break
                }
                if source == nil || source == .codexSession, var fresh = codex.usage[pane.id] {
                    // A local model's agent (#1121): no cost, no account limits.
                    if let local = pane.localModel { fresh = LocalModelLaunch.scrubbed(fresh, model: local.launch.model) }
                    usage = fresh
                    source = .codexSession
                    if fresh != pane.agentUsage {
                        rememberAgentSession(pane, usage: fresh)
                        // Codex wrote to its session file: it is working.
                        if let old = pane.agentUsage, fresh.updatedAt > old.updatedAt { pane.agentSignals.reportChangedAt = fresh.updatedAt }
                    }
                }
                if var current = usage {
                    current.stale = now.timeIntervalSince(current.updatedAt) > Self.agentStaleAfter ? true : nil
                    usage = current
                }
                let appearedOrGone = (usage?.agent) != (pane.agentUsage?.agent)
                pane.agentSource = source
                pane.agentSignals.hasUsage = usage != nil
                // Also on every scan: spinners stop, busy times out.
                updateAgentActivity(pane, now: now, emitChange: !appearedOrGone)
                guard usage != pane.agentUsage else { continue }
                pane.agentUsage = usage
                if appearedOrGone { emit(.pane(workspaceID: workspace.id, paneID: pane.id)) }
            }
        }
        // Claude Code that runs without reporting (AppController+SilentClaude, #360).
        checkSilentClaudes(now: now)
    }

    private static let agentRefreshDelay: TimeInterval = 0.25

    /// Reports arrive often; redraw usage labels (sidebar, phone) at most a few times a second.
    func scheduleAgentRefresh() {
        guard !agentRefreshScheduled else { return }
        agentRefreshScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.agentRefreshDelay) { [weak self] in
            MainActor.assumeIsolated {
                self?.agentRefreshScheduled = false
                self?.usageSubject.send()
            }
        }
    }
}

/// What a pane's status reports repeat, worked out once (#1165): Claude Code reports about once a second per agent,
/// mostly with the same figures, session, title and account.
struct AgentReportMemo {
    struct OwnKey: Equatable {
        var sessionID: String?
        var agent: AgentKind
        var group: pid_t
        var pid: Int32?
    }

    /// How long a sender's `PaneProcessProbe.runs` verdict is kept for the same `OwnKey`.
    static let ownFor: TimeInterval = 10
    /// How long the account found for a config directory is kept (`ClaudeAccounts.account(forConfigDir:)` resolves
    /// symbolic links on disk).
    static let accountFor: TimeInterval = 60

    /// `agent.report`'s usage as sent (without `updatedAt`) and decoded.
    var usage: (raw: JSONValue, usage: AgentUsage)?
    var own: (key: OwnKey, verdict: Bool, at: TimeInterval)?
    /// The pane title and `AgentResume.cleanTitle` of it.
    var title: (raw: String, clean: String?)?
    /// The config directory reported, the accounts then, and the account name found for it.
    var account: (configDir: String, accounts: [ClaudeAccount], name: String?, at: TimeInterval)?

    /// `AgentResume.cleanTitle(title)`, worked out again only when the title changed.
    mutating func cleanTitle(_ title: String) -> String? {
        if let known = self.title, known.raw == title { return known.clean }
        let clean = AgentResume.cleanTitle(title)
        self.title = (title, clean)
        return clean
    }
}
