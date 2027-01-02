import AppKit
import CmdsCore

/// Opt-in recovery rule (#838 phase 3, #904; docs/internals/orchestration.md "Phase 3"). Once a minute, while
/// Settings › Agents › Orchestration › "Carry on after API and network errors" is on, it reads the team board's errors
/// and, for a local Claude Code pane stopped on an API or network error for `Recovery.afterError`, queues
/// `Recovery.line` through `PaneQueue` (typed only at an idle, empty input box, never over a prompt). A line still
/// waiting is taken back when the error is gone, a person types, the agent works, or it has waited `holdLimit`.
/// Owned by `AppController`.
@MainActor
final class RecoveryRunner {
    static let checkInterval: TimeInterval = 60

    unowned let controller: AppController
    private var timer: Timer?
    private var tracks: [String: Recovery.Track] = [:]
    /// The line queued for a pane (by pane id): the queue item and when it was queued.
    private var queued: [String: (item: String, at: Date)] = [:]

    init(controller: AppController) {
        self.controller = controller
    }

    static var enabled: Bool { AppSettings.shared.defaults.bool(forKey: Recovery.enabledKey) }

    /// After session restore and `PaneQueueRunner.start`.
    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.checkInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        // Lines that waited when cmds quit are not typed after a restart: the errors are looked at anew.
        for item in controller.paneQueue.queue.items where item.from == Recovery.queueSource {
            try? controller.paneQueue.cancel(id: item.id)
        }
    }

    func check(now: Date = Date()) {
        guard Self.enabled else {
            // Turned off: nothing more is typed, and lines still waiting are taken back. The lines sent stay
            // counted (`maxPerWindow`, `maxInARow`), so turning it off and on does not start the hour again.
            for entry in queued.values { try? controller.paneQueue.cancel(id: entry.item) }
            queued = [:]
            tracks = tracks.mapValues { Recovery.Track(sent: $0.sent, inARow: $0.inARow, lastSentAt: $0.lastSentAt) }
            return
        }
        let errors = controller.teamBoard.stallReading(now: now).errors
        var open: Set<String> = []
        for pane in controller.workspaces.flatMap(\.orderedPanes) where pane.kind == .terminal && !pane.isClosing {
            open.insert(pane.id)
            var track = tracks[pane.id] ?? Recovery.Track()
            let box = pane.terminal.map { AgentInputBox.state(rows: $0.visibleText().components(separatedBy: "\n")) } ?? .missing
            let group = pane.terminal?.foregroundProcessGroupID
            Recovery.observe(&track, error: Recovery.errorOnScreen(errors[pane.id], inputBox: box, working: pane.agentActivity == .busy), process: group,
                             typedAt: pane.terminal?.lastKeyDownAt, readable: box != .missing && pane.agentActivity != .busy, now: now)
            followQueued(pane, errorNow: track.errorSince != nil, now: now)
            defer { tracks[pane.id] = track }
            guard queued[pane.id] == nil else { continue }
            // The kind is checked below from the process in front (the board's error rows are Claude Code's).
            let state = state(of: pane, process: group, now: now)
            // Claude Code runs in front now (a report may be older than the process in the pane).
            guard Recovery.shouldAnswer(track, pane: state, now: now),
                  let group, PaneProcessProbe.agentKind(of: group) == .claude,
                  let added = try? controller.paneQueue.add(text: Recovery.line, paneID: pane.id, from: Recovery.queueSource)
            else { continue }
            Recovery.answered(&track, at: now)
            queued[pane.id] = (added.item.id, now)
            scheduleLog.info("recovery: carry-on queued for \(pane.id, privacy: .public)")
        }
        tracks = tracks.filter { open.contains($0.key) }
        queued = queued.filter { open.contains($0.key) }
    }

    private func state(of pane: Pane, process group: Int32?, now: Date) -> Recovery.Pane {
        let started = group.flatMap(PaneProcessProbe.startDate(of:)) ?? .distantFuture
        return Recovery.Pane(kind: .claude, local: pane.ssh == nil,
                             queued: controller.paneQueue.waitingCount(for: pane),
                             sinceTyping: pane.terminal?.lastKeyDownAt.map { now.timeIntervalSince($0) },
                             workedSinceStart: pane.agentSignals.workedSince(started))
    }

    /// Whether this rule goes on by itself with the agent that stopped in `pane`: its line waits already, or will be
    /// queued (the operations view, #1488).
    func willAnswer(_ pane: Pane) -> Bool {
        guard Self.enabled else { return false }
        if let entry = queued[pane.id] {
            return controller.paneQueue.queue.items.contains { $0.id == entry.item } || controller.paneQueue.isTyping(in: pane)
        }
        guard let group = pane.terminal?.foregroundProcessGroupID,
              PaneProcessProbe.agentKind(of: group) == .claude else { return false }
        // This runner looks once a minute: an error it has not seen yet counts when it can be seen.
        let box = pane.terminal.map { AgentInputBox.state(rows: $0.visibleText().components(separatedBy: "\n")) } ?? .missing
        return Recovery.willAnswer(tracks[pane.id] ?? Recovery.Track(), pane: state(of: pane, process: group, now: Date()), inputBox: box)
    }

    /// Asked by the queue just before it types a line of this rule: the line still fits (the queue acts within
    /// seconds, this runner once a minute). Not when the setting was turned off, a person typed or the agent worked
    /// since it was queued, or the pane no longer shows an API or network error with its input box.
    func stillWanted(_ item: PaneQueue.Item, in pane: Pane, now: Date = Date()) -> Bool {
        guard Self.enabled, !((pane.terminal?.lastKeyDownAt ?? .distantPast) > item.createdAt),
              !pane.agentSignals.workedSince(item.createdAt) else { return false }
        let box = pane.terminal.map { AgentInputBox.state(rows: $0.visibleText().components(separatedBy: "\n")) } ?? .missing
        let error = Recovery.errorOnScreen(controller.teamBoard.stallReading(now: now).errors[pane.id], inputBox: box,
                                           working: pane.agentActivity == .busy)
        return error.map(Recovery.answers) ?? false
    }

    /// A queued line: typed or ended (forgotten), or still waiting (taken back once it is no longer wanted).
    private func followQueued(_ pane: Pane, errorNow: Bool, now: Date) {
        guard let entry = queued[pane.id] else { return }
        guard controller.paneQueue.queue.items.contains(where: { $0.id == entry.item }) else {
            if !controller.paneQueue.isTyping(in: pane) { queued[pane.id] = nil }
            return
        }
        guard !controller.paneQueue.isTyping(in: pane) else { return }
        let typedSince = (pane.terminal?.lastKeyDownAt ?? .distantPast) > entry.at
        if !errorNow || typedSince || pane.agentSignals.workedSince(entry.at) || now.timeIntervalSince(entry.at) >= Recovery.holdLimit {
            try? controller.paneQueue.cancel(id: entry.item)
            queued[pane.id] = nil
        }
    }

    #if DEBUG
    /// Tests only (`debug.recovery`).
    func debugState() -> [String: JSONValue] {
        let errors = controller.teamBoard.stallReading(now: Date()).errors
        return [
            "enabled": .bool(Self.enabled),
            "errors": .object(errors.mapValues { .string($0.rawValue) }),
            "tracks": .object(tracks.mapValues { track in
                .object(["errorSince": track.errorSince.map { .number($0.timeIntervalSince1970) } ?? .null,
                         "answered": .bool(track.answered), "sent": .number(Double(track.sent.count)),
                         "inARow": .number(Double(track.inARow))])
            }),
            "queued": .array(queued.keys.sorted().map(JSONValue.string)),
        ]
    }
    #endif
}
