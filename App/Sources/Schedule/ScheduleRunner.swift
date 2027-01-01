import AppKit
import Combine
import CmdsCore
import os
import UserNotifications

let scheduleLog = Logger(subsystem: "tokyo.n-n.cmds", category: "schedule")

/// What changed in the schedules (`ScheduleRunner.changes`; socket events `schedule.changed` / `schedule.run`).
enum ScheduleChange {
    /// A schedule was added, changed or removed (`id`), or all of them were reloaded (nil).
    case schedules(id: String?)
    /// A run started, moved on or ended.
    case run(ScheduleRun)
}

/// Runs the schedules (docs/guide/schedules.md; design in GitHub issue #45). Owned by `AppController`.
///
/// - Files: `schedules.json` and `schedule-runs.json` in the support directory (`ScheduleStore`); a damaged file is
///   moved aside and never overwritten; a file from a newer cmds makes everything read only.
/// - Firing: one timer for the earliest `nextFireAt`, re-armed on every change, after wake, clock, zone and day changes,
///   plus a 60 s safety check. A firing time that passed while the Mac slept or cmds was not running gets one
///   catch-up run within the late policy, else a missed entry (`ScheduleCatchUp`).
/// - Runs (ScheduleRunner+Runs.swift, +ContinueSession, +SendText): a state machine per run, driven every 0.3 s by
///   `ScheduleRunTiming`. Only the run's own pane, the pane holding the targeted Claude Code / Codex session, or the
///   pane a `sendText` target names (`PaneTags.swift`) is typed into, once.
/// - Notices (ScheduleRunner+Notice.swift): "starts in 1 minute" with Skip before a scheduled firing.
/// - Never logs prompts or commands.
@MainActor
final class ScheduleRunner {
    /// Why the schedule files are not written.
    enum ReadOnlyReason: Equatable {
        /// A file was written by a newer cmds: shown, never run or saved over.
        case newerVersion
        /// A file could not be read and is still in place: never overwritten.
        case unreadable

        var english: String {
            switch self {
            case .newerVersion: return "the file was made by a newer cmds"
            case .unreadable: return "the file could not be read"
            }
        }
    }

    unowned let controller: AppController
    private let url: URL
    private let runsURL: URL
    let trashURL: URL
    /// Removed and dropped schedules (ScheduleRunner+Trash.swift).
    var trash = ScheduleTrash()
    /// `schedules-deleted.json` is in place but could not be read: never written over.
    var trashLocked = false

    private(set) var schedules: [Schedule] = []
    /// Ended runs, newest first (`ScheduleHistory.trimmed`).
    private(set) var history: [ScheduleRun] = []
    /// Runs in progress.
    var active: [ActiveScheduleRun] = [] {
        didSet { if active.count != oldValue.count { updateKeepAwake() } }
    }
    /// Why nothing is saved (nil: the files can be written).
    private(set) var readOnlyReason: ReadOnlyReason?
    var readOnly: Bool { readOnlyReason != nil }
    /// A damaged file was moved aside to here at launch (shown once, and in the window).
    private(set) var movedAside: [URL] = []

    private let subject = PassthroughSubject<ScheduleChange, Never>()
    var changes: AnyPublisher<ScheduleChange, Never> { subject.eraseToAnyPublisher() }

    private var fireTimer: Timer?
    var noticeTimer: Timer?
    /// The firing time each schedule's notice was shown for (once per firing).
    var noticeShownFor: [String: Date] = [:]
    private var safetyTimer: Timer?
    var tickTimer: Timer?
    /// When the Mac is next kept awake for a firing (`ScheduleRunner+KeepAwake.swift`).
    var keepAwakeTimer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []
    private(set) var started = false

    /// DEBUG builds: `debug.schedule_clock` moves the runner's clock (a simulated sleep, for catch-up tests).
    var clockOffset: TimeInterval = 0
    func now() -> Date { Date().addingTimeInterval(clockOffset) }
    /// When the schedules started, and the latest wake seen: why a time was missed (`ScheduleCatchUp.missedReason`).
    var launchedAt = Date.distantPast
    var lastWakeAt: Date?

    /// The safety check while any schedule is enabled.
    private static let safetyInterval: TimeInterval = 60
    static let notificationCategory = "cmds.schedule"
    static let openSchedulesAction = "cmds.openSchedules"
    /// A missed run's notification: Run Now (and Open Schedules); the schedule's id is under `missedScheduleKey`.
    static let missedCategory = "cmds.schedule.missed"
    static let runNowAction = "cmds.schedule.runNow"
    nonisolated static let missedScheduleKey = "cmds.schedule.missedID"

