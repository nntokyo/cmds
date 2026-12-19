import Foundation

/// When the agent's turn began, kept by the pane (#1028): a chat view made again (another workspace or tab shown and
/// back, the CLI and back) goes on counting instead of starting at 0.
public final class ChatTurnClock {
    public init() {}

    /// When a chat view here first saw the turn working.
    public private(set) var workingSeenAt: Date?
    /// When a chat view here last saw the agent at rest (not working, no question) for `restTime`.
    public private(set) var restSeenAt: Date?
    /// Since when it has looked at rest, not yet for `restTime`.
    private var restSince: Date?
    /// The last time a chat view looked: a gap (no view open) starts the wait for rest again.
    private var lastSeen: Date?
    /// How long the agent must look at rest before the turn counts as over: a moment without the working line
    /// (between tool calls, a view that has not applied the pane's state yet) does not start the count again.
    public static let restTime: TimeInterval = 3

    public func sawWorking(at now: Date) {
        restSince = nil
        lastSeen = now
        if workingSeenAt == nil { workingSeenAt = now }
    }

    public func sawRest(at now: Date) {
        // Not looked at for a while (no chat view open): this is the first sight of rest, not the end of a wait.
        if let last = lastSeen, now.timeIntervalSince(last) > Self.restTime { restSince = nil }
        lastSeen = now
        let since = restSince ?? now
        restSince = since
        guard now.timeIntervalSince(since) >= Self.restTime else { return }
        restSeenAt = now
        workingSeenAt = nil
    }

    /// The turn's start: the newest of `starts` (the transcript's start of the running turn, the newest prompt typed
    /// at rest) that came after the agent was last seen at rest, else when the turn was first seen working (a turn
    /// that left no line yet, or one the agent began by itself). A time ahead of now (another clock) is not used.
    public func start(_ starts: [Date?], now: Date) -> Date {
        let usable = starts.compactMap { $0 }.filter { start in
            start <= now && restSeenAt.map { start > $0 } ?? true
        }
        return usable.max() ?? workingSeenAt ?? now
    }
}
