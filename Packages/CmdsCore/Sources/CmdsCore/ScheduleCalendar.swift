import Foundation

/// When a schedule fires next. Pure, unit-tested (ScheduleCalendarTests).
public enum ScheduleCalendar {
    /// The next firing time of `trigger` after `date`, or nil when it does not fire again.
    /// - `once`: `at` while it is still ahead.
    /// - `weekly`: the earliest of its weekdays × times in the rule's zone (`timeZone` when it has none). A time in a
    ///   spring-forward gap fires at the first instant after the gap; a time repeated by a fall-back fires once.
    /// - `limitReset` (once): the account's `resetsAt + delay` while it has a limit (it may already have passed: the
    ///   run is then due at once, or late); `date` when the limit was cleared; nil when the account is gone.
    /// - `codexLimitReset` (once): `codex.exhaustedReset + delay`; `date` when no window is used up (Codex is usable);
    ///   nil when Codex limits are not known (`recomputed` keeps the stored time then).
    /// - Repeating limit triggers: the reset + delay only when it is after `date` (the last firing handled, so one
    ///   reset never fires twice); nil otherwise, also when there is no limit (it waits for the next one).
    public static func nextFire(_ trigger: ScheduleTrigger, after date: Date, accounts: [ClaudeAccount],
                                codex: AgentLimits? = nil, timeZone: TimeZone = .current) -> Date? {
        switch trigger {
        case .once(let at):
            return at > date ? at : nil
        case .weekly(let rule):
            return nextWeekly(rule, after: date, timeZone: timeZone)
        case .limitReset(let name, let delay, let repeats):
            guard let account = accounts.first(where: { $0.hasName(name) }) else { return nil }
            return limitFire(reset: account.limit?.resetsAt, delay: delay, repeats: repeats, after: date)
        case .codexLimitReset(let delay, let repeats):
            guard let codex else { return nil }
            return limitFire(reset: codex.exhaustedReset, delay: delay, repeats: repeats, after: date)
        case .interval(let every, let from):
            return nextInterval(every: every, from: from, after: date)
        }
    }

    /// Where a new interval counts from: local midnight today when the interval divides a day (so 5 minutes runs at
    /// :00, :05 …, 2 hours at 00:00, 02:00 …, like cron), else now to the minute.
    public static func intervalStart(every: TimeInterval, now: Date, timeZone: TimeZone = .current) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let seconds = Int(every.rounded())
        if seconds > 0, 86400 % seconds == 0 { return calendar.startOfDay(for: now) }
        return Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 60).rounded(.down) * 60)
    }

    /// The first `from + k × every` (k ≥ 0) after `date`; nil for an interval that is not positive.
    public static func nextInterval(every: TimeInterval, from: Date, after date: Date) -> Date? {
        guard every > 0 else { return nil }
        guard date >= from else { return from }
        let steps = (date.timeIntervalSince(from) / every).rounded(.down) + 1
        return from.addingTimeInterval(steps * every)
    }

    private static func limitFire(reset: Date?, delay: TimeInterval, repeats: Bool, after date: Date) -> Date? {
        guard let reset else { return repeats ? nil : date }
        let fire = reset.addingTimeInterval(delay)
        return !repeats || fire > date ? fire : nil
    }

    /// A limit trigger's `nextFireAt` after its account's or Codex's limits changed (other triggers keep theirs):
    /// - a one-shot follows the limit (`nextFire` after `now`);
    /// - a repeating one fires for a reset after the last firing handled (`lastDueAt`, else when it was created);
    /// - Codex limits that are not known (after a relaunch, before a Codex session reported them) keep the stored
    ///   time, and a repeating trigger never drops a pending firing it has not handled yet.
    public static func recomputed(_ schedule: Schedule, now: Date, accounts: [ClaudeAccount], codex: AgentLimits?,
                                  timeZone: TimeZone = .current) -> Date? {
        let trigger = schedule.trigger
        guard trigger.followsLimit else { return schedule.nextFireAt }
        if case .codexLimitReset = trigger, codex == nil { return schedule.nextFireAt }
        if case .limitReset(let name, _, _) = trigger, !accounts.contains(where: { $0.hasName(name) }) { return nil }
        guard trigger.repeats else { return nextFire(trigger, after: now, accounts: accounts, codex: codex, timeZone: timeZone) }
        let handled = schedule.lastDueAt ?? schedule.createdAt
        let next = nextFire(trigger, after: handled, accounts: accounts, codex: codex, timeZone: timeZone)
        if next == nil, let pending = schedule.nextFireAt, pending > handled { return pending }
        return next
    }

    /// `next` when it is before a schedule's end (`ScheduleDraft.until`, #750), else nil (it does not fire at or after
    /// its end).
    public static func clamped(_ next: Date?, until: Date?) -> Date? {
        guard let next, let until else { return next }
        return next < until ? next : nil
    }

    /// The exclusive end for a last day to run (`--until YYYY-MM-DD`, the editor): the start of the following day in
    /// `timeZone`; nil for a text that is not a date.
    public static func until(lastDay text: String, timeZone: TimeZone = .current) -> Date? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }),
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = DateComponents(year: year, month: month, day: day)
        // `2026-02-30` is not a day (Calendar would roll it over to March).
        guard components.isValidDate(in: calendar), let start = calendar.date(from: components) else { return nil }
        return calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: start))
    }

    /// The last day a schedule ending at `until` runs, as `YYYY-MM-DD` in `timeZone` (the day before the end instant).
    public static func lastDay(until: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let day = calendar.dateComponents([.year, .month, .day], from: until.addingTimeInterval(-1))
        return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }

    /// The zone a weekly rule runs in: its own, else `fallback` (the Mac's).
    public static func zone(of rule: WeeklyRule, fallback: TimeZone = .current) -> TimeZone {
        rule.timeZone.flatMap(TimeZone.init(identifier:)) ?? fallback
    }

    /// The zone a trigger's days are counted in (its end date, #750): a weekly rule's own, else `fallback`.
    public static func zone(of trigger: ScheduleTrigger, fallback: TimeZone = .current) -> TimeZone {
        if case .weekly(let rule) = trigger { return zone(of: rule, fallback: fallback) }
        return fallback
    }

    public static func nextWeekly(_ rule: WeeklyRule, after date: Date, timeZone: TimeZone = .current) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone(of: rule, fallback: timeZone)
        var best: Date?
        for day in rule.weekdays {
            for time in rule.times {
                let wanted = DateComponents(hour: time.hour, minute: time.minute, second: 0, weekday: day.calendarWeekday)
                guard var next = calendar.nextDate(after: date, matching: wanted, matchingPolicy: .nextTime,
                                                   repeatedTimePolicy: .first, direction: .forward) else { continue }
                // A fall-back repeats an hour: its second pass is not another firing.
                if isRepeatedWallTime(next, calendar: calendar),
                   let later = calendar.nextDate(after: next, matching: wanted, matchingPolicy: .nextTime,
                                                 repeatedTimePolicy: .first, direction: .forward) {
                    next = later
                }
                if best.map({ next < $0 }) ?? true { best = next }
            }
        }
        return best
    }

    /// `date` shows a wall time that was already shown earlier the same day (the second pass of a fall-back hour).
    static func isRepeatedWallTime(_ date: Date, calendar: Calendar) -> Bool {
        let parts: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute]
        let wall = calendar.dateComponents(parts, from: date)
        // Fall-backs are 1 h almost everywhere (30 min on Lord Howe Island).
        return [1800.0, 3600.0].contains { calendar.dateComponents(parts, from: date.addingTimeInterval(-$0)) == wall }
    }
}

