import AppKit
import CmdsCore
import UserNotifications

/// Tells one pane about panes that are stuck (`cmds stall`, API `stall.*`; docs/guide/queue.md "Stalled panes").
/// `StallNotice` decides; this class looks at the panes once a minute (the agents that ask for input, as `cmds idle`
/// counts them, the agents that wait at their prompt, and the first instruction waiting for each pane) and keeps one line per stall for the chosen pane
/// (`PaneQueueRunner`). It never types into the stalled pane, never answers a question and never brings a window
/// forward. Owned by `AppController`. Off until turned on (`stall-notice.json` in the support directory).
@MainActor
final class StallNoticeRunner {
    static let checkInterval: TimeInterval = 60

    unowned let controller: AppController
    private let url: URL
    private let listURL: URL
    private(set) var settings: StallNotice.Settings
    private var state = StallNotice.State()
    private var timer: Timer?
    private var last: (at: Date, lines: Int)?
    /// When this runner first saw each pane in error (#849): counted from its own checks, so an error is told
    /// `errorMinutes` after it was seen, not from an older reading of the board.
    private var errorSince: [String: Date] = [:]
    /// Since when checks have found stalls but not the pane to tell (#919), and whether the person was told about it
    /// (once, until the pane is open again, the notice is turned off or another pane is chosen).
    private var targetMissingSince: Date?
    private var toldTargetMissing = false

    init(controller: AppController, supportDirectory: URL = CmdsEnv.supportDirectoryURL()) {
        self.controller = controller
        url = StallNotice.url(supportDirectory: supportDirectory)
        listURL = StallNotice.listURL(supportDirectory: supportDirectory)
        settings = StallNotice.loadSettings(from: url)
    }

