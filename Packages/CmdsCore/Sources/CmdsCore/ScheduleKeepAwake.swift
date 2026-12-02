import Foundation

/// Keeping the Mac from idle sleep for scheduled runs (#498), when cmds › Prevent Idle Sleep is off: from `lead` before
/// an enabled schedule's next firing until that firing is handled, and while a run is in progress. No administrator
/// rights: an idle-sleep assertion cannot wake a Mac that already sleeps or has its lid closed. Pure, unit-tested.
public enum ScheduleKeepAwake {
    /// How long before a firing the Mac is kept awake (long enough for an idle timer of a few minutes not to fire first).
    public static let lead: TimeInterval = 10 * 60

    public struct Decision: Equatable, Sendable {
        /// The firing the Mac is kept awake for (nil: none ahead within `lead`).
        public let upcoming: Date?
        /// A run is in progress.
        public let running: Bool
        /// When to decide again because a firing comes within `lead` (nil: no later firing known).
        public let recheckAt: Date?

        public var hold: Bool { upcoming != nil || running }

        public init(upcoming: Date?, running: Bool, recheckAt: Date?) {
            self.upcoming = upcoming
            self.running = running
            self.recheckAt = recheckAt
        }
    }

    /// `nextFireAt` of the enabled schedules (a passed one counts until the runner handles it), `activeRuns` in progress.
    public static func decide(nextFireTimes: [Date], activeRuns: Int, now: Date) -> Decision {
        let soon = nextFireTimes.filter { $0.timeIntervalSince(now) <= lead }.min()
        let later = nextFireTimes.filter { $0.timeIntervalSince(now) > lead }.min()
        return Decision(upcoming: soon, running: activeRuns > 0, recheckAt: later.map { $0.addingTimeInterval(-lead) })
    }

    /// The enabled schedules' firing times (read-only files: none, as nothing runs).
    public static func nextFireTimes(_ schedules: [Schedule]) -> [Date] {
        schedules.filter(\.enabled).compactMap(\.nextFireAt)
    }
}
