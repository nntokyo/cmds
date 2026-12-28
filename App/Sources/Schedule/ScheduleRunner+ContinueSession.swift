import AppKit
import CmdsCore

/// `continueSession` runs: the pane holding the Claude Code or Codex session gets the prompt; a session that is not
/// running is resumed first, in its pane or in a new background workspace.
extension ScheduleRunner {
    /// The pane a run cmds made after a switch or a restart belongs to (`ownPaneOnly`): its tag only, never a search.
    func ownPane(_ action: ContinueSession) -> Pane? {
        guard let tag = action.paneTag, case .pane(let paneID) = controller.resolveScheduleTarget(.tag(tag)) else { return nil }
        return controller.workspaces.flatMap(\.orderedPanes).first { $0.id == paneID }
    }

    func beginContinue(_ run: ActiveScheduleRun, _ action: ContinueSession, account: ClaudeAccount?, now: Date) {
        let id = action.sessionID
        // A local model's session (#1121): a resume would run on an account, not the model.
        if controller.isLocalModelSession(id) { return finish(run, .failed, .resumeNotPossible) }
        let pane: Pane
        // Runs cmds makes after a switch or a restart (#858): that pane only. Searching elsewhere, or opening a
        // workspace, would resume the session a second time while its pane goes on with Claude Code's copy of it.
        if action.ownPaneOnly {
            guard let own = ownPane(action) else { return finish(run, .skipped, .paneNotFound) }
            // Told on the pane itself (its attention names it), not in an anonymous notification per pane.
            run.record.pane = own.id
            let holds = sessionRecord(id, agent: action.agent, in: own) != nil
            if let usage = own.agentUsage, usage.agent == action.agent, let running = usage.sessionID {
                // The agent reports its session or Claude Code's copy of it (the pane's lineage, #858); another id is
                // another session.
                guard running == id || own.sessionLineage.contains(running) || own.lineageCheck == running else {
                    return finish(run, .skipped, .sessionMovedOn)
                }
            } else if own.agentUsage == nil, !holds {
                // Nothing running and nothing to resume (dismissed, or the agent exited and was forgotten).
                return finish(run, .skipped, .agentNotRunning)
            } else if !holds, own.agentUsage?.agent != action.agent {
                return finish(run, .skipped, .sessionMovedOn)
            }
            pane = own
            return continueIn(pane, run, action, account: account, now: now)
        }
        switch sessionPane(action) {
        case .pane(let found):
            pane = found
        case .ambiguous:
            // Several panes hold it and the schedule's own pane is not one of them: never guess.
            return finish(run, .skipped, .ambiguousSession)
        case .none:
            // (c) No pane holds it: resume it in a new background workspace, in its folder (the schedule's, else the
            // one Recent Sessions remembers, with the session's account, #777).
            let known = controller.agentHistory.local(action.agent, id: id)
            guard let folder = action.cwd ?? known?.cwd else { return finish(run, .failed, .sessionNotFound) }
            guard let cwd = existingFolder(folder) else { return finish(run, .failed, .folderMissing) }
            let session = resumeSession(action, cwd: cwd, account: account, remembered: known, now: now)
            guard let command = AgentResume.command(for: AgentResume.placed(session)) else { return finish(run, .failed, .resumeNotPossible) }
            openWorkspace(for: run, title: run.schedule.name, cwd: cwd, account: account)
            return plan(run, [.shell(command: command, resume: session), .agent(prompt: action.prompt)],
                        expect: ScheduleRunTiming.Expectation(agent: action.agent, sessionID: id, startsAgent: true, ownsPane: true),
                        now: now)
        }
        continueIn(pane, run, action, account: account, now: now)
    }

    /// The session is in `pane` (running, remembered or offered): (a) prompt it, or (b) resume it there first.
    private func continueIn(_ pane: Pane, _ run: ActiveScheduleRun, _ action: ContinueSession, account: ClaudeAccount?,
                            now: Date) {
        let id = action.sessionID
        guard claim(pane, for: run) else { return }
        if let usage = pane.agentUsage {
            // (a) Running: only the same session (or, for a run made for this pane, its copy), under the run's account
            // (else an automatic switch moved it).
            let copy = action.ownPaneOnly && usage.sessionID.map { pane.sessionLineage.contains($0) || pane.lineageCheck == $0 } == true
            guard usage.agent == action.agent, usage.sessionID == id || copy else { return finish(run, .skipped, .differentSession) }
            if action.agent == .claude, let wanted = run.record.account, let current = controller.currentAccount(of: pane),
               current.caseInsensitiveCompare(wanted) != .orderedSame {
                return finish(run, .skipped, .movedToOtherAccount)
            }
            return plan(run, [.agent(prompt: action.prompt)],
                        expect: ScheduleRunTiming.Expectation(agent: action.agent, sessionID: id, startsAgent: false, ownsPane: false),
                        now: now)
        }
        if pane.resumeRequestedAt != nil, pane.resumeOffer?.sessionID == id {
            // A resume is queued already: it starts the agent; the prompt follows.
            return plan(run, [.agent(prompt: action.prompt)],
                        expect: ScheduleRunTiming.Expectation(agent: action.agent, sessionID: id, startsAgent: true, ownsPane: false),
                        now: now)
        }
        // (b) At a shell: type the resume command (under the run's account), then the prompt.
        let remembered = sessionRecord(id, agent: action.agent, in: pane)
        let cwd = remembered?.cwd ?? action.cwd
        let session = resumeSession(action, cwd: cwd, account: account, remembered: remembered, now: now)
        guard let command = AgentResume.command(for: AgentResume.placed(session)) else { return finish(run, .failed, .resumeNotPossible) }
        plan(run, [.shell(command: command, resume: session), .agent(prompt: action.prompt)],
             expect: ScheduleRunTiming.Expectation(agent: action.agent, sessionID: id, startsAgent: true, ownsPane: false),
             now: now)
    }

