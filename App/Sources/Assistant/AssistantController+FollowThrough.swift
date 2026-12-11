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
        let now = Date()
        let limited = limitedPanes.compactMap { entry -> (pane: Pane, workspace: Workspace, resetsAt: Date?)? in
            // Working again since (moved to another account, or the limit is over): no longer worth saying. The report
            // that carried the limit itself may still show the agent busy for a moment.
            guard let pane = controller.pane(id: entry.paneID), entry.resetsAt.map({ $0 > now }) ?? true,
                  !(pane.agentActivity == .busy && pane.agentSignals.workedSince(entry.at.addingTimeInterval(AssistantTuning.limitWorkAgain))),
                  // A switch the user asked for: the limit is old news; one cmds makes by itself is said with it.
                  pane.accountSwitch?.isInProgress != true || pane.accountSwitch?.automatic == true,
                  let workspace = controller.workspace(id: pane.workspaceID) else { return nil }
            return (pane, workspace, entry.resetsAt)
        }
        waitingPanes = []
        finishedPanes = []
        limitedPanes = []
        let strings = AssistantStrings.localized
        func titles(_ panes: [(pane: Pane, workspace: Workspace)]) -> String {
            var titles: [String] = []
            for (_, workspace) in panes where !titles.contains(workspace.displayTitle) { titles.append(workspace.displayTitle) }
            return strings.list(titles)
        }
        func agent(_ pane: Pane, _ workspace: Workspace) -> String {
            // A pane with a Claude account whose agent is gone for a moment (moved to another account): Claude.
            pane.agentUsage?.agent.displayName ?? (pane.claudeAccount != nil ? AgentKind.claude.displayName : nil)
                ?? workspace.primaryAgent?.usage.agent.displayName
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
        let switched = switchedPanes.compactMap { entry -> (pane: Pane, workspace: Workspace, account: String)? in
            // Still on that account (not moved again, or back, meanwhile).
            guard let pane = controller.pane(id: entry.paneID), pane.claudeAccount == entry.account,
                  let workspace = controller.workspace(id: pane.workspaceID) else { return nil }
            return (pane, workspace, entry.account)
        }
        switchedPanes = []
        if limited.count == 1, let (pane, workspace, resetsAt) = limited.first {
            sentences.append(strings(.limitHit(agent: agent(pane, workspace), workspace: workspace.displayTitle,
                                               resets: resetsAt.map { Self.resetText($0, now: now) })))
        } else if limited.count > 1 {
            sentences.append(strings(.agentsLimited(workspaces: titles(limited.map { ($0.pane, $0.workspace) }))))
        }
        for (_, workspace, account) in switched.prefix(3) {
            // Only Claude Code sessions are moved between accounts (the pane's agent is gone until it resumes).
            sentences.append(strings(.accountSwitched(agent: AgentKind.claude.displayName, workspace: workspace.displayTitle, account: account)))
        }
        return sentences.isEmpty ? nil : strings.joined(sentences)
    }

    /// Tell me when an agent hits its usage limit (#612) turned on or off (or the assistant): on, limits are announced
    /// from now on; off, everything noted is forgotten.
    func watchLimits() {
        let on = announcesLimits && isOn
        if on, limitsWatchedSince == nil {
            limitsWatchedSince = Date()
        } else if !on, limitsWatchedSince != nil {
            limitsWatchedSince = nil
            limitedPanes = []
            switchedPanes = []
            announcedLimits = [:]
        }
    }

    /// cmds saw panes' agents hit their usage limit (`AppController.agentLimitHit`: Claude Code's limit line or status
    /// line, an account limit of Codex reaching 100 %, while it was working). Said when the assistant is free, panes
    /// hit together in one sentence; once per pane and limit (resets less than `limitSameReset` apart are one limit:
    /// the screen's hour and the status line's exact time; another account's limit is another); not in the first
    /// moments after turning it on.
    func limitHit(paneIDs: [String], resetsAt: Date?, now: Date = Date()) {
        watchLimits()
        guard let since = limitsWatchedSince, now.timeIntervalSince(since) >= AssistantTuning.limitsSettle else { return }
        if let resetsAt, resetsAt <= now { return }
        announcedLimits = announcedLimits.filter { $0.value.until > now }
        var added = false
        for paneID in paneIDs where !limitedPanes.contains(where: { $0.paneID == paneID }) {
            if let last = announcedLimits[paneID] {
                let same = switch (last.reset, resetsAt) {
                case let (a?, b?): abs(a.timeIntervalSince(b)) < AssistantTuning.limitSameReset
                case (nil, nil): true
                default: false
                }
                if same { continue }
            }
            // Until it resets (an unknown reset: the time a limit usually lasts at least).
            announcedLimits[paneID] = (resetsAt, max(resetsAt ?? now, now.addingTimeInterval(AssistantTuning.limitRepeat)))
            limitedPanes.append((paneID, resetsAt, now))
            added = true
        }
        guard added else { return }
        assistantLog.info("assistant: an agent hit its usage limit")
        tick()
    }

    /// cmds moved a pane's session to another account by itself after its limit (#623): said with the limits, when
    /// Tell me when an agent hits its usage limit is on; the limit sentence of that pane, if not said yet, comes first.
    func accountSwitched(paneID: String, account: String) {
        guard announcesLimits, isOn else { return }
        switchedPanes.removeAll { $0.paneID == paneID }
        switchedPanes.append((paneID, account))
        tick()
    }

    /// When a limit resets, as said: the time today, the weekday and time within the week, else the date and time.
    static func resetText(_ date: Date, now: Date = Date()) -> String {
        let locale = AssistantLanguage.current.locale
        let time = date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale))
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return time }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 7
        let day = days < 7 ? date.formatted(Date.FormatStyle(locale: locale).weekday(.abbreviated))
                           : date.formatted(Date.FormatStyle(locale: locale).month(.abbreviated).day())
        return day + " " + time
    }

    /// The time set for the morning / evening summary (#614), minutes after midnight; nil: off.
    func summaryTime(_ kind: AssistantDailySummary) -> Int? {
        if let minute = overrides.summaryTimes[kind] { return minute < 0 ? nil : minute }
        return settings.assistantSummaryTime(kind)
    }

    /// From the timer: a summary whose time has come (up to an hour late: the Mac asleep, the assistant turned on
    /// then) is noted once a day, and said when the assistant is free (`tick`). Off: nothing is noted.
    func checkSummaries(now: Date = Date()) {
        guard isOn else {
            summaryDue = nil
            return
        }
        let day = Calendar.current.startOfDay(for: now)
        let minute = overrides.minute ?? AssistantQuiet.minute(of: now)
        for kind in AssistantDailySummary.allCases
        where AssistantDailySummary.isDue(time: summaryTime(kind), minute: minute, day: day, lastSaid: settings.assistantSummarySaid(kind)) {
            settings.setAssistantSummarySaid(kind, day)
            summaryDue = kind
            assistantLog.info("assistant: \(kind.rawValue, privacy: .public) summary due")
        }
    }

    /// The summary due, built now: a greeting and every agent's state (who waits for you, who works), which also
    /// covers the agents that started waiting meanwhile. Dropped when it is no longer its hour (held by a long call)
    /// or was turned off.
    func summaryReport(now: Date = Date()) -> String? {
        guard let kind = summaryDue else { return nil }
        summaryDue = nil
        let minute = overrides.minute ?? AssistantQuiet.minute(of: now)
        guard let time = summaryTime(kind), minute >= time, minute < time + AssistantDailySummary.lateness else { return nil }
        waitingPanes = []
        let strings = AssistantStrings.localized
        let status = AssistantReport.status(AgentOverview.assistantWorld(controller), strings: strings)
        return strings.joined([strings(kind == .morning ? .morningGreeting : .eveningGreeting), status])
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
