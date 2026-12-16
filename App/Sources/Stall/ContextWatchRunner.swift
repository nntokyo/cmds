import AppKit
import CmdsCore

/// Opt-in automatic compaction of agents whose context is nearly full (#865 part 2; docs/internals/orchestration.md
/// "Context use"). Once a minute it moves each pane's `ContextWatch.Crossing` on with the figure its agent reports and,
/// when Settings › Agents › Orchestration › Compact automatically is on, queues the agent's compact command
/// (`ContextWatch.compactCommand`) through `PaneQueue` (so it is typed only at an idle, empty input box, never over a
/// question or a permission prompt). Only figures from the pane's own agent count (`Pane.agentReportIsOwn`). Once the
/// compaction is seen, the stall notice's pane is told to restate the member's task. Owned by `AppController`.
@MainActor
final class ContextWatchRunner {
    static let checkInterval: TimeInterval = 60

    unowned let controller: AppController
    private var timer: Timer?
    /// The compact command queued for a pane (by pane id): the queue item and when it was queued.
    private var queued: [String: (item: String, at: Date)] = [:]
    /// The command was typed into a pane: when, and whether the agent was seen working since.
    private var typed: [String: (at: Date, busySeen: Bool)] = [:]
    /// A typed command not followed by work this long did not compact: the pane may be tried again.
    static let detectLimit: TimeInterval = 30 * 60

    init(controller: AppController) {
        self.controller = controller
    }

    static var enabled: Bool { AppSettings.shared.defaults.bool(forKey: ContextWatch.autoCompactKey) }

    /// After session restore and `PaneQueueRunner.start`.
    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.checkInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        // Commands that waited when cmds quit are not typed after a restart: the panes are looked at anew.
        for item in controller.paneQueue.queue.items where item.from == ContextWatch.queueSource {
            try? controller.paneQueue.cancel(id: item.id)
        }
    }

    func check(now: Date = Date()) {
        let threshold = TeamBoardSource.contextThreshold
        let enabled = Self.enabled
        let idle = enabled ? idleSeconds() : [:]
        let noticePane = controller.stallNotice.targetPaneID
        var open: Set<String> = []
        for pane in controller.workspaces.flatMap(\.orderedPanes) where pane.kind == .terminal && !pane.isClosing {
            open.insert(pane.id)
            guard let usage = pane.agentUsage, usage.agent == .claude || usage.agent == .codex else { continue }
            // Codex's figure read by cmds from the session file of the process in the pane, or a report sent from the
            // pane itself (the kind a report names proves nothing).
            let own = pane.agentSource == .codexSession || pane.agentReportIsOwn
            ContextWatch.advance(&pane.contextCrossing, percent: usage.contextUsedPercent, threshold: threshold,
                                 sessionID: usage.sessionID, own: own)
            followQueued(pane, now: now)
            followTyped(pane, now: now, tell: pane.id != noticePane)
            guard enabled, queued[pane.id] == nil, typed[pane.id] == nil else { continue }
            let state = ContextWatch.Pane(kind: MemberKind(usage.agent), idleFor: idle[pane.id], queued: controller.paneQueue.waitingCount(for: pane),
                                          sinceTyping: pane.terminal?.lastKeyDownAt.map { now.timeIntervalSince($0) },
                                          local: pane.ssh == nil, isNoticePane: pane.id == noticePane)
            // The command for the agent that runs there now (a report may be older than the process in front).
            guard ContextWatch.shouldCompact(pane.contextCrossing, pane: state, now: now),
                  let group = pane.terminal?.foregroundProcessGroupID, PaneProcessProbe.agentKind(of: group) == usage.agent,
                  let command = ContextWatch.compactCommand(kind: state.kind),
                  let added = try? controller.paneQueue.add(text: command, paneID: pane.id, from: ContextWatch.queueSource)
            else { continue }
            ContextWatch.attempted(&pane.contextCrossing, at: now)
            queued[pane.id] = (added.item.id, now)
            scheduleLog.info("context watch: compaction queued for \(pane.id, privacy: .public)")
        }
        queued = queued.filter { open.contains($0.key) }
        typed = typed.filter { open.contains($0.key) }
    }

    /// The agents idle by their hooks for at least `ContextWatch.compactIdle`, with how long (seconds).
    private func idleSeconds() -> [String: TimeInterval] {
        let minutes = Int(ContextWatch.compactIdle / 60)
        let panes = (try? controller.idlePanes(minutes: max(minutes, IdlePanes.minutesRange.lowerBound)))?.panes ?? []
        return Dictionary(panes.filter { $0.state == AgentActivity.idle.rawValue }.map { ($0.pane, TimeInterval($0.idleSeconds)) },
                          uniquingKeysWith: { first, _ in first })
    }

    /// A queued command: typed (the compaction runs), still waiting (withdrawn after `holdLimit`, an attempt all the
    /// same), or ended otherwise (cancelled by a person, the pane gone).
    private func followQueued(_ pane: Pane, now: Date) {
        guard let entry = queued[pane.id] else { return }
        if controller.paneQueue.queue.items.contains(where: { $0.id == entry.item }) {
            guard !controller.paneQueue.isTyping(in: pane) else { return }
            // Waited too long, or someone is at the pane now (typed, or the agent went to work): taken back, an attempt
            // all the same. The rules were met when it was queued; they must still hold when it is typed.
            let typedSince = (pane.terminal?.lastKeyDownAt ?? .distantPast) > entry.at
            if now.timeIntervalSince(entry.at) >= ContextWatch.holdLimit || typedSince || pane.agentSignals.workedSince(entry.at) {
                try? controller.paneQueue.cancel(id: entry.item)
                queued[pane.id] = nil
            }
            return
        }
        guard !controller.paneQueue.isTyping(in: pane) else { return }
        queued[pane.id] = nil
        let ended = controller.paneQueue.queue.recent.first { $0.id == entry.item }
        // Only a command the agent was seen working on (not one typed without effect: "not enough messages").
        guard let ended, ended.outcome == .delivered else { return }
        ContextWatch.delivered(&pane.contextCrossing, at: now)
        typed[pane.id] = (ended.endedAt, true)
    }

    /// After the command was typed and the agent worked on it: idle again is the compaction. The stall notice's pane
    /// is told then (not when the pane itself is that pane).
    private func followTyped(_ pane: Pane, now: Date, tell: Bool) {
        guard var entry = typed[pane.id] else { return }
        if pane.agentActivity == .busy { entry.busySeen = true }
        if entry.busySeen, pane.agentActivity == .idle {
            typed[pane.id] = nil
            ContextWatch.compacted(&pane.contextCrossing)
            if tell { controller.stallNotice.tellCompacted(pane: pane.id) }
            return
        }
        if now.timeIntervalSince(entry.at) >= Self.detectLimit {
            // Not seen: the pane may be tried again (within the attempts left).
            typed[pane.id] = nil
            if pane.contextCrossing.state == .compacting { pane.contextCrossing.state = .high }
            return
        }
        typed[pane.id] = entry
    }
}
