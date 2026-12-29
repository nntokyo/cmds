import AppKit
import CmdsCore

/// Agent turns (docs/guide/ai-agents.md "Turn log", #1096): `agentTurnTracker` follows each Claude Code pane's
/// current turn from its hooks and status-line reports; finished turns go to `agentTurns` (`agent-turns.json`,
/// written with the session, at most every five minutes) and Window › Agent Turns lists them across panes with their
/// cost. Prompts are never kept.
extension AppController {
    private static var agentTurnsSaveBlocked = false
    /// How often finished turns are logged without a next prompt, and turns of closed panes are ended.
    static let agentTurnSweepInterval: TimeInterval = 20

    static func loadAgentTurns() -> AgentTurnLog {
        let loaded = AgentTurnLogStore.load(from: AgentTurnLogStore.url())
        if let error = loaded.error {
            if let moved = loaded.movedAside {
                NSLog("cmds: could not read the agent turn log (\(error)); moved it to \(moved.path)")
            } else {
                NSLog("cmds: could not read the agent turn log (\(error)); not saving it this run")
                agentTurnsSaveBlocked = true
            }
        }
        return loaded.log
    }

    /// What is not written now stays dirty: the sweep writes it once it is due, and cmds when it quits (`force`).
    func saveAgentTurnsIfNeeded(force: Bool = false) {
        guard agentTurnsDirty, !Self.agentTurnsSaveBlocked, agentTurnLogSpacing.take(at: Date(), force: force) else { return }
        agentTurnsDirty = false
        SessionStore.queue.save("agent turn log", AgentTurnLogStore.content(agentTurns, to: AgentTurnLogStore.url()))
    }

    /// Edit › Clear in the Agent Turns window.
    func clearAgentTurns() {
        agentTurns.removeAll()
        agentTurnsDirty = true
        saveAgentTurnsIfNeeded(force: true)
        NotificationCenter.default.post(name: .agentTurnsChanged, object: self)
    }

    /// `UserPromptSubmit` in `pane`.
    func agentTurnBegan(_ pane: Pane, agent: AgentKind, now: Date) {
        let context = AgentTurnTracker.Context(workspace: workspaces.first { $0.id == pane.workspaceID }?.title,
                                               pane: pane.title,
                                               account: pane.ssh == nil && pane.localModel == nil ? pane.claudeAccount : nil)
        let usage = pane.agentUsage?.agent == agent ? pane.agentUsage : nil
        logAgentTurn(agentTurnTracker.begin(paneID: pane.id, at: now, usage: usage, agent: agent, context: context))
        startAgentTurnSweep()
    }

    func agentTurnFinished(_ pane: Pane, now: Date) { agentTurnTracker.finish(paneID: pane.id, at: now) }

    func agentTurnReported(_ pane: Pane, usage: AgentUsage, now: Date) {
        logAgentTurn(agentTurnTracker.report(paneID: pane.id, usage: usage, at: now))
    }

    func agentTurnEnded(_ pane: Pane, now: Date) { logAgentTurn(agentTurnTracker.close(paneID: pane.id, at: now)) }

    /// cmds quits: the turns still open are logged as they are.
    func endAllAgentTurns() {
        let now = Date()
        for id in agentTurnTracker.openPaneIDs.sorted() { logAgentTurn(agentTurnTracker.close(paneID: id, at: now)) }
    }

    func logAgentTurn(_ turn: AgentTurn?) {
        guard let turn else { return }
        agentTurns.append(turn)
        agentTurnsDirty = true
        scheduleSave()
        NotificationCenter.default.post(name: .agentTurnsChanged, object: self)
    }

    private func startAgentTurnSweep() {
        guard agentTurnTimer == nil else { return }
        let timer = Timer(timeInterval: Self.agentTurnSweepInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sweepAgentTurns() }
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        agentTurnTimer = timer
    }

    private func sweepAgentTurns() {
        let now = Date()
        for turn in agentTurnTracker.settled(at: now) { logAgentTurn(turn) }
        for id in agentTurnTracker.openPaneIDs where pane(id: id).map({ $0.isClosing }) ?? true {
            logAgentTurn(agentTurnTracker.close(paneID: id, at: now))
        }
        saveAgentTurnsIfNeeded()
        if agentTurnTracker.openPaneIDs.isEmpty, !agentTurnsDirty || Self.agentTurnsSaveBlocked {
            agentTurnTimer?.invalidate()
            agentTurnTimer = nil
        }
    }
}

extension Notification.Name {
    /// A turn was added to `AppController.agentTurns`, or the log was cleared.
    static let agentTurnsChanged = Notification.Name("cmds.agentTurnsChanged")
}
