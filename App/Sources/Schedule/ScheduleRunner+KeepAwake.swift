import AppKit
import CmdsCore

/// Keeps the Mac from idle sleep for scheduled runs (#498; `ScheduleKeepAwake`, `KeepAwakeManager.holdForSchedules`):
/// from `ScheduleKeepAwake.lead` before an enabled schedule's firing until it is handled, and while a run is in progress.
/// Settings › Agents › Keep the Mac awake for scheduled runs (on by default); only matters with cmds › Prevent Idle Sleep
/// off. No administrator rights: a Mac that already sleeps, or has its lid closed, is not woken.
extension ScheduleRunner {
    func updateKeepAwake() {
        // Wakes for a Mac already asleep (#498; WakeHelper, only when the user turned it on). Not from a read-only copy:
        // the instance that runs the schedules owns them.
        if started, !readOnly {
            WakeHelper.shared.update(fireTimes: ScheduleKeepAwake.nextFireTimes(schedules).map { $0.addingTimeInterval(-clockOffset) })
        }
        keepAwakeTimer?.invalidate()
        keepAwakeTimer = nil
        guard started, !readOnly, AppSettings.shared.scheduleKeepAwake else {
            KeepAwakeManager.shared.holdForSchedules(nil)
            return
        }
        let now = now()
        let decision = ScheduleKeepAwake.decide(nextFireTimes: ScheduleKeepAwake.nextFireTimes(schedules),
                                                activeRuns: active.count, now: now)
        KeepAwakeManager.shared.holdForSchedules(assertionName(decision))
        guard let recheck = decision.recheckAt else { return }
        let timer = Timer(fire: recheck.addingTimeInterval(-clockOffset), interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateKeepAwake() }
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        keepAwakeTimer = timer
    }

    /// What `pmset -g assertions` shows (English, no prompts or commands): which run the Mac is kept awake for.
    private func assertionName(_ decision: ScheduleKeepAwake.Decision) -> String? {
        if decision.running {
            let names = active.map(\.schedule.name)
            return "cmds: scheduled run \"\(names.first ?? "")\"" + (names.count > 1 ? " and \(names.count - 1) more" : "") + " in progress"
        }
        guard let upcoming = decision.upcoming else { return nil }
        let name = schedules.first { $0.enabled && $0.nextFireAt == upcoming }?.name ?? ""
        return "cmds: scheduled run \"\(name)\" at \(Self.assertionTime.string(from: upcoming))"
    }

    private static let assertionTime: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()
}