/// What to do with a schedule whose `nextFireAt` has come (or passed while the Mac slept or cmds was not running).
public enum ScheduleCatchUp {
    /// A firing this late still counts as on time (timer tolerance, the 60 s safety check).
    public static let onTimeGrace: TimeInterval = 90

    public enum Decision: Equatable, Sendable {
        case notDue
        case run(ScheduleRun.Cause)
        case missed
    }

    /// Why a time passed without its run (#45 phase 5): cmds started after it, else the Mac woke after it, else not
    /// known (`missed`). `launchedAt`: when this cmds started its schedules; `lastWakeAt`: the latest wake it saw.
    public static func missedReason(due: Date, launchedAt: Date, lastWakeAt: Date?) -> ScheduleReason {
        if launchedAt > due { return .cmdsNotRunning }
        if let lastWakeAt, lastWakeAt > due { return .macAsleep }
        return .missed
    }

    /// The last of a repeating schedule's times at or before `now`, starting from `due` (several passed while the Mac
    /// slept for days); `due` when it is the only one. `next` gives the time after a time.
    public static func latestPassed(_ due: Date, now: Date, next: (Date) -> Date?) -> (due: Date, next: Date?) {
        var current = due
        var following = next(current)
        var steps = 0
        while let candidate = following, candidate <= now, steps < 1000 {
            current = candidate
            following = next(candidate)
            steps += 1
        }
        return (current, following)
    }

    /// One run at most, however many slots passed: on time, or one `catchUp` within the late policy, else missed.
    /// `nextSlot`: the schedule's time after `nextFireAt` (weekly), for `untilNextRun`.
    public static func decide(nextFireAt: Date?, now: Date, late: ScheduleLatePolicy, nextSlot: Date? = nil) -> Decision {
        guard let due = nextFireAt, due <= now else { return .notDue }
        let lateBy = now.timeIntervalSince(due)
        if lateBy <= onTimeGrace { return .run(.scheduled) }
        switch late {
        case .runIfWithin(let window) where lateBy <= window:
            return .run(.catchUp)
        case .untilNextRun:
            // `nextFireAt` should be the latest time that passed (`latestPassed`): its next one is still to come.
            if let nextSlot { return now < nextSlot ? .run(.catchUp) : .missed }
            return lateBy <= ScheduleLimits.maxLateWindow ? .run(.catchUp) : .missed
        default:
            return .missed
        }
    }
}
