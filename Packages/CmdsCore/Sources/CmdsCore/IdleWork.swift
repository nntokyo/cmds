import Foundation

/// A value made again only when what it is made from changes (#1158: the sidebar's agent and limits tooltips).
public struct Memo<Key: Equatable, Value> {
    private var key: Key?
    private var value: Value?

    public init() {}

    /// `make()`'s value for `key`: the one kept while `key` is the same.
    public mutating func value(for key: Key, _ make: () -> Value) -> Value {
        if let value, self.key == key { return value }
        let fresh = make()
        self.key = key
        value = fresh
        return fresh
    }
}

/// When a periodic check may take the terminal screen it read last instead of reading it again (#1158: the chat view's
/// tick, the usage-limit scan). `key` holds what says the screen may have changed: the program's last write to its
/// terminal (`outputAt`) and the grid and cursor. A read is reused only after two identical reads were taken at least
/// `settle` after that write (the terminal may still be drawing it), while `key` is the same and for at most `maxAge`
/// after the last read: a screen that changes without a write to the terminal (a clear by the terminal itself, a
/// reflow) is missed for at most `maxAge`.
public struct ScreenReuse<Key: Equatable> {
    public static var settle: TimeInterval { 0.5 }
    public static var maxAge: TimeInterval { 2 }

    private var key: Key?
    private var readAt: TimeInterval = 0
    /// The last read was taken after `settle`.
    private var lastSettled = false
    /// Two identical settled reads in a row with this key.
    private var stable = false

    public init() {}

    /// Whether the last read may be used now.
    public func reuses(key: Key, outputAt: TimeInterval, now: TimeInterval) -> Bool {
        stable && key == self.key && now >= readAt && now - readAt < Self.maxAge && readAt - outputAt >= Self.settle
    }

    /// A read was taken at `now`; `sameAsLast`: it equals the read before it.
    public mutating func noteRead(key: Key, outputAt: TimeInterval, now: TimeInterval, sameAsLast: Bool) {
        let settled = now - outputAt >= Self.settle
        stable = settled && lastSettled && sameAsLast && key == self.key
        lastSettled = settled
        self.key = key
        readAt = now
    }

    /// Something else says the screen changed (an agent hook): read again, twice, before reusing.
    public mutating func reset() {
        self = ScreenReuse()
    }
}

/// How often the metadata scan runs (#1158): every `interval` while someone looks or something waits for it, every
/// `quietInterval` otherwise.
public enum ScanPace {
    public static let interval: TimeInterval = 2
    public static let quietInterval: TimeInterval = 6
    /// Requests to the app's socket (the CLI, MCP, agents polling) keep the pace this long.
    public static let requestWindow: TimeInterval = 30

    /// Whether a timer tick (every `interval`, with some slack) scans now.
    public static func due(watched: Bool, sinceLastScan: TimeInterval, interval: TimeInterval = interval,
                           quietInterval: TimeInterval = quietInterval) -> Bool {
        watched || sinceLastScan >= quietInterval - interval / 2
    }
}

extension AgentFormat {
    /// What `limitLines` shows that changes with time alone, one entry per window: the time to its reset (whole minutes,
    /// whole seconds under a minute) and the share of the window elapsed, as shown. With the windows themselves, the
    /// key under which those lines stay the same (#1158).
    public static func limitLinesClock(_ limits: [UsageLimit], now: Date) -> [String] {
        limits.map { limit in
            var parts: [String] = []
            if let resetsAt = limit.resetsAt {
                let interval = resetsAt.timeIntervalSince(now)
                parts.append(interval > 0 && interval < 60 ? "s\(Int(interval))" : "m\(Int((interval / 60).rounded(.down)))")
            }
            if let elapsed = limit.elapsedPercent(at: now) { parts.append(percent(elapsed)) }
            return parts.joined(separator: "|")
        }
    }
}
