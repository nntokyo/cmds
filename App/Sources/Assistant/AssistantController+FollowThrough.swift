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

    /// Any agent that starts waiting for the user, when Tell me when any agent needs me is on (#243 P2). Sessions the
    /// follow-through already reports are left to it. Off (or the assistant off): forgotten, so turning it on announces
    /// only waits that start afterwards.
    private func announceWaitingAgents() {
        guard announcesWaiting, isOn else {
            waitWatch.reset()
            return
        }
        var states: [(paneID: String, activity: AgentActivity)] = []
        var panes: [String: (pane: Pane, workspace: Workspace)] = [:]
        for workspace in controller.workspaces {
            for pane in workspace.orderedPanes where pane.terminal != nil {
                states.append((pane.id, pane.agentActivity))
                panes[pane.id] = (pane, workspace)
            }
        }
        for paneID in waitWatch.update(states, now: Date()) {
            guard let (pane, workspace) = panes[paneID], !(reportsTasks && taskWatch.isWatching(paneID: paneID)) else { continue }
            let agent = pane.agentUsage?.agent.displayName ?? workspace.primaryAgent?.usage.agent.displayName
                ?? String(localized: "The agent", comment: "Assistant: an agent of unknown kind, as in “The agent in api needs you.”")
            let question = workspace.notificationPaneID == pane.id ? workspace.notificationText : nil
            announce(.needsInput(agent: agent, workspaceID: workspace.id,
                                 question: question.map(AssistantReport.clip).flatMap { $0.isEmpty ? nil : $0 }),
                     always: true)
        }
    }

    /// One sentence about a session given a task, when the setting is on: now if the assistant is free, else after.
    /// `always`: for any agent (Tell me when any agent needs me), not a task it gave.
    private func announce(_ event: AssistantTaskWatch.Event, always: Bool = false) {
        guard always || reportsTasks, isOn else { return }
        let strings = AssistantStrings.localized
        let text: String
        switch event {
        case .finished(let agent, let id):
            text = strings(.taskDone(agent: agent, workspace: controller.workspace(id: id)?.displayTitle ?? agent))
        case .needsInput(let agent, let id, let question):
            let title = controller.workspace(id: id)?.displayTitle ?? agent
            text = strings(question.map { .taskAsks(agent: agent, workspace: title, question: $0) } ?? .taskNeedsYou(agent: agent, workspace: title))
        }
        assistantLog.info("assistant follow-through: \(always ? "an agent waits" : "a task it gave", privacy: .public)")
        announcements.append(text)
        tick()
    }
}
