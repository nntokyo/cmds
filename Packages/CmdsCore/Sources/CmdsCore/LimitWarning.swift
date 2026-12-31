import Foundation

/// The early warning before an account reaches its limit (#1434): once per window of an account and level, so that work can
/// be moved or slowed down in time. The limit itself is told elsewhere (`AppController.offerAccountSwitch`).
public struct LimitWarning: Equatable, Sendable {
    public var account: AgentLimits.ID
    public var displayName: String
    /// `UsageLimit.sevenDay` or `UsageLimit.fiveHour`.
    public var window: String
    public var usedPercent: Double
    public var resetsAt: Date
}

/// What was told already, kept over launches. A window is known by its reset time.
public struct LimitWarnings: Codable, Equatable, Sendable {
    public struct Told: Codable, Equatable, Sendable {
        public var level: Double
        public var resetsAt: Date
    }

    /// By account and window ("claude/work seven_day").
    public private(set) var told: [String: Told]

    public init(told: [String: Told] = [:]) { self.told = told }

    /// Two resets this close are the same window, rounded differently.
    static let sameReset: TimeInterval = 15 * 60
    /// The long window warns early, but at the first level only when it would be used up before it resets.
    static let early = 60.0
    static let late = 80.0

    /// The warnings these figures ask for; they count as told from then on. Windows without a reset time are left out:
    /// nothing says when they may warn again.
    public mutating func warnings(for limits: AgentLimits, now: Date) -> [LimitWarning] {
        told = told.filter { $0.value.resetsAt > now }
        return limits.limits.compactMap { limit in
            guard let resetsAt = limit.resetsAt, resetsAt > now, let level = Self.level(of: limit, now: now) else { return nil }
            let key = "\(limits.id) \(limit.id)"
            if let last = told[key], abs(last.resetsAt.timeIntervalSince(resetsAt)) <= Self.sameReset, last.level >= level { return nil }
            told[key] = Told(level: level, resetsAt: resetsAt)
            // Used up: the limit's own notification tells it.
            guard limit.usedPercent < 100 else { return nil }
            return LimitWarning(account: limits.id, displayName: limits.displayName, window: limit.id,
                                usedPercent: limit.usedPercent, resetsAt: resetsAt)
        }
    }

    static func level(of limit: UsageLimit, now: Date) -> Double? {
        guard limit.id == UsageLimit.sevenDay || limit.id == UsageLimit.fiveHour else { return nil }
        if limit.usedPercent >= late { return late }
        guard limit.id == UsageLimit.sevenDay, limit.usedPercent >= early else { return nil }
        // Without the window's length the pace is unknown: warn.
        guard let elapsed = limit.elapsedPercent(at: now) else { return early }
        return limit.usedPercent > elapsed ? early : nil
    }
}