    /// After session restore and `PaneQueueRunner.start`.
    func start() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.checkInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        // Lines that waited when cmds quit: what they say is told anew.
        withdrawLines()
    }

    /// The lines of this notice that wait in any pane's queue.
    private var waitingLines: [String] {
        controller.paneQueue.queue.items.filter { $0.from == StallNotice.queueSource }.map(\.id)
    }

    /// Takes back every line that still waits (not one that is being typed).
    private func withdrawLines() {
        for id in waitingLines { try? controller.paneQueue.cancel(id: id) }
    }

    /// The id of the pane that is told, when it is open.
    var targetPaneID: String? { target?.id }

    /// A member's context was compacted (`ContextWatchRunner`): the pane that is told restates its task to it. Needs
    /// the notice and its context lines on; once per compaction.
    func tellCompacted(pane: String) {
        guard settings.enabled, settings.contextNotice, let target, target.id != pane else { return }
        _ = try? controller.paneQueue.add(text: StallNotice.compactedLine(pane: pane), paneID: target.id,
                                          from: StallNotice.queueSource)
    }

    /// The pane that is told, when it is open.
    private var target: Pane? {
        guard let tag = settings.toTag, case .pane(let id) = controller.resolveScheduleTarget(.tag(tag)) else { return nil }
        return controller.pane(id: id)
    }

    /// The stalls there are at `now`. `record`: a check of the notice (not `cmds stall`), which keeps `errorSince`.
    private func stalls(now: Date, record: Bool = false) -> [StallNotice.Stall] {
        let quiet = (try? controller.idlePanes(minutes: IdlePanes.minutesRange.lowerBound))?.panes ?? []
        // A prompt waiting in a pane an account switch moves is still told: only the person answers it (#858).
        // Claude Code's account question while a switch resumes the pane is told for all such panes in one line.
        let asking = quiet.filter { $0.state == AgentActivity.needsInput.rawValue }
            .map { quiet in
                let change = controller.pane(id: quiet.pane)?.accountSwitch
                return StallNotice.Asking(pane: quiet.pane, seconds: quiet.idleSeconds,
                                          accountQuestion: change?.isResuming == true && change?.questionShown == true)
            }
        // Only where cmds knows an agent runs: a shell is not an idle agent.
        // A pane whose session an account switch moves is not idle (#858).
        let idle = quiet.filter { $0.state == AgentActivity.idle.rawValue && $0.agent != nil
            && controller.pane(id: $0.pane)?.isSwitchingAccount != true }
            .map { StallNotice.Asking(pane: $0.pane, seconds: $0.idleSeconds) }
        let waiting = controller.paneQueue.heads().map { head in
            StallNotice.Waiting(pane: head.pane?.id, tag: head.item.paneTag,
                                seconds: Int(now.timeIntervalSince(head.item.createdAt)), hold: head.hold, from: head.item.from)
        }
        // The team board's reading (Claude Code's error rows, limits), sampled once a minute here.
        let reading = settings.errorMinutes > 0 || settings.contextNotice ? controller.teamBoard.stallReading(now: now) : nil
        let erring = settings.errorMinutes > 0 ? reading?.errors ?? [:] : [:]
        if record {
            errorSince = errorSince.filter { erring[$0.key] != nil }
            for pane in erring.keys where errorSince[pane] == nil { errorSince[pane] = now }
        }
        // With the recovery rule on (#904), API and network errors are told only once it has had its turn: the rule's
        // line comes at 3 minutes and may wait up to its hold limit. Not for a turn that still tries by itself (#1481):
        // the rule types nothing there.
        let recovering = RecoveryRunner.enabled
        let errors = erring.map { pane, kind in
            StallNotice.Erring(pane: pane, seconds: Int(now.timeIntervalSince(errorSince[pane] ?? now)), kind: kind)
        }.filter { !recovering || !Recovery.answers($0.kind) || controller.pane(id: $0.pane)?.agentActivity == .busy
            || TimeInterval($0.seconds) >= Recovery.afterError + Recovery.holdLimit + 60 }
        // Context use (#865): the board keeps the hysteresis, so `cmds team` and the notice agree.
        let full = settings.contextNotice
            ? (reading?.context ?? [:]).map { StallNotice.Full(pane: $0.key, percent: $0.value) } : []
        return StallNotice.stalls(asking: asking, waiting: waiting, idle: idle, errors: errors, full: full,
                                  settings: settings, toPane: target?.id)
    }

    /// Keeps a line for the chosen pane for every stall that is due, and takes back the lines still waiting there
    /// for stalls that are over. A stall whose earlier line still waits gets no second one, and at most
    /// `StallNotice.maxWaitingLines` wait. A line that could not be kept (the pane's queue is full) is tried again at
    /// the next check.
    func check() {
        guard settings.enabled else {
            errorSince = [:]
            forgetTargetMissing()
            return
        }
        let now = Date()
        let stalls = stalls(now: now, record: true)
        // Written whether or not the pane that is told is open or free: its lines wait while it works.
        do {
            try StallNotice.writeList(stalls, now: now, to: listURL)
        } catch {
            scheduleLog.error("stall notice: the list could not be written: \(error.localizedDescription, privacy: .public)")
        }
        for id in StallNotice.stale(stalls, state: &state, waiting: Set(waitingLines)) { try? controller.paneQueue.cancel(id: id) }
        guard let target else {
            noteTargetMissing(stalls, now: now)
            return
        }
        forgetTargetMissing()
        var kept = 0
        let due = StallNotice.due(stalls, state: &state, now: now, repeatsIdle: settings.idleRepeat)
        for stall in StallNotice.toKeep(due, state: &state, now: now) {
            guard let line = try? controller.paneQueue.add(text: StallNotice.line(stall), paneID: target.id,
                                                           from: StallNotice.queueSource) else { continue }
            state.sent(stall, at: now, line: line.item.id)
            kept += 1
        }
        guard kept > 0 else { return }
        last = (now, kept)
        scheduleLog.info("stall notice: \(kept) lines kept")
    }

    static let targetMissingNotice = "cmds.stall.target-missing"

    /// The pane that is told is not open, or cannot be typed into (closing, an SSH pane), while other panes stall:
    /// the notice used to stop without a word (#919). Told once, after two minutes of it (a restart or a pane being
    /// moved is not a closure).
    private func noteTargetMissing(_ stalls: [StallNotice.Stall], now: Date) {
        // The tagged pane's own stalls do not count: it is the one that would be told.
        let tagged = settings.toTag.map { tag in Set(controller.workspaces.flatMap(\.orderedPanes)
            .filter { $0.scheduleTag == tag }.map(\.id)) } ?? []
        let others = stalls.filter { stall in
            stall.kind != .context && !(stall.pane.map(tagged.contains) ?? false)
        }
        guard !others.isEmpty else {
            targetMissingSince = nil
            return
        }
        let since = targetMissingSince ?? now
        targetMissingSince = since
        guard now.timeIntervalSince(since) >= 2 * Self.checkInterval - 5, !toldTargetMissing else { return }
        toldTargetMissing = true
        scheduleLog.info("stall notice: the pane that is told is not open; \(others.count) stalls untold")
        let content = UNMutableNotificationContent()
        content.title = String(localized: "The stall notice has no pane to tell", comment: "notification title (#919)")
        content.body = String(localized: "The pane it tells is not open or cannot be typed into, so stalled panes go untold. Choose another pane with: cmds stall notice --to PANE",
                              comment: "notification (#919)")
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: Self.targetMissingNotice, content: content, trigger: nil))
    }

    private func forgetTargetMissing() {
        targetMissingSince = nil
        guard toldTargetMissing else { return }
        toldTargetMissing = false
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.targetMissingNotice])
    }

    // MARK: API

    func status() -> StallNoticeStatus {
        StallNoticeStatus(settings: settings, toPane: target?.id, stalls: stalls(now: Date()),
                          lastSentAt: last.map { ISO8601DateFormatter().string(from: $0.at) }, lastLines: last?.lines,
                          listFile: settings.enabled ? listURL.path : nil)
    }

    /// Changes what is given (`to`: the id of the pane that is told; it gets a tag, so it is found after a restart)
    /// and checks at once.
    func set(enabled: Bool?, to: String?, inputMinutes: Int?, queueMinutes: Int?, idleMinutes: Int? = nil,
             idleRepeat: Bool? = nil, errorMinutes: Int? = nil, context: Bool? = nil) throws -> StallNoticeStatus {
        var changed = settings
        if let to {
            let pane = try controller.resolvePane(to)
            guard AppController.isScheduleTarget(pane) else { throw RPCError.invalidParams("the pane must be a local terminal pane") }
            changed.toTag = controller.scheduleTag(for: pane)
        }
        for (minutes, name) in [(inputMinutes, "input_minutes"), (queueMinutes, "queue_minutes")] {
            guard let minutes, !StallNotice.minutesRange.contains(minutes) else { continue }
            throw RPCError.invalidParams("\(name) must be \(StallNotice.minutesRange.lowerBound) to \(StallNotice.minutesRange.upperBound)")
        }
        if let inputMinutes { changed.inputMinutes = inputMinutes }
        if let queueMinutes { changed.queueMinutes = queueMinutes }
        if let idleMinutes {
            guard StallNotice.idleMinutesRange.contains(idleMinutes) else {
                throw RPCError.invalidParams("idle_minutes must be \(StallNotice.idleMinutesRange.lowerBound) to \(StallNotice.idleMinutesRange.upperBound)")
            }
            changed.idleMinutes = idleMinutes
        }
        if let idleRepeat { changed.idleRepeat = idleRepeat }
        if let errorMinutes {
            guard StallNotice.idleMinutesRange.contains(errorMinutes) else {
                throw RPCError.invalidParams("error_minutes must be \(StallNotice.idleMinutesRange.lowerBound) to \(StallNotice.idleMinutesRange.upperBound)")
            }
            changed.errorMinutes = errorMinutes
        }
        if let context { changed.contextNotice = context }
        if let enabled { changed.enabled = enabled }
        if changed.enabled, changed.toTag == nil { throw RPCError.invalidParams("choose the pane that is told first (to)") }
        if changed != settings {
            do {
                try StallNotice.save(changed, to: url)
            } catch {
                throw RPCError(code: 500, message: "the setting could not be saved: \(error.localizedDescription)")
            }
            let startsOver = StallNotice.startsOver(from: settings, to: changed)
            if changed.toTag != settings.toTag || changed.enabled != settings.enabled { forgetTargetMissing() }
            settings = changed
            if startsOver {
                state = StallNotice.State()
                withdrawLines()
            }
        }
        // Off: what the file says would no longer be kept up to date.
        if !settings.enabled { try? FileManager.default.removeItem(at: listURL) }
        check()
        return status()
    }
}

/// `stall.status` and `stall.set` on the local socket (docs/reference/api.md). Never on an SSH pane's socket: the
/// methods are not in `RemoteAPIPolicy.allowedMethods`.
@MainActor
enum StallNoticeAPI {
    static func perform(_ method: String, _ params: Params, runner: StallNoticeRunner) throws -> JSONValue? {
        switch method {
        case "stall.status":
            return try .from(runner.status())
        case "stall.set":
            return try .from(runner.set(enabled: try params.bool("enabled"), to: try params.string("to"),
                                        inputMinutes: try params.int("input_minutes"), queueMinutes: try params.int("queue_minutes"),
                                        idleMinutes: try params.int("idle_minutes"), idleRepeat: try params.bool("idle_repeat"),
                                        errorMinutes: try params.int("error_minutes"), context: try params.bool("context")))
        default:
            throw RPCError.methodNotFound(method)
        }
    }
}