    enum SessionPane {
        case pane(Pane)
        case none
        case ambiguous
    }

    /// The local terminal pane holding the action's session (`ScheduleRunTiming.sessionPane`): running it, else
    /// remembering or offering it; the schedule's own pane first.
    func sessionPane(_ action: ContinueSession) -> SessionPane {
        let id = action.sessionID
        let panes = controller.workspaces.flatMap(\.orderedPanes).filter(AppController.isScheduleTarget)
        let running = panes.filter { $0.agentUsage?.agent == action.agent && $0.agentUsage?.sessionID == id }
        let remembering = panes.filter { pane in
            !running.contains { $0 === pane } && sessionRecord(id, agent: action.agent, in: pane) != nil
        }
        // The schedule's own pane, by its tag (pane ids change when cmds restarts).
        var preferred: String?
        if let tag = action.paneTag, case .pane(let id) = controller.resolveScheduleTarget(.tag(tag)) { preferred = id }
        switch ScheduleRunTiming.sessionPane(preferred: preferred, running: running.map(\.id),
                                             remembering: remembering.map(\.id)) {
        case .pane(let paneID): return panes.first { $0.id == paneID }.map(SessionPane.pane) ?? .none
        case .none: return .none
        case .ambiguous: return .ambiguous
        }
    }

    func sessionRecord(_ id: String, agent: AgentKind, in pane: Pane) -> AgentSession? {
        [pane.resumeOffer, pane.agentSession].compactMap { $0 }.first { $0.agent == agent && $0.sessionID == id }
    }

    /// The session to resume: its remembered details, under `account` (else the account it had; Claude Code only).
    private func resumeSession(_ action: ContinueSession, cwd: String?, account: ClaudeAccount?, remembered: AgentSession?,
                               now: Date) -> AgentSession {
        var session = remembered ?? AgentSession(agent: action.agent, sessionID: action.sessionID)
        session.cwd = cwd.map { ($0 as NSString).expandingTildeInPath } ?? session.cwd
        session.lastSeen = now
        if action.agent == .claude, let account {
            session.account = account.name
            session.configDir = ClaudeAccounts.expandedPath(account.configDir)
        }
        return session
    }
}

// MARK: After a restart

extension ScheduleRunner {
    /// What a session cut off by cmds quitting is told once it is resumed when nothing else was worked out.
    static let restartPrompt = ResumeNote.prompt(reason: .restart, cutOff: true, jobs: []) ?? "continue"

    /// Sessions restored as cut off while working (`Pane.continueAfterResume`): each gets one `continueSession` run
    /// with `restartPrompt`, typed only when it is idle, like a schedule's (it waits for the queued resume). Not a
    /// stored schedule: the run shows in the history as "Continue after cmds restarted". At most `maxActiveRuns` are at
    /// work at a time; the others wait for a slot (`ScheduleRunTiming.slotStep`).
    func continueAfterRestart() {
        for pane in controller.workspaces.flatMap(\.orderedPanes) where pane.continueAfterResume {
            guard let session = pane.resumeOffer ?? pane.agentSession else {
                pane.continueAfterResume = false
                continue
            }
            // An earlier one for this pane (two switches close together, a restart and a switch, #731): once it is
            // typing, it ends soon; this one waits (the tick calls again). Before that it is replaced, quietly: it
            // was made for the pane's earlier account and session state, the new one for the present.
            if let earlier = active.first(where: { $0.record.scheduleID == "resume-\(pane.id)" }) {
                if earlier.record.state == .typing || earlier.record.state == .confirming { continue }
                finish(earlier, .cancelled, .superseded, notify: false)
            }
            pane.continueAfterResume = false
            pane.resumeInterrupted = false
            let now = now()
            let prompt = pane.continueNote ?? Self.restartPrompt
            let name = pane.continueTitle ?? String(localized: "Continue after cmds restarted",
                                                    comment: "schedule history: an agent cut off by a restart was told to continue")
            pane.continueNote = nil
            pane.continueTitle = nil
            let draft = ScheduleDraft(name: name,
                                      trigger: .once(at: now),
                                      action: .continueSession(ContinueSession(agent: session.agent, sessionID: session.sessionID,
                                                                               cwd: session.cwd, prompt: prompt,
                                                                               paneTag: controller.scheduleTag(for: pane),
                                                                               ownPaneOnly: true)),
                                      late: .skip, notify: .failures, warn: false)
            let schedule = Schedule(id: "resume-\(pane.id)", draft: draft, origin: .app, createdAt: now)
            startRun(schedule, cause: .manual, dueAt: now)
        }
    }
}