    init(controller: AppController, supportDirectory: URL = CmdsEnv.supportDirectoryURL()) {
        self.controller = controller
        url = ScheduleStore.url(supportDirectory: supportDirectory)
        runsURL = ScheduleStore.runsURL(supportDirectory: supportDirectory)
        trashURL = ScheduleTrash.url(supportDirectory: supportDirectory)
    }

    // MARK: Lifecycle

    /// After session restore: load, catch up, arm the timers and watch for wake, clock and account changes.
    func start() {
        guard !started else { return }
        started = true
        load()
        let center = NotificationCenter.default
        for name in [Notification.Name.NSSystemClockDidChange, .NSSystemTimeZoneDidChange, .NSCalendarDayChanged] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                MainActor.assumeIsolated { self?.timeDidChange(zone: notification.name == .NSSystemTimeZoneDidChange) }
            })
        }
        observers.append(center.addObserver(forName: AppSettings.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateKeepAwake() }
        })
        for name in [AppController.accountsDidChange, AppController.codexLimitsDidChange] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.limitsDidChange() }
            })
        }
        workspaceObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                // Timers stopped during sleep: what fell due is caught up (or missed) now.
                MainActor.assumeIsolated {
                    self?.lastWakeAt = self?.now()
                    self?.checkDue()
                }
            })
        launchedAt = now()
        checkDue()
    }

    /// cmds quits: active runs end (nothing more will be typed), the history is saved.
    /// At the end of cmds: a schedule changed after it arms nothing.
    private var isStopped = false

    func stop() {
        isStopped = true
        for run in active { finish(run, .cancelled, .appQuit, notify: false) }
        [fireTimer, safetyTimer, tickTimer, noticeTimer, keepAwakeTimer].forEach { $0?.invalidate() }
        KeepAwakeManager.shared.holdForSchedules(nil)
        observers.forEach(NotificationCenter.default.removeObserver)
        workspaceObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
    }

    private func load() {
        loadTrash()
        var dropped: [(json: JSONValue, problem: String)] = []
        switch StoredFile.load(ScheduleFile.self, from: url) {
        case .missing:
            break
        case .loaded(let file):
            schedules = file.schedules
            dropped = file.droppedElements
            if file.dropped > 0 { scheduleLog.error("dropped \(file.dropped) invalid schedules from \(ScheduleStore.fileName, privacy: .public)") }
            if file.isFromNewerVersion { readOnlyReason = .newerVersion }
        case .unreadable(let error, let movedTo):
            noteUnreadable(ScheduleStore.fileName, error: error, movedTo: movedTo)
        }
        switch StoredFile.load(ScheduleRunsFile.self, from: runsURL) {
        case .missing:
            break
        case .loaded(let file):
            history = ScheduleHistory.trimmed(file.runs, now: now())
            if file.isFromNewerVersion { readOnlyReason = .newerVersion }
        case .unreadable(let error, let movedTo):
            noteUnreadable(ScheduleStore.runsFileName, error: error, movedTo: movedTo)
        }
        // Kept before the next save drops them from the file (a read-only file keeps them itself).
        if !readOnly, !dropped.isEmpty { keepDropped(dropped) }
        if !movedAside.isEmpty { showMovedAsideAlert() }
    }

    private func noteUnreadable(_ name: String, error: Error, movedTo: Result<URL, Error>) {
        switch movedTo {
        case .success(let moved):
            // Moved aside: start empty; the next save writes a new file.
            scheduleLog.error("\(name, privacy: .public) could not be decoded; moved to \(moved.lastPathComponent, privacy: .public)")
            movedAside.append(moved)
        case .failure:
            // Still in place (unreadable, or the move failed): never overwrite it.
            scheduleLog.error("\(name, privacy: .public) could not be read: \(String(describing: error), privacy: .public)")
            readOnlyReason = .unreadable
        }
    }

    /// The files moved aside, by name, for the alert and the window.
    var movedAsideNames: String { movedAside.map(\.lastPathComponent).joined(separator: ", ") }

    private func showMovedAsideAlert() {
        let names = movedAsideNames
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.messageText = String(localized: "Schedules could not be read")
            alert.informativeText = String(localized: "The damaged file was kept as \(names) in the cmds support folder, and cmds started with an empty one.")
            alert.addButton(withTitle: String(localized: "OK"))
            if let window = AppController.shared.window, window.isVisible {
                alert.beginSheetModal(for: window)
            } else {
                alert.ask()
            }
        }
    }

    func save() {
        guard !readOnly else { return }
        do {
            // The lowest version that runs them all (a phase-1 build keeps running phase-1 schedules).
            try ScheduleStore.save(ScheduleFile(schedules: schedules), to: url)
        } catch {
            scheduleLog.error("could not save schedules: \(String(describing: error), privacy: .public)")
        }
    }

    func saveHistory() {
        guard !readOnly else { return }
        do {
            try ScheduleStore.save(ScheduleRunsFile(runs: history), to: runsURL)
        } catch {
            scheduleLog.error("could not save schedule runs: \(String(describing: error), privacy: .public)")
        }
    }

    func emit(_ change: ScheduleChange) { subject.send(change) }

    // MARK: Firing

    /// Fires every enabled schedule that is due: on time, one catch-up run, or a missed entry. Then each fired
    /// schedule's `nextFireAt` moves on from now (a one-shot is disabled and kept).
    func checkDue() {
        // Schedules of a newer cmds (or an unreadable file) are shown, never run.
        guard !readOnly else { return }
        let now = now()
        var changed = clearFinished(now: now)
        for index in schedules.indices where schedules[index].enabled {
            // Its end date passed (also while cmds was not running): turned off, no run at or after it (#750).
            let before = schedules[index]
            if endIfOver(&schedules[index], now: now) {
                // A firing due before the end but handled after it (the Mac slept across the end) is a missed run.
                if let pending = before.nextFireAt, let until = before.until, pending < until, pending <= now {
                    recordMissed(before, dueAt: pending)
                    schedules[index].lastDueAt = pending
                }
                withdrawNotice(of: schedules[index].id)
                changed = true
                continue
            }
            let schedule = schedules[index]
            guard var due = schedule.nextFireAt else { continue }
            // "Until the next time" (weekly): the latest time that passed is the one to catch up, and its next one
            // decides (limit triggers have no later time known).
            var nextSlot: Date?
            if case .untilNextRun = schedule.late, schedule.trigger.hasFixedTimes, due <= now {
                (due, nextSlot) = ScheduleCatchUp.latestPassed(due, now: now) {
                    ScheduleCalendar.nextFire(schedule.trigger, after: $0, accounts: [])
                }
            }
            let decision = ScheduleCatchUp.decide(nextFireAt: due, now: now, late: schedule.late, nextSlot: nextSlot)
            switch decision {
            case .notDue: continue
            case .run(let cause): startRun(schedule, cause: cause, dueAt: due)
            case .missed: recordMissed(schedule, dueAt: due)
            }
            withdrawNotice(of: schedule.id)
            advance(&schedules[index], due: due, now: now)
            changed = true
        }
        if changed {
            save()
            emit(.schedules(id: nil))
        }
        arm()
    }

    /// The firing due at `due` was handled (run, missed or skipped): a one-shot is disabled; a weekly schedule moves to
    /// its next time; a repeating limit trigger waits for a reset after `due`. One whose end date (#750) leaves no
    /// next time is disabled too.
    func advance(_ schedule: inout Schedule, due: Date, now: Date) {
        schedule.lastDueAt = due
        if schedule.trigger.isOneShot {
            schedule.enabled = false
            schedule.nextFireAt = nil
        } else if schedule.trigger.followsLimit {
            // Cleared first: `recomputed` keeps a pending firing it has not handled, and this one has been.
            schedule.nextFireAt = nil
            schedule.nextFireAt = recomputed(schedule, now: now)
        } else {
            schedule.nextFireAt = nextFire(schedule, after: max(now, due.addingTimeInterval(1)))
        }
        endIfOver(&schedule, now: now)
        // Turned off by its run (its pane gone for a day, #770): no next time until it is turned on again.
        if !schedule.enabled { schedule.nextFireAt = nil }
    }

    /// The next firing after `date`, nil at or after the schedule's end date (#750).
    func nextFire(_ schedule: Schedule, after date: Date) -> Date? {
        ScheduleCalendar.clamped(ScheduleCalendar.nextFire(schedule.trigger, after: date, accounts: controller.claudeAccounts.accounts,
                                                           codex: codexLimits, timeZone: .current),
                                 until: schedule.until)
    }

    private func recomputed(_ schedule: Schedule, now: Date) -> Date? {
        ScheduleCalendar.clamped(ScheduleCalendar.recomputed(schedule, now: now, accounts: controller.claudeAccounts.accounts,
                                                             codex: codexLimits),
                                 until: schedule.until)
    }

    /// A schedule whose end date (#750) has come, or that has no time left before it, is turned off and kept, like a
    /// one-shot that ran (`Schedule.isOver`). Its `nextFireAt` is clamped to the end date first. True when it ended.
    @discardableResult
    func endIfOver(_ schedule: inout Schedule, now: Date) -> Bool {
        schedule.nextFireAt = ScheduleCalendar.clamped(schedule.nextFireAt, until: schedule.until)
        guard schedule.isOver(now: now) else { return false }
        let id = schedule.id
        scheduleLog.info("schedule \(id, privacy: .public) reached its end date")
        schedule.enabled = false
        schedule.nextFireAt = nil
        return true
    }

    /// Codex's limits as last seen in a Codex session file (nil: none seen since cmds started).
    var codexLimits: AgentLimits? { controller.agentLimitsByKind[.codex] }

    /// One timer for the earliest firing; a 60 s check while anything is enabled.
    func arm() {
        guard !isStopped else { return }
        fireTimer?.invalidate()
        fireTimer = nil
        let enabled = schedules.filter(\.enabled)
        if let earliest = enabled.compactMap(\.nextFireAt).min() {
            let timer = Timer(fire: max(Date(), earliest.addingTimeInterval(-clockOffset)), interval: 0, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkDue() }
            }
            timer.tolerance = 1
            RunLoop.main.add(timer, forMode: .common)
            fireTimer = timer
        }
        armNotice()
        updateKeepAwake()
        if enabled.isEmpty {
            safetyTimer?.invalidate()
            safetyTimer = nil
        } else if safetyTimer == nil {
            let timer = Timer(timeInterval: Self.safetyInterval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkDue() }
            }
            RunLoop.main.add(timer, forMode: .common)
            safetyTimer = timer
        }
    }

    /// Clock, zone or day changed: catch up first, then recompute what is still ahead (a zone change moves weekly times
    /// that follow the Mac's zone).
    private func timeDidChange(zone: Bool) {
        if zone { NSTimeZone.resetSystemTimeZone() }
        checkDue()
        let now = now()
        for index in schedules.indices where schedules[index].enabled {
            if case .weekly = schedules[index].trigger { schedules[index].nextFireAt = nextFire(schedules[index], after: now) }
            endIfOver(&schedules[index], now: now)
        }
        save()
        emit(.schedules(id: nil))
        arm()
    }

    /// Claude accounts or Codex limits changed: a limit trigger follows the current limit
    /// (`ScheduleCalendar.recomputed`).
    private func limitsDidChange() {
        let now = now()
        var changed = false
        for index in schedules.indices where schedules[index].enabled && schedules[index].trigger.followsLimit {
            let next = recomputed(schedules[index], now: now)
            if next != schedules[index].nextFireAt {
                schedules[index].nextFireAt = next
                changed = true
            }
        }
        if changed {
            save()
            emit(.schedules(id: nil))
        }
        checkDue()
    }

    private func recordMissed(_ schedule: Schedule, dueAt: Date) {
        scheduleLog.info("schedule \(schedule.id, privacy: .public) missed its run due \(dueAt.timeIntervalSince1970)")
        let reason = ScheduleCatchUp.missedReason(due: dueAt, launchedAt: launchedAt, lastWakeAt: lastWakeAt)
        recordEndedRun(of: schedule, cause: .scheduled, dueAt: dueAt, state: .missed, reason: reason, notify: true)
    }

    /// A run that ends as it starts (missed, skipped by the user, refused): added to the history and sent; `notify`
    /// tells the user as `notify(_:schedule:)` does.
    @discardableResult
    func recordEndedRun(of schedule: Schedule, cause: ScheduleRun.Cause, dueAt: Date, state: ScheduleRunState,
                        reason: ScheduleReason, notify shouldNotify: Bool) -> ScheduleRun {
        let now = now()
        let run = ScheduleRun(id: newRunID(), scheduleID: schedule.id, scheduleName: schedule.name, cause: cause,
                              dueAt: dueAt, startedAt: now, endedAt: now, state: state, reason: reason)
        addToHistory(run)
        emit(.run(run))
        if shouldNotify { notify(run, schedule: schedule) }
        return run
    }

    func newRunID() -> String {
        ScheduleIDs.make(prefix: ScheduleIDs.runPrefix, taken: Set(history.map(\.id) + active.map(\.record.id)))
    }

    func addToHistory(_ run: ScheduleRun) {
        history = ScheduleHistory.trimmed([run] + history, now: now())
        saveHistory()
    }

    // MARK: Queries

    func schedule(id: String) -> Schedule? { schedules.first { $0.id == id } }

    /// Why a schedule cannot run as it is (its account was removed); English, for the API.
    func problem(of schedule: Schedule) -> ScheduleProblem? {
        let accounts = controller.claudeAccounts.accounts
        func missing(_ name: String?) -> ScheduleProblem? {
            guard let name, name.lowercased() != ClaudeAccounts.automatic,
                  !accounts.contains(where: { $0.hasName(name) }) else { return nil }
            return .accountUnknown(name)
        }
        if case .limitReset(let account, _, _) = schedule.trigger, let problem = missing(account) { return problem }
        switch schedule.action {
        case .startWorkspace(let action):
            if action.account?.lowercased() == ClaudeAccounts.automatic, accounts.isEmpty { return .noAccounts }
            return missing(action.account)
        case .continueSession(let action):
            return missing(action.account)
        case .sendText(let action):
            // A tagged pane that is gone stays gone: skipped at every due time until pointed at another pane (#717).
            // A workspace title may name a workspace that is opened later (a startWorkspace schedule): not a problem
            // while there is none; several matching panes are one (#736).
            let resolved = controller.resolveScheduleTarget(action.target)
            switch (action.target, resolved) {
            case (.tag, .notFound): return .paneGone
            case (_, .ambiguous): return .targetAmbiguous
            default:
                // Its last run ended on what only a person can fix in the pane (#801, #804).
                var pane: String?
                if case .pane(let id) = resolved { pane = id }
                return ScheduleProblem.waiting(runs: history.filter { $0.scheduleID == schedule.id },
                                               enabled: schedule.enabled, targetPane: pane)
            }
        }
    }

    func entry(_ schedule: Schedule) -> ScheduleListEntry {
        var targetPane: String?
        if case .sendText(let action) = schedule.action, case .pane(let pane) = controller.resolveScheduleTarget(action.target) {
            targetPane = pane
        }
        return ScheduleListEntry(schedule: schedule, nextFireAt: schedule.enabled ? schedule.nextFireAt : nil,
                                 activeRun: active.first { $0.record.scheduleID == schedule.id }?.record,
                                 lastRun: history.first { $0.scheduleID == schedule.id }, problem: problemText(of: schedule),
                                 targetPane: targetPane)
    }

    /// The list's note (CLI, API): a schedule turned off because its pane was gone says so and since when (#770).
    func problemText(of schedule: Schedule) -> String? {
        guard let problem = problem(of: schedule) else { return nil }
        if let since = turnedOffPaneGoneSince(schedule, problem) {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HH:mm"
            return "turned off: its pane has been gone since \(formatter.string(from: since)); choose another pane "
                + "(cmds schedule edit ID --pane P), then turn it on"
        }
        return problem.english
    }

    /// When the schedule was turned off because its pane was gone (`turnOffIfPaneGone`), the time the pane went.
    func turnedOffPaneGoneSince(_ schedule: Schedule, _ problem: ScheduleProblem?) -> Date? {
        guard problem == .paneGone, !schedule.enabled else { return nil }
        return schedule.paneGoneLongEnough(now: now())
    }

    func list() -> ScheduleList {
        ScheduleList(schedules: schedules.map(entry), readOnly: readOnly)
    }

    func runs(scheduleID: String?, limit: Int) -> [ScheduleRun] {
        let all = active.map(\.record) + history
        return Array(all.filter { scheduleID == nil || $0.scheduleID == scheduleID }.prefix(limit))
    }

    // MARK: Changes (API, window)

    func requireWritable() throws {
        if let readOnlyReason { throw RPCError.invalidParams("schedules are read only: \(readOnlyReason.english)") }
    }

    func index(of id: String) throws -> Int {
        guard let index = schedules.firstIndex(where: { $0.id == id }) else { throw RPCError.notFound("schedule not found: \(id)") }
        return index
    }

    /// What is wrong with a new or changed schedule. `full` false: editing other parts of a schedule whose time has
    /// passed (or whose limit is gone) is fine.
    func problems(_ draft: ScheduleDraft, excluding id: String?, full: Bool) -> [ScheduleProblem] {
        var draft = draft
        // A pane target (the editor's choice) is checked as the tag it will be stored as (none is given yet).
        if case .sendText(var action) = draft.action, case .pane(let paneID) = action.target,
           let pane = targetablePane(paneID) {
            action.target = .tag(pane.scheduleTag ?? ScheduleIDs.make(prefix: ScheduleIDs.paneTagPrefix))
            draft.action = .sendText(action)
        }
        var problems = ScheduleValidation.problems(draft, accounts: controller.claudeAccounts.accounts, codex: codexLimits,
                                                   existing: schedules.filter { $0.id != id && $0.enabled }.count,
                                                   stored: schedules.filter { $0.id != id }.count, now: now())
        if !full { problems.removeAll(where: Self.dependsOnNow) }
        return problems
    }

    private func validate(_ draft: ScheduleDraft, excluding id: String?, full: Bool, adding: Bool = false) throws {
        let problems = problems(draft, excluding: id, full: full)
        guard problems.isEmpty else {
            var text = problems.map(\.english).joined(separator: "; ")
            // A new schedule can still be added off, which does not count; agents stopped here (#785).
            if adding, problems.contains(.tooManySchedules) {
                text += "; or add this one turned off (`--disabled`, or enabled: false) and turn it on later"
            }
            throw RPCError.invalidParams(text)
        }
    }

    private static func dependsOnNow(_ problem: ScheduleProblem) -> Bool {
        switch problem {
        case .onceInPast, .untilInPast, .noRunBeforeUntil, .accountNotLimited, .codexNotLimited: return true
        default: return false
        }
    }

    /// A pane given by id is stored as that pane's tag (given now if it has none): pane ids change when cmds restarts,
    /// tags do not. A `sendText` target (`{"pane": "p3"}`) must be a local terminal pane; a `continueSession` pane only
    /// breaks a tie between panes holding the session, so one that cannot be targeted is dropped.
    func storingPaneTags(_ draft: ScheduleDraft) throws -> ScheduleDraft {
        var stored = draft
        switch draft.action {
        case .sendText(var action):
            guard case .pane(let id) = action.target else { return draft }
            _ = try controller.resolvePane(id)  // its error says why the pane is not there (#757)
            guard let pane = targetablePane(id) else { throw RPCError.invalidParams(ScheduleProblem.targetInvalid.english) }
            action.target = .tag(controller.scheduleTag(for: pane))
            stored.action = .sendText(action)
        case .continueSession(var action):
            if controller.isLocalModelSession(action.sessionID) {
                throw RPCError.invalidParams(Self.localModelSessionProblem)
            }
            guard let id = action.pane else { return draft }
            action.paneTag = targetablePane(id).map(controller.scheduleTag(for:))
            action.pane = nil
            stored.action = .continueSession(action)
        case .startWorkspace:
            break
        }
        return stored
    }

    /// A `continueSession` schedule for a session that ran on a local model (#1121).
    static let localModelSessionProblem =
        "the session ran on a local model (ollama launch): a schedule cannot continue it, since a resume would run on an account"

    /// Pane `id`, if a schedule can target it (`AppController.isScheduleTarget`).
    private func targetablePane(_ id: String) -> Pane? {
        // An id or a pane's tag (#733).
        (try? controller.resolvePane(id)).flatMap { AppController.isScheduleTarget($0) ? $0 : nil }
    }

    @discardableResult
    func add(_ draft: ScheduleDraft, origin: ScheduleOrigin) throws -> Schedule {
        try requireWritable()
        let draft = try storingPaneTags(draft)
        try validate(draft, excluding: nil, full: true, adding: true)
        let now = now()
        var schedule = Schedule(id: ScheduleIDs.make(prefix: ScheduleIDs.schedulePrefix, taken: Set(schedules.map(\.id))),
                                draft: draft, origin: origin, createdAt: now)
        schedule.nextFireAt = draft.enabled ? nextFire(schedule, after: now) : nil
        schedules.append(schedule)
        scheduleLog.info("added schedule \(schedule.id, privacy: .public) (\(schedule.trigger.type, privacy: .public), \(schedule.action.type, privacy: .public))")
        save()
        emit(.schedules(id: schedule.id))
        checkDue()
        return self.schedule(id: schedule.id) ?? schedule
    }

    /// Replaces the user's parts of a schedule. A new trigger, or turning it on, recomputes `nextFireAt` from now.
    @discardableResult
    func update(id: String, _ change: (inout ScheduleDraft) -> Void) throws -> Schedule {
        try requireWritable()
        let index = try index(of: id)
        let old = schedules[index]
        var draft = old.draft
        change(&draft)
        draft = try storingPaneTags(draft)
        let rearm = ScheduleValidation.rearms(old: old.draft, new: draft)
        try validate(draft, excluding: id, full: ScheduleValidation.needsFullCheck(old: old.draft, new: draft))
        schedules[index].draft = draft
        // Looked at and changed by someone: a finished one stays another 30 days (#780).
        schedules[index].keptSince = now()
        // Another target, or turned on or off by hand: the pane is looked for afresh, and a schedule turned off by
        // hand is not said to be off because of its pane (#770, #772).
        if draft.action != old.draft.action || draft.enabled != old.enabled { schedules[index].forgetPaneGone() }
        dropKeptPrompt(of: id)  // a prompt kept for its pane is the old text, maybe for a schedule now off (#738)
        if !draft.enabled {
            schedules[index].nextFireAt = nil
        } else if !rearm, schedules[index].trigger.repeats {
            // A repeating limit trigger waiting for its next limit stays so (a reset it handled or skipped never
            // comes back).
            schedules[index].nextFireAt = recomputed(schedules[index], now: now())
        } else if rearm || schedules[index].nextFireAt == nil {
            schedules[index].nextFireAt = nextFire(schedules[index], after: now())
        }
        endIfOver(&schedules[index], now: now())  // a new end date before its next run (#750)
        scheduleLog.info("changed schedule \(id, privacy: .public)")
        save()
        emit(.schedules(id: id))
        let edited = schedules[index]
        checkDue()
        // Looked up again: `checkDue` may have moved others to Recently Deleted (#780); this one it keeps (`keptSince`).
        return schedule(id: id) ?? edited
    }

    /// Removes a schedule; its active run is cancelled, its history kept, and the schedule kept in Recently Deleted
    /// (`schedule.restore`). Returns when it was kept there (`restore(id:removedAt:)`, the window's Undo, #1056).
    @discardableResult
    func remove(id: String, by origin: ScheduleOrigin) throws -> Date {
        try requireWritable()
        let index = try index(of: id)
        for run in active where run.record.scheduleID == id { finish(run, .cancelled, .scheduleRemoved, notify: false) }
        dropKeptPrompt(of: id)
        let removedAt = keepRemoved(schedules[index], by: origin)
        schedules.remove(at: index)
        scheduleLog.info("removed schedule \(id, privacy: .public) (by \(origin.logDescription, privacy: .public))")
        save()
        emit(.schedules(id: id))
        arm()
        return removedAt
    }

    /// A schedule put back from Recently Deleted (`restore(id:)`), already checked and given a free id.
    func appendRestored(_ schedule: Schedule) { schedules.append(schedule) }

    /// Schedules moved to Recently Deleted as finished (`clearFinished`, #780).
    func dropCleared(_ ids: Set<String>) { schedules.removeAll { ids.contains($0.id) } }

    /// Run Now: a manual run, also of a schedule that is off. Its `nextFireAt` stays.
    @discardableResult
    func runNow(id: String) throws -> ScheduleRun {
        try requireWritable()
        guard let schedule = schedule(id: id) else { throw RPCError.notFound("schedule not found: \(id)") }
        return startRun(schedule, cause: .manual, dueAt: now())
    }

    /// Skips the next firing (the notice's Skip, `schedule.skip`, the window): a `skipped` run is noted and the
    /// schedule moves on as if it had run (a one-shot is turned off). `dueAt`: the firing the notice was about; a Skip
    /// that comes after that firing moved (it ran, or the limit changed) does nothing.
    @discardableResult
    func skip(id: String, dueAt expected: Date? = nil) throws -> ScheduleRun {
        try requireWritable()
        let index = try index(of: id)
        let schedule = schedules[index]
        guard schedule.enabled, let due = schedule.nextFireAt else {
            throw RPCError.invalidParams("schedule \(id) has no next run to skip")
        }
        if let expected, abs(expected.timeIntervalSince(due)) > 1 {
            throw RPCError.invalidParams("the run of schedule \(id) has already moved")
        }
        scheduleLog.info("schedule \(id, privacy: .public) skipped its run due \(due.timeIntervalSince1970)")
        let run = recordEndedRun(of: schedule, cause: .scheduled, dueAt: due, state: .skipped, reason: .skippedByUser,
                                 notify: false)
        advance(&schedules[index], due: due, now: now())
        withdrawNotice(of: id)
        save()
        emit(.schedules(id: id))
        arm()
        return run
    }

    func cancel(runID: String) throws {
        guard let run = active.first(where: { $0.record.id == runID }) else {
            if history.contains(where: { $0.id == runID }) { throw RPCError.invalidParams("run \(runID) has already ended") }
            throw RPCError.notFound("run not found: \(runID)")
        }
        finish(run, .cancelled, .cancelledByUser, notify: false)
    }

    // MARK: Notifications

    /// Failed, skipped and missed runs: the run's pane gets attention, else a macOS notification with Open Schedules.
    /// Successful runs with `always`: the workspace's sidebar text, without a ring.
    func notify(_ run: ScheduleRun, schedule: Schedule?) {
        let policy = schedule?.notify ?? .failures
        guard policy != .never else { return }
        // An interval comes round again soon: a skipped (agent busy) or missed run is only in the history.
        if case .interval? = schedule?.trigger, run.state == .skipped || run.state == .missed { return }
        // A pane that is gone stays gone: told once, then only in the list (its problem) and the history (#717).
        // So is a target several panes match (#736), and what only a person can answer in the pane (#801).
        // What only a person can answer is told again after 12 hours (they may have fixed it and it came back), and
        // every time for a restart's continue (`resume-<pane>`: each restart is its own event, #801).
        if let reason = run.reason, reason.notifiedOnce {
            let earlier = history.filter { $0.scheduleID == run.scheduleID && $0.id != run.id }
            let streak = Array(earlier.prefix { $0.reason == reason })
            if !streak.isEmpty, reason == .paneNotFound || reason == .ambiguousTarget
                || (!run.scheduleID.hasPrefix("resume-")
                    && !ScheduleRunTiming.repeatsNotice(run: run.startedAt, previous: streak[0].startedAt,
                                                   streakStart: streak[streak.count - 1].startedAt)) { return }
        }
        let title = String(localized: "Schedule “\(run.scheduleName)”")
        if run.state.isProblem {
            let body = ScheduleText.outcome(run)
            if let paneID = run.pane, let pane = controller.pane(id: paneID), !pane.isClosing {
                controller.raiseAttention(pane: pane, title: title, body: body, level: run.state == .failed ? .error : .warning)
            } else {
                // A missed run can still be done now, with one click (`runFromMissedNotice`).
                postNotification(title: title, body: body, missed: run.state == .missed ? run.scheduleID : nil)
            }
        } else if run.state == .succeeded, policy == .always {
            if let workspace = run.workspace, controller.workspace(id: workspace) != nil {
                try? controller.setStatus(workspaceID: workspace, text: "\(title): \(ScheduleText.outcome(run))",
                                              level: .success)
            } else {
                postNotification(title: title, body: ScheduleText.outcome(run))
            }
        }
    }

    /// Counts the run in the schedule's row of "pane not found" skips (`Schedule.notePaneGone`); a schedule whose pane
    /// has been gone for a day is turned off and kept, and the user told once. Turning it on again or giving it another
    /// target starts the row again (`update`) (#770). True when it was turned off (`run` is then not notified as a skip).
    func turnOffIfPaneGone(_ run: ScheduleRun) -> Bool {
        guard !readOnly, run.state != .missed, let index = schedules.firstIndex(where: { $0.id == run.scheduleID }) else { return false }
        let before = (schedules[index].paneGoneSince, schedules[index].paneGoneSkips)
        schedules[index].notePaneGone(run)
        let changed = before != (schedules[index].paneGoneSince, schedules[index].paneGoneSkips)
        guard schedules[index].enabled, let since = schedules[index].paneGoneLongEnough(now: now()) else {
            if changed { save() }
            return false
        }
        let id = run.scheduleID
        scheduleLog.info("schedule \(id, privacy: .public) turned off: its pane has been gone since \(since.timeIntervalSince1970)")
        schedules[index].enabled = false
        schedules[index].nextFireAt = nil
        withdrawNotice(of: id)
        save()
        emit(.schedules(id: id))
        arm()
        if schedules[index].notify != .never {
            postNotification(title: String(localized: "Schedule “\(run.scheduleName)”"), body: ScheduleText.turnedOffPaneGone(since: since))
        }
        return true
    }

    private func postNotification(title: String, body: String, missed scheduleID: String? = nil) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.categoryIdentifier = scheduleID == nil ? Self.notificationCategory : Self.missedCategory
        content.userInfo = ["schedules": true]
        if let scheduleID { content.userInfo[Self.missedScheduleKey] = scheduleID }
        #if DEBUG
        if debugCapturesNotifications {
            debugNotifications.append(["title": .string(title), "body": .string(body), "category": .string(content.categoryIdentifier),
                                       "schedule": scheduleID.map(JSONValue.string) ?? .null])
            return
        }
        #endif
        let request = UNNotificationRequest(identifier: "cmds.schedule.\(UUID().uuidString)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    /// The missed notification's Run Now: a manual run of that schedule (also when it is off), in the background.
    func runFromMissedNotice(id: String) {
        do {
            let run = try runNow(id: id)
            scheduleLog.info("schedule \(id, privacy: .public) run \(run.id, privacy: .public) from the missed notification")
        } catch {
            scheduleLog.error("Run Now of \(id, privacy: .public) from the notification: \(String(describing: error), privacy: .public)")
        }
    }
}

#if DEBUG
/// Tests: notifications kept here instead of shown (`debug.schedule_clock` with `capture`), so nothing appears on screen.
@MainActor var debugCapturesNotifications = false
@MainActor var debugNotifications: [JSONValue] = []
#endif
