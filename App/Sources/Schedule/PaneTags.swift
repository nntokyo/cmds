import Foundation
import CmdsCore

/// Schedule tags of panes (`Pane.scheduleTag`): how a `sendText` schedule (and a `continueSession` one,
/// `ContinueSession.paneTag`) finds its pane again after a relaunch, when pane ids are reassigned. Saved in
/// `session.json` (`paneTags`), given only when a schedule names a pane.
extension AppController {
    /// Every pane as a `sendText` target could match it (`ScheduleTarget.resolve`).
    func scheduleTargetCandidates() -> [ScheduleTarget.Candidate] {
        workspaces.flatMap { workspace in
            workspace.orderedPanes.map { pane in
                ScheduleTarget.Candidate(paneID: pane.id, workspaceID: workspace.id, workspaceTitle: workspace.title,
                                         tag: pane.scheduleTag, isLocalTerminal: Self.isScheduleTarget(pane))
            }
        }
    }

    /// The pane `target` names now, if exactly one does.
    func resolveScheduleTarget(_ target: PaneTarget) -> ScheduleTarget.Resolution {
        ScheduleTarget.resolve(target, in: scheduleTargetCandidates())
    }

    /// A local terminal pane that is not closing: the only kind a schedule types into by target.
    static func isScheduleTarget(_ pane: Pane) -> Bool {
        pane.kind == .terminal && pane.ssh == nil && !pane.isClosing
    }

    /// The pane's tag, given now if it has none (unique among all panes); saved with the session.
    func scheduleTag(for pane: Pane) -> String {
        if let tag = pane.scheduleTag { return tag }
        let taken = Set(workspaces.flatMap(\.orderedPanes).compactMap(\.scheduleTag))
        let tag = ScheduleIDs.make(prefix: ScheduleIDs.paneTagPrefix, taken: taken)
        pane.scheduleTag = tag
        scheduleSave()
        emit(.workspace(id: pane.workspaceID))  // `pane.list` shows it (#733)
        return tag
    }

    /// The pane's agent reported its session (#919): a tagged pane's session is noted (`TagHandover`); a pane without a
    /// tag takes the tag of a lost pane whose conversation it now runs, so schedules, kept instructions and team orders
    /// aimed at that pane come here.
    func followTag(_ pane: Pane, session: AgentSession, now: Date) {
        // Only the pane's own agent: one started in the background from another pane's shell reports for that pane.
        if case .report = pane.agentSource, !pane.agentReportIsOwn { return }
        guard Self.isScheduleTarget(pane) else { return }
        let id = session.sessionID
        if let tag = pane.scheduleTag {
            // The same conversation in another tagged pane too (resumed twice): its record stays with that pane.
            let elsewhere = workspaces.flatMap(\.orderedPanes).contains {
                $0 !== pane && $0.scheduleTag != nil && $0.agentSession?.sessionID == id
            }
            if elsewhere { return }
            let known = tagSessions.first { $0.tag == tag }
            guard known?.sessionID != session.sessionID || now.timeIntervalSince(known?.seenAt ?? .distantPast) > 3600 else { return }
            TagHandover.note(tag: tag, sessionID: session.sessionID, now: now, in: &tagSessions)
            scheduleSave()
            return
        }
        // The copies it was resumed from count only while the lineage is this conversation's (not after `/clear`).
        let ids = pane.sessionLineage.contains(id) ? pane.sessionLineage + [id] : [id]
        guard tagSessions.contains(where: { ids.contains($0.sessionID) }) else { return }
        let live = Set(workspaces.flatMap(\.orderedPanes).compactMap(\.scheduleTag))
        guard let tag = TagHandover.tag(for: ids, records: tagSessions, liveTags: live, now: now) else { return }
        NSLog("cmds: pane \(pane.id) runs the conversation of the lost pane tagged \(tag); it takes that tag")
        pane.scheduleTag = tag
        TagHandover.note(tag: tag, sessionID: session.sessionID, now: now, in: &tagSessions)
        scheduleSave()
        emit(.workspace(id: pane.workspaceID))
    }

    /// A pane the user closed: its tag is handed to no other pane.
    func forgetTagSession(_ tag: String) {
        let before = tagSessions.count
        tagSessions.removeAll { $0.tag == tag }
        if tagSessions.count != before { scheduleSave() }
    }

    /// Restoring a workspace (launch, `state.import`): its panes get their saved tags, unless another pane already has
    /// one (a tag never names two panes) or the pane is not a local terminal.
    func restoreScheduleTags(_ saved: [SessionState.PaneTag]?, in workspace: Workspace) {
        guard let saved, !saved.isEmpty, let root = workspace.root else { return }
        let ids = root.paneIDs
        let entries = saved.compactMap { entry -> (Pane, String)? in
            guard let pane = ids[safe: entry.paneIndex].flatMap({ workspace.panes[$0] }), Self.isScheduleTarget(pane) else {
                return nil
            }
            return (pane, entry.tag)
        }
        let taken = Set(workspaces.filter { $0 !== workspace }.flatMap(\.orderedPanes).compactMap(\.scheduleTag))
        let kept = ScheduleTarget.uniqueTags(entries.map(\.1), taken: taken)
        for ((pane, _), tag) in zip(entries, kept) { pane.scheduleTag = tag }
    }
}
