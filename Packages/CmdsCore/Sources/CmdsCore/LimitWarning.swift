import Foundation

/// The early warning before an account reaches its limit (#1434): once per window of an account and level, so that work can
/// be moved or slowed down in time. The limit itself is told elsewhere (`AppController.offerAccountSwitch`).
public struct LimitWarning: Equatable, Sendable {
    public var account: AgentLimits.ID
    /// "Claude · work"; agy's with the model group ("Antigravity 3P"), as each group has its own limits.
    public var displayName: String
    /// The window's id, as the agent names it.
    public var window: String
    /// The 7-day window, else the 5-hour one.
    public var weekly: Bool
    public var usedPercent: Double
    public var resetsAt: Date
}

/// What was told already, kept over launches. A window is known by its reset time.
public struct LimitWarnings: Codable, Equatable, Sendable {
    public struct Told: Codable, Equatable, Sendable {
        public var level: Double
        public var resetsAt: Date
    }

    /// By account and window ("claude/work seven_day"). More than one when two sign-ins report under one name (two users
    /// on one SSH host): each has its own reset time.
    public private(set) var told: [String: [Told]]

    public init(told: [String: [Told]] = [:]) { self.told = told }

    /// Two resets this close are the same window, rounded differently.
    static let sameReset: TimeInterval = 15 * 60
    /// The long window warns early, but at the first level only when it would be used up before it resets.
    static let early = 60.0
    static let late = 80.0

    /// The warnings these figures ask for; they count as told from then on. Windows without a reset time are left out:
    /// nothing says when they may warn again.
    public mutating func warnings(for limits: AgentLimits, now: Date) -> [LimitWarning] {
        told = told.compactMapValues { list in
            let left = list.filter { $0.resetsAt > now }
            return left.isEmpty ? nil : left
        }
        return limits.limits.compactMap { limit in
            guard let resetsAt = limit.resetsAt, resetsAt > now, let level = Self.level(of: limit, now: now) else { return nil }
            let key = "\(limits.id) \(limit.id)"
            let list = told[key] ?? []
            func isSame(_ one: Told) -> Bool { abs(one.resetsAt.timeIntervalSince(resetsAt)) <= Self.sameReset }
            if list.contains(where: { isSame($0) && $0.level >= level }) { return nil }
            told[key] = list.filter { !isSame($0) } + [Told(level: level, resetsAt: resetsAt)]
            // Used up: the limit's own notification tells it.
            guard limit.usedPercent < 100 else { return nil }
            let group = limits.agent == .antigravity ? AntigravityStatusLine.groupName(limit.id) : nil
            return LimitWarning(account: limits.id, displayName: ([limits.displayName] + [group].compactMap { $0 }).joined(separator: " "),
                                window: limit.id, weekly: Self.isWeekly(limit), usedPercent: limit.usedPercent, resetsAt: resetsAt)
        }
    }

    /// By length, not by id: agy names its windows after the model group (`gemini-weekly`).
    private static func isWeekly(_ limit: UsageLimit) -> Bool { limit.windowMinutes == 7 * 1440 }

    static func level(of limit: UsageLimit, now: Date) -> Double? {
        guard isWeekly(limit) || limit.windowMinutes == 300 else { return nil }
        if limit.usedPercent >= late { return late }
        guard isWeekly(limit), limit.usedPercent >= early, let elapsed = limit.elapsedPercent(at: now) else { return nil }
        return limit.usedPercent > elapsed ? early : nil
    }
}
