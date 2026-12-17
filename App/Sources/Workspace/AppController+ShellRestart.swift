import AppKit
import CmdsCore

/// A local pane's shell cut off under a running agent (#942): the pane, its id, tag, workspace and schedule target
/// stay; a new shell starts in it and the agent's session is offered for resuming, as after a restart of cmds.
extension AppController {
    /// Called when the pane's terminal closed; true when a new shell was started instead of closing the pane.
    func restartCutOffShell(_ pane: Pane, now: Date = Date()) -> Bool {
        guard ShellRestart.shouldRestart(localTerminal: pane.kind == .terminal && pane.ssh == nil && pane.preview == nil,
                                         agentOnScreen: pane.agentSignals.titleGlyph != nil,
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
        if pane.agentUsage != nil {
            pane.agentUsage = nil
            pane.agentSource = nil
            scheduleAgentRefresh()
        }
        offerResumeAfterDisconnect(pane)
        updateAgentActivity(pane, now: now, emitChange: false)
        if workspace.focusedPaneID == pane.id, workspace.id == selectedWorkspaceID {
            pane.focus()
        }
        emit(.pane(workspaceID: pane.workspaceID, paneID: pane.id))
        emit(.workspace(id: pane.workspaceID))
        return true
    }
}
