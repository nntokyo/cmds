import AppKit
import CmdsCore

/// A local pane's shell cut off under a running agent (#942): the pane, its id, tag, workspace and schedule target
/// stay; a new shell starts in it and the agent's session is offered for resuming, as after a restart of cmds.
extension AppController {
    /// Called when the pane's terminal closed; true when a new shell was started instead of closing the pane.
    func restartCutOffShell(_ pane: Pane, now: Date = Date()) -> Bool {
        // The shell went: a local model's agent (#1121) went with it (its session is never offered, `localModelSessionIDs`).
        endLocalModel(pane)
        let signals = pane.agentSignals
        // An end seen before the agent's title last changed belongs to an earlier agent in this pane.
        let endedAt = signals.endedAt.flatMap { $0 > (signals.titleChangedAt ?? .distantPast) ? $0 : nil }
        guard ShellRestart.shouldRestart(localShell: pane.kind == .terminal && pane.ssh == nil && pane.preview == nil
                                            && !pane.startedWithCommand,
                                         agentOnScreen: signals.titleGlyph != nil, agentEndedAt: endedAt,
                                         lastRestart: pane.shellRestartedAt, now: now),
              let workspace = workspace(id: pane.workspaceID) else { return false }
        NSLog("cmds: the shell of pane \(pane.id) ended under a running agent; starting a new shell in it")
        pane.shellRestartedAt = now
        let account = pane.claudeAccount.flatMap { claudeAccounts.account(named: $0) }
        let config = localLaunchConfig(paneID: pane.id, workspace: workspace, cwd: pane.workingDirectory,
                                       command: nil, account: account)
        pane.attach(terminal: TerminalEngineProvider.shared.makeSurface(config: config))
        // The agent went with the old shell: its state here is gone; its session is offered for resuming.
        pane.agentSignals = AgentSignals()
        pane.agentSignals.endedAt = now
        pane.resetAgentTitle()
        dropSubagents(of: pane)
        if pane.agentUsage != nil {
            pane.agentUsage = nil
            pane.agentSource = nil
            scheduleAgentRefresh()
        }
        // The agent's exit hook ran as it was hung up and dropped its session: it was cut off, not quit.
        if pane.agentSession == nil, let forgotten = pane.forgottenSession,
           now.timeIntervalSince(forgotten.at) < ShellRestart.separateExitGap {
            pane.agentSession = forgotten.session
            scheduleSave()
        }
        pane.forgottenSession = nil
        // A turn the kill cut short is told to go on, as after a restart of cmds (a local Claude Code session).
        if let session = pane.agentSession, session.agent == .claude, session.host == nil,
           ClaudeTurnState.cutOff(sessionID: session.sessionID, configDir: session.configDir) == true {
            pane.resumeInterrupted = true
        }
        let resumes = pane.shellRestarts.resumes(at: now)
        offerResumeAfterDisconnect(pane, byItself: resumes)
        // Said once, not after each further restart.
        if AgentResumeSettings.mode == .always, pane.resumeOffer != nil,
           pane.shellRestarts.inARow == ShellRestartCount.maxInARow + 1 {
            raiseAttention(pane: pane, title: String(localized: "Agent not resumed", comment: "notification (#1217): the shell was cut off under its agent again and again"),
                           body: String(localized: "This pane’s shell ended \(pane.shellRestarts.inARow) times in a row while its agent ran. Resume it from the bar at the top of the pane.", comment: "notification (#1217)"),
                           level: .warning)
        }
        updateAgentActivity(pane, now: now, emitChange: false)
        if workspace.focusedPaneID == pane.id, workspace.id == selectedWorkspaceID, !consoleHasKeyboard {
            pane.focus()
        }
        emit(.pane(workspaceID: pane.workspaceID, paneID: pane.id))
        emit(.workspace(id: pane.workspaceID))
        return true
    }
}
