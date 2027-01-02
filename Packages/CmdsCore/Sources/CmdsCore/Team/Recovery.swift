import Foundation

/// Recovery rule (#838 phase 3, #904; docs/internals/orchestration.md "Phase 3"): an agent stopped on an API or network
/// error is asked to carry on, once per error, when Settings › Agents › Orchestration › "Carry on after API and network
/// errors" is on (off by default, in the app only). Pure rules; the app's `RecoveryRunner` reads the team board and
/// queues the line through `PaneQueue`, so it is typed only at an idle, empty input box and never over a prompt.
public enum Recovery {
    public static let enabledKey = "orchestration.recovery"
    /// The error must have lasted this long (a moment's blip is often retried by the agent itself).
    public static let afterError: TimeInterval = 3 * 60
    public static let line = "Please carry on from where you stopped."
    /// At most this many lines per pane in `window`: a long outage is not answered again and again.
    public static let maxPerWindow = 3
    public static let window: TimeInterval = 60 * 60
    /// At most this many in a row: until the pane was `recovered` long without an error, or a person typed into it. An
    /// hourly rate alone would go on for as long as the outage (#1209).
    public static let maxInARow = 6
    public static let recovered: TimeInterval = 30 * 60
    /// A line still waiting in the queue this long is taken back.
    public static let holdLimit: TimeInterval = 10 * 60
    /// No line while a person typed into the pane this recently.
    public static let noTypingFor: TimeInterval = 3 * 60
    /// `PaneQueue.Item.from` of the lines this rule queues.
    public static let queueSource = "cmds:recover"

    /// An error counts only while the agent's input box is on screen: a pane scrolled back into its history shows old
    /// rows, which may hold an error that is over. Nor while the agent still works on the turn: it repeats the failed
    /// request itself (#1481).
    public static func errorOnScreen(_ error: TurnError.Kind?, inputBox: AgentInputBox.State,
                                     working: Bool = false) -> TurnError.Kind? {
        inputBox == .missing || working ? nil : error
    }

    /// The error kinds the rule answers: the others are a sign-in (the person's) or a limit (account switching).
    public static func answers(_ kind: TurnError.Kind) -> Bool { kind == .api || kind == .network }

    /// One pane's record between checks.
    public struct Track: Equatable, Sendable {
        /// When the current error was first seen (nil: no error now).
        public var errorSince: Date?
        /// A line was queued for the current error.
        public var answered = false
        /// When lines were queued (for `maxPerWindow`).
        public var sent: [Date] = []
        /// Lines queued in a row (for `maxInARow`), and when the last one was.
        public var inARow = 0
        public var lastSentAt: Date?
        /// Since when no error is seen (nil: there is one).
        public var clearSince: Date?
        /// The agent process the current error was seen in: another process is another error.
        public var process: Int32?

        public init(errorSince: Date? = nil, answered: Bool = false, sent: [Date] = [], process: Int32? = nil,
                    inARow: Int = 0, lastSentAt: Date? = nil) {
            self.inARow = inARow
            self.lastSentAt = lastSentAt
            self.errorSince = errorSince
            self.answered = answered
            self.sent = sent
            self.process = process
        }
    }

    /// Moves the record on with what the board reads now (nil: no error, or one the rule does not answer) and the
    /// process in front of the pane. `typedAt`: when a person last typed into it.
    /// `readable`: the agent's input box is on screen and it does not work (it may be trying again); else no error seen
    /// says nothing about the error being over.
    public static func observe(_ track: inout Track, error: TurnError.Kind?, process: Int32? = nil, typedAt: Date? = nil,
                               readable: Bool = true, now: Date) {
        if let typedAt, let last = track.lastSentAt, typedAt > last { track.inARow = 0 }
        track.sent = track.sent.filter { now.timeIntervalSince($0) < window }
        guard let error, answers(error) else {
            track.errorSince = nil
            track.answered = false
            track.process = nil
            // A limit or a sign-in error is not the end of the trouble either.
            guard readable, error == nil else { return track.clearSince = nil }
            let since = track.clearSince ?? now
            track.clearSince = since
            if now.timeIntervalSince(since) >= recovered { track.inARow = 0 }
            return
        }
        track.clearSince = nil
        if track.errorSince == nil || track.process != process {
            track.process = process
            track.errorSince = now
            track.answered = false
        }
    }

    /// What the decision needs to know about the pane now.
    public struct Pane: Equatable, Sendable {
        public var kind: MemberKind
        public var local: Bool
        /// Items waiting in the pane's queue.
        public var queued: Int
        /// How long ago a person last typed into the pane (nil: not since cmds started).
        public var sinceTyping: TimeInterval?
        /// The agent process in front was seen working since it started: the error came from one of its turns, not
        /// from an earlier session's screen left above a new one.
        public var workedSinceStart: Bool

        public init(kind: MemberKind, local: Bool, queued: Int, sinceTyping: TimeInterval?, workedSinceStart: Bool = true) {
            self.kind = kind
            self.local = local
            self.queued = queued
            self.sinceTyping = sinceTyping
            self.workedSinceStart = workedSinceStart
        }
    }

    /// Whether to queue the line now (the setting is on).
    public static func shouldAnswer(_ track: Track, pane: Pane, now: Date) -> Bool {
        guard pane.kind == .claude, pane.local, pane.workedSinceStart, pane.queued == 0, let since = track.errorSince, !track.answered,
              track.inARow < maxInARow, now.timeIntervalSince(since) >= afterError,
              (pane.sinceTyping ?? .infinity) >= noTypingFor else { return false }
        return track.sent.filter { now.timeIntervalSince($0) < window }.count < maxPerWindow
    }

    /// Whether the rule will answer the current error by itself, now or when its waits are over (the setting is on): what
    /// the operations view says about a stopped agent (#1488). Unlike `shouldAnswer`, a wait (the first minutes, the
    /// hourly limit, somebody typing) is no reason for no. An error not recorded yet counts only with the input box on
    /// screen: without it the rule never sees the error (`errorOnScreen`).
    public static func willAnswer(_ track: Track, pane: Pane, inputBox: AgentInputBox.State) -> Bool {
        pane.kind == .claude && pane.local && pane.workedSinceStart && pane.queued == 0 && !track.answered
            && track.inARow < maxInARow && (track.errorSince != nil || inputBox != .missing)
    }

    /// The line was queued for the current error.
    public static func answered(_ track: inout Track, at now: Date) {
        track.answered = true
        track.sent.append(now)
        track.inARow += 1
        track.lastSentAt = now
    }
}
