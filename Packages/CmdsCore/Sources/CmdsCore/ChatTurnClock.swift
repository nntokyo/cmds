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
    /// When a chat view last saw the agent working.
    public private(set) var lastWorkingAt: Date?
    /// How long the agent must look at rest before the turn counts as over: a moment without the working line
    /// (between tool calls, a view that has not applied the pane's state yet) does not start the count again.
    public static let restTime: TimeInterval = 3
    /// Longer than this without a look (no chat view open, not a late tick): the wait for rest starts again.
    public static let gapTime: TimeInterval = 10
    /// A prompt is written a moment before the screen shows the work: one this much older than the last rest seen
    /// can still be the running turn's.
    public static let startSlack: TimeInterval = 10

    public func sawWorking(at now: Date) {
        restSince = nil
        lastSeen = now
        lastWorkingAt = now
        if workingSeenAt == nil { workingSeenAt = now }
    }

    /// The transcript says the turn ended (it marks the ends of turns): rest now, without waiting.
    public func sawTurnEnded(at now: Date) {
        lastSeen = now
        restSince = nil
        restSeenAt = now
        workingSeenAt = nil
    }

    public func sawRest(at now: Date) {
        // Not looked at for a while (no chat view open): this is the first sight of rest, not the end of a wait.
        if let last = lastSeen, now.timeIntervalSince(last) > Self.gapTime { restSince = nil }
        lastSeen = now
        let since = restSince ?? now
        restSince = since
        guard now.timeIntervalSince(since) >= Self.restTime else { return }
        restSeenAt = now
        workingSeenAt = nil
    }

    /// The turn's start. `transcript`: the transcript's start of the running turn; when the transcript marks the ends
    /// of turns (`trusted`) it is the running turn's own. Otherwise the newer of it and `prompt` (the newest prompt
    /// sent at rest) when it came after the agent was last seen at rest (`startSlack`), else when the turn was first
    /// seen working (a turn that left no line yet, or one read from its middle). A time ahead of now is not used.
    public func start(transcript: Date?, trusted: Bool, prompt: Date?, now: Date) -> Date {
        if trusted, let transcript, transcript <= now { return transcript }
        let usable = [transcript, prompt].compactMap { $0 }.filter { start in
            start <= now && restSeenAt.map { start > $0.addingTimeInterval(-Self.startSlack) } ?? true
        }
        return usable.max() ?? workingSeenAt ?? now
    }
}
