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
    /// How long the agent must look at rest before the turn counts as over: a moment without the working line
    /// (between tool calls, a view that has not applied the pane's state yet) does not start the count again.
    public static let restTime: TimeInterval = 3

    public func sawWorking(at now: Date) {
        restSince = nil
        if workingSeenAt == nil { workingSeenAt = now }
    }

    public func sawRest(at now: Date) {
        let since = restSince ?? now
        restSince = since
        guard now.timeIntervalSince(since) >= Self.restTime else { return }
        restSeenAt = now
        workingSeenAt = nil
    }

    /// The turn's start: the newest prompt when it was sent after the agent was last seen at rest (a turn begun while
    /// no chat view looked, or before one was opened), else when the turn was first seen working (a turn the agent
    /// began by itself). A prompt dated ahead of now (another clock) is not used.
    public func start(newestPrompt: Date?, now: Date) -> Date {
        let seen = workingSeenAt ?? now
        guard let prompt = newestPrompt, prompt <= now else { return seen }
        if let rest = restSeenAt, prompt <= rest { return seen }
        return prompt
    }
}
