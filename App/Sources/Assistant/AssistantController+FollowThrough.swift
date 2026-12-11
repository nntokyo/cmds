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

    /// Any agent that starts waiting for the user (Tell me when any agent needs me, #605) or finishes its turn (Tell me
    /// when any agent is done, #610), #243 P2. Sessions the follow-through already reports are left to it. A setting
    /// turned on or off (or the assistant): everything followed is forgotten, so only what happens afterwards is said.
    func announceWaitingAgents(fromTick: Bool = false) {
        let kinds = (waiting: announcesWaiting && isOn, done: announcesDone && isOn)
        if kinds != watchedKinds {
            // Turned on or off: what was followed for the other choice (a wait, a turn going on) starts afresh.
            watchedKinds = kinds
            waitWatch.reset()
            waitingPanes = []
            finishedPanes = []
        }
        guard kinds.waiting || kinds.done else { return }
        var states: [(paneID: String, activity: AgentActivity)] = []
        for workspace in controller.workspaces {
            for pane in workspace.orderedPanes where pane.terminal != nil {
                states.append((pane.id, pane.agentActivity))
            }
        }
        let followed = reportsTasks ? Set(taskWatch.entries.map(\.paneID)) : []
        let changes = waitWatch.changes(states, skip: followed, now: Date())
        let waiting = announcesWaiting ? changes.waiting : []
        let finished = announcesDone ? changes.finished : []
        guard !waiting.isEmpty || !finished.isEmpty else { return }
        assistantLog.info("assistant: \(waiting.count, privacy: .public) agent(s) started waiting, \(finished.count, privacy: .public) finished")
        waitingPanes += waiting.filter { !waitingPanes.contains($0) }
        finishedPanes += finished.filter { !finishedPanes.contains($0) }
        if !fromTick { tick() }
    }

    /// The sentences for the panes that started waiting or finished, said when the assistant is free (`tick`): only
    /// those still in that state now (answered or working again meanwhile, during a call: dropped). A wait comes
    /// first; one pane with its question or agent, several as one sentence.
    func waitingReport() -> String? {
        func panes(_ ids: [String], in activity: AgentActivity) -> [(pane: Pane, workspace: Workspace)] {
            ids.compactMap { id in
                guard let pane = controller.pane(id: id), pane.agentActivity == activity,
                      let workspace = controller.workspace(id: pane.workspaceID) else { return nil }
                return (pane, workspace)
            }
        }
        let waiting = panes(waitingPanes, in: .needsInput)
        let finished = panes(finishedPanes, in: .idle)
        waitingPanes = []
        finishedPanes = []
        let strings = AssistantStrings.localized
        func titles(_ panes: [(pane: Pane, workspace: Workspace)]) -> String {
            var titles: [String] = []
            for (_, workspace) in panes where !titles.contains(workspace.displayTitle) { titles.append(workspace.displayTitle) }
            return strings.list(titles)
        }
        func agent(_ pane: Pane, _ workspace: Workspace) -> String {
            pane.agentUsage?.agent.displayName ?? workspace.primaryAgent?.usage.agent.displayName
                ?? String(localized: "The agent", comment: "Assistant: an agent of unknown kind, as in “The agent in api needs you.”")
        }
        var sentences: [String] = []
        if waiting.count == 1, let (pane, workspace) = waiting.first {
            let question = (workspace.notificationPaneID == pane.id ? workspace.notificationText : nil)
                .map(AssistantReport.clip).flatMap { $0.isEmpty ? nil : $0 }
            sentences.append(strings(question.map { .taskAsks(agent: agent(pane, workspace), workspace: workspace.displayTitle, question: $0) }
                                     ?? .taskNeedsYou(agent: agent(pane, workspace), workspace: workspace.displayTitle)))
        } else if waiting.count > 1 {
            sentences.append(strings(.agentsNeedYou(workspaces: titles(waiting))))
        }
        if finished.count == 1, let (pane, workspace) = finished.first {
            sentences.append(strings(.taskDone(agent: agent(pane, workspace), workspace: workspace.displayTitle)))
        } else if finished.count > 1 {
            sentences.append(strings(.agentsDone(workspaces: titles(finished))))
        }
        return sentences.isEmpty ? nil : strings.joined(sentences)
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
