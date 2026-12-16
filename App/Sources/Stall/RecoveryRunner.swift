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
            // Turned off: nothing more is typed, and lines still waiting are taken back.
            for entry in queued.values { try? controller.paneQueue.cancel(id: entry.item) }
            queued = [:]
            tracks = [:]
            return
        }
        let errors = controller.teamBoard.stallReading(now: now).errors
        var open: Set<String> = []
        for pane in controller.workspaces.flatMap(\.orderedPanes) where pane.kind == .terminal && !pane.isClosing {
            open.insert(pane.id)
            var track = tracks[pane.id] ?? Recovery.Track()
            Recovery.observe(&track, error: errors[pane.id], process: pane.terminal?.foregroundProcessGroupID, now: now)
            followQueued(pane, errorNow: track.errorSince != nil, now: now)
            defer { tracks[pane.id] = track }
            guard queued[pane.id] == nil else { continue }
            // The kind is checked below from the process in front (the board's error rows are Claude Code's).
            let state = Recovery.Pane(kind: .claude, local: pane.ssh == nil,
                                      queued: controller.paneQueue.waitingCount(for: pane),
                                      sinceTyping: pane.terminal?.lastKeyDownAt.map { now.timeIntervalSince($0) })
            // Claude Code runs in front now (a report may be older than the process in the pane).
            guard Recovery.shouldAnswer(track, pane: state, now: now),
                  let group = pane.terminal?.foregroundProcessGroupID, PaneProcessProbe.agentKind(of: group) == .claude,
                  let added = try? controller.paneQueue.add(text: Recovery.line, paneID: pane.id, from: Recovery.queueSource)
            else { continue }
            Recovery.answered(&track, at: now)
            queued[pane.id] = (added.item.id, now)
            scheduleLog.info("recovery: carry-on queued for \(pane.id, privacy: .public)")
        }
        tracks = tracks.filter { open.contains($0.key) }
        queued = queued.filter { open.contains($0.key) }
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
                         "answered": .bool(track.answered), "sent": .number(Double(track.sent.count))])
            }),
            "queued": .array(queued.keys.sorted().map(JSONValue.string)),
        ]
    }
    #endif
}
