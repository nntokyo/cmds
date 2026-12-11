import AppKit
import CmdsCore
import os

private let assistantLog = Logger(subsystem: "tokyo.n-n.cmds", category: "assistant")

/// Follow-through (#243): sessions the assistant gave a task to, announced when their agent is done or needs the
/// user (Settings › Assistant › Report on tasks I gave).
@available(macOS 26.0, *)
extension AssistantController {
    /// A workspace or pane changed: the recognition vocabulary follows the titles, and the sessions given a task are
    /// checked for their agent's state (the state the app already tracks; no screen is read).
    func stateChanged(_ change: StateChange) {
        // The waiting orb turns orange when a workspace needs the user.
        schedulePresenceUpdate()
        switch change {
        case .workspaces, .workspace: updateVocabulary()
        case .pane, .notification: break
        }
        announceWaitingAgents()
        guard !taskWatch.entries.isEmpty else { return }
        for entry in taskWatch.entries {
            guard let pane = controller.pane(id: entry.paneID), pane.workspaceID == entry.workspaceID,
                  let workspace = controller.workspace(id: entry.workspaceID) else {
                taskWatch.forget(paneID: entry.paneID)
                continue
            }
            let question = workspace.notificationPaneID == pane.id ? workspace.notificationText : nil
            if let event = taskWatch.update(paneID: pane.id, activity: pane.agentActivity, question: question, now: Date()) {
                announce(event)
            }
        }
    }

    /// Any agent that starts waiting for the user, when Tell me when any agent needs me is on (#605, #243 P2). Sessions
    /// the follow-through already reports are left to it. Off (or the assistant off): forgotten, so turning it on
    /// announces only waits that start afterwards.
    private func announceWaitingAgents() {
        guard announcesWaiting, isOn else {
            waitWatch.reset()
            waitingPanes = []
            return
        }
        var states: [(paneID: String, activity: AgentActivity)] = []
        for workspace in controller.workspaces {
            for pane in workspace.orderedPanes where pane.terminal != nil {
                states.append((pane.id, pane.agentActivity))
            }
        }
        let followed = reportsTasks ? Set(taskWatch.entries.map(\.paneID)) : []
        let started = waitWatch.update(states, skip: followed, now: Date())
        guard !started.isEmpty else { return }
        assistantLog.info("assistant: \(started.count, privacy: .public) agent(s) started waiting")
        waitingPanes += started.filter { !waitingPanes.contains($0) }
        tick()
    }

    /// The sentence for the panes that started waiting, said when the assistant is free (`tick`): only those still
    /// waiting now (answered meanwhile, during a call: dropped), one with its question, several as one sentence.
    func waitingReport() -> String? {
        let panes = waitingPanes.compactMap { id -> (pane: Pane, workspace: Workspace)? in
            guard let pane = controller.pane(id: id), pane.agentActivity == .needsInput,
                  let workspace = controller.workspace(id: pane.workspaceID) else { return nil }
            return (pane, workspace)
        }
        waitingPanes = []
        let strings = AssistantStrings.localized
        guard let (pane, workspace) = panes.first else { return nil }
        guard panes.count == 1 else {
            var titles: [String] = []
            for (_, workspace) in panes where !titles.contains(workspace.displayTitle) { titles.append(workspace.displayTitle) }
            return strings(.agentsNeedYou(workspaces: strings.list(titles)))
        }
        let agent = pane.agentUsage?.agent.displayName ?? workspace.primaryAgent?.usage.agent.displayName
            ?? String(localized: "The agent", comment: "Assistant: an agent of unknown kind, as in “The agent in api needs you.”")
        let question = (workspace.notificationPaneID == pane.id ? workspace.notificationText : nil)
            .map(AssistantReport.clip).flatMap { $0.isEmpty ? nil : $0 }
        return strings(question.map { .taskAsks(agent: agent, workspace: workspace.displayTitle, question: $0) }
                       ?? .taskNeedsYou(agent: agent, workspace: workspace.displayTitle))
    }

    /// One sentence about a session given a task, when the setting is on: now if the assistant is free, else after.
    private func announce(_ event: AssistantTaskWatch.Event) {
        guard reportsTasks, isOn else { return }
        let strings = AssistantStrings.localized
        let text: String
        switch event {
        case .finished(let agent, let id):
            text = strings(.taskDone(agent: agent, workspace: controller.workspace(id: id)?.displayTitle ?? agent))
        case .needsInput(let agent, let id, let question):
            let title = controller.workspace(id: id)?.displayTitle ?? agent
            text = strings(question.map { .taskAsks(agent: agent, workspace: title, question: $0) } ?? .taskNeedsYou(agent: agent, workspace: title))
        }
        assistantLog.info("assistant follow-through on a task it gave")
        announcements.append(text)
        tick()
    }
}
