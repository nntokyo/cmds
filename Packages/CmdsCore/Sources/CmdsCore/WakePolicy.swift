import Foundation

/// Waking a sleeping Mac for scheduled runs (#498): which wake times cmds asks for, and what the privileged helper
/// (`cmds-wake-helper`, App/WakeHelper) accepts. Pure and dependency-free: the helper compiles this file on its own, so
/// both sides apply the same limits. Unit-tested (WakePolicyTests).
public enum WakePolicy {
    /// How long before a run the Mac is woken (time to wake, reconnect and start the run on time).
    public static let lead: TimeInterval = 2 * 60
    /// The most wake times held at once (cmds asks again after each run, so the next few firings are enough).
    public static let maxWakes = 20
    /// How far ahead a wake may be.
    public static let horizon: TimeInterval = 8 * 24 * 60 * 60
    /// A wake closer than this is not asked for: the Mac is awake now, and Keep the Mac awake for scheduled runs covers it.
    public static let minimumAhead: TimeInterval = 60
    /// The least time between two wakes: frequent schedules do not wake the Mac over and over (keep-awake holds it
    /// from 10 minutes before each run once it is awake), and nothing that reaches the helper can either.
    public static let minimumGap: TimeInterval = 15 * 60
    /// Wakes held for all macOS users together (each user's cmds has its own `maxWakes`).
    public static let maxWakesAllUsers = 60

    /// The wake times for these firing times: `lead` before each firing still far enough ahead, to whole seconds,
    /// sorted, at least `minimumGap` apart (a firing too close to the previous wake shares it), at most `maxWakes`.
    public static func wakeTimes(fireTimes: [Date], now: Date) -> [Date] {
        var result: [Date] = []
        for fire in fireTimes.sorted() {
            let wake = Date(timeIntervalSince1970: (fire.timeIntervalSince1970 - lead).rounded(.down))
            guard wake.timeIntervalSince(now) >= minimumAhead, wake.timeIntervalSince(now) <= horizon else { continue }
            if let last = result.last, wake.timeIntervalSince(last) < minimumGap { continue }
            result.append(wake)
            if result.count == maxWakes { break }
        }
        return result
    }

    public enum Rejection: Error, Equatable, CustomStringConvertible {
        case tooMany(Int)
        case notAhead
        case tooFar
        case tooClose
        case invalid

        public var description: String {
            switch self {
            case .tooMany(let count): return "\(count) wake times (at most \(WakePolicy.maxWakes))"
            case .notAhead: return "a wake time is not in the future"
            case .tooFar: return "a wake time is more than 8 days ahead"
            case .tooClose: return "two wake times are less than 15 minutes apart"
            case .invalid: return "a wake time is not a valid date"
            }
        }
    }

    /// The helper's check of a request (seconds since 1970): finite, at least `minimumAhead` ahead of `now` (less a few
    /// seconds for the time the request took), within `horizon`, at least `minimumGap` apart, at most `maxWakes`.
    /// Returns them sorted, to whole seconds.
    public static func validate(_ seconds: [Double], now: Date) throws -> [Date] {
        guard seconds.count <= maxWakes else { throw Rejection.tooMany(seconds.count) }
        var dates: [Double] = []
        for value in seconds {
            guard value.isFinite else { throw Rejection.invalid }
            let rounded = value.rounded(.down)
            let ahead = rounded - now.timeIntervalSince1970
            guard ahead >= minimumAhead - 10 else { throw Rejection.notAhead }
            guard ahead <= horizon + 60 else { throw Rejection.tooFar }
            dates.append(rounded)
        }
        dates.sort()
        for (earlier, later) in zip(dates, dates.dropFirst()) where later - earlier < minimumGap {
            throw Rejection.tooClose
        }
        return dates.map { Date(timeIntervalSince1970: $0) }
    }
}
