import Foundation

/// The next runs of the enabled schedules, earliest first: what the sidebar's line and its tooltip name. Asked at every reading of
/// the Mac and every agent report, so it neither sorts all schedules nor makes a text (#1155).
public struct NextRuns: Equatable {
    public struct Run: Equatable {
        public let name: String
        public let at: Date
    }

    public let runs: [Run]

    /// The first `count`; two at the same time stay in the order of `schedules`.
    public init(of schedules: [Schedule], count: Int) {
        var runs: [Run] = []
        for schedule in schedules where schedule.enabled && count > 0 {
            guard let at = schedule.nextFireAt, runs.count < count || at < runs[runs.count - 1].at else { continue }
            runs.insert(Run(name: schedule.name, at: at), at: runs.firstIndex { at < $0.at } ?? runs.count)
            if runs.count > count { runs.removeLast() }
        }
        self.runs = runs
    }

    /// What the texts of these runs depend on: the runs, and how each date is written (today, within `week`, later). The texts of
    /// one key are the same, also a while later. The calendar brings the time zone and the language's way to write a time.
    public struct Key: Equatable {
        let runs: [Run]
        let today: Date
        let near: [Bool]
        let calendar: Calendar
    }

    /// Dates nearer than this have their weekday instead of the day of the month.
    public static let week: TimeInterval = 6 * 86400

    public func key(now: Date, calendar: Calendar = .current) -> Key {
        Key(runs: runs, today: calendar.startOfDay(for: now), near: runs.map { abs($0.at.timeIntervalSince(now)) < Self.week },
            calendar: calendar)
    }
}
