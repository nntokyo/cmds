import Foundation

/// Team members whose context is nearly full (#865; docs/internals/orchestration.md "Context use").
///
/// One threshold (Settings › Agents › Orchestration, 80% by default) marks members on the team board and tells the
/// stall-notice pane once per crossing. Only kinds that report a figure take part (Claude Code and agy status lines,
/// Codex session file); a missing figure is never guessed. Pure rules; the app's team board (`TeamBoardSource`) keeps the state, and the stall notice reads it from there,
/// so both always agree.
public enum ContextWatch {
    public static let defaultPercent = 80
    public static let percentRange = 50...95
    /// A pane that crossed stays "high" until its figure falls this many points below the threshold, so small drops
    /// (an agent clearing old tool results) do not re-tell it.
    public static let hysteresis = 10.0
    /// `UserDefaults` key of the threshold (an app setting, not a socket method).
    public static let percentKey = "orchestration.contextPercent"

    /// The saved threshold, or the default when none is saved or it is out of range.
    public static func threshold(_ saved: Int?) -> Int {
        guard let saved, saved != 0 else { return defaultPercent }
        return min(max(saved, percentRange.lowerBound), percentRange.upperBound)
    }

    /// At or above the threshold; a missing figure never is.
    public static func isHigh(_ percent: Double?, threshold: Int) -> Bool {
        guard let percent else { return false }
        return percent >= Double(threshold)
    }

    /// Whether a pane is high now, with hysteresis: it becomes high at the threshold and stays high until its figure
    /// falls below `threshold - hysteresis`. A missing figure (after `/clear`, a new session, no agent) is never high,
    /// so an old figure is never carried over to a new session.
    public static func isHigh(_ percent: Double?, wasHigh: Bool, threshold: Int) -> Bool {
        guard let percent else { return false }
        return percent >= Double(threshold) || (wasHigh && percent >= Double(threshold) - hysteresis)
    }

    /// The command that compacts an agent of this kind; nil where none is known (agy, other agent CLIs, terminals).
    public static func compactCommand(kind: MemberKind) -> String? {
        switch kind {
        case .claude: return "/compact Keep the current task, decisions, open work and next steps."
        case .codex: return "/compact"
        default: return nil
        }
    }

    // MARK: Automatic compaction (opt-in, part 2)

    /// `UserDefaults` key of the opt-in (Settings only; not a security boundary).
    public static let autoCompactKey = "orchestration.autoCompact"
    /// The member has been idle by its hooks this long, and nobody typed into its pane this long.
    public static let compactIdle: TimeInterval = 5 * 60
    public static let noTypingFor: TimeInterval = 5 * 60
    /// At most one automatic compaction of a pane in this time.
    public static let compactGap: TimeInterval = 2 * 3600
    /// Tries per crossing (until the pane's own agent reports a figure below `threshold - hysteresis`), and the time between them.
    public static let maxAttempts = 3
    public static let attemptGap: TimeInterval = 30 * 60
    /// A queued command held longer than this is withdrawn and counts as an attempt.
    public static let holdLimit: TimeInterval = 10 * 60
    /// The `from` of the queue items cmds queues to compact.
    public static let queueSource = "cmds:compact"

    /// One pane's way from a crossing to a compaction.
    public struct Crossing: Equatable, Sendable {
        public enum State: String, Equatable, Sendable {
            /// Below the threshold (or not known): nothing to do.
            case armed
            /// Crossed on a figure the pane's own agent reported: a compaction may be queued.
            case high
            /// The command was typed into the pane: waiting for the compaction to be seen.
            case compacting
        }

        public var state: State = .armed
        /// The agent session the state is about; another one starts again at `armed`, with the tries kept.
        public var sessionID: String?
        public var attempts = 0
        public var lastAttemptAt: Date?
        /// The last compaction cmds started in the pane (kept across crossings and sessions: `compactGap`).
        public var lastCompactAt: Date?

        public init() {}
    }

    /// A new figure for the pane. `own`: reported by the pane's own agent process (its report's socket peer runs in
    /// the pane); figures from anything else never move the pane toward a compaction. A nil figure changes nothing.
    public static func advance(_ crossing: inout Crossing, percent: Double?, threshold: Int, sessionID: String?,
                               own: Bool) {
        if let sessionID, sessionID != crossing.sessionID {
            if crossing.sessionID != nil {
                // The tries stay counted: two sessions reporting in turns are no proof that a compaction helped.
                crossing.state = .armed
            }
            crossing.sessionID = sessionID
        }
        guard let percent else { return }
        if percent < Double(threshold) - hysteresis {
            crossing.state = .armed
            // The only proof that a compaction helped, from the pane's own agent: the tries start again.
            if own {
                crossing.attempts = 0
                crossing.lastAttemptAt = nil
            }
            return
        }
        switch crossing.state {
        case .armed:
            if own, percent >= Double(threshold) {
                crossing.state = .high
            }
        case .high, .compacting:
            break
        }
    }

    /// What the decision needs to know about the pane now.
    public struct Pane: Equatable, Sendable {
        public var kind: MemberKind
        /// How long the agent has been idle by its hooks (nil: not idle, or not known).
        public var idleFor: TimeInterval?
        /// Items waiting in the pane's queue.
        public var queued: Int
        /// How long ago a person last typed into the pane (nil: not since cmds started).
        public var sinceTyping: TimeInterval?
        public var local: Bool
        /// The stall notice's own pane (the manager's): never compacted by cmds.
        public var isNoticePane: Bool

        public init(kind: MemberKind, idleFor: TimeInterval?, queued: Int, sinceTyping: TimeInterval?, local: Bool,
                    isNoticePane: Bool) {
            self.kind = kind
            self.idleFor = idleFor
            self.queued = queued
            self.sinceTyping = sinceTyping
            self.local = local
            self.isNoticePane = isNoticePane
        }
    }

    /// Whether to queue the compaction command for the pane now (the opt-in is on).
    public static func shouldCompact(_ crossing: Crossing, pane: Pane, now: Date) -> Bool {
        guard crossing.state == .high, compactCommand(kind: pane.kind) != nil, pane.local, !pane.isNoticePane,
              pane.queued == 0, let idle = pane.idleFor, idle >= compactIdle,
              (pane.sinceTyping ?? .infinity) >= noTypingFor,
              crossing.attempts < maxAttempts else { return false }
        if let last = crossing.lastCompactAt, now.timeIntervalSince(last) < compactGap { return false }
        if let last = crossing.lastAttemptAt, now.timeIntervalSince(last) < attemptGap { return false }
        return true
    }

    /// The command was queued (an attempt; a held item that is withdrawn stays one).
    public static func attempted(_ crossing: inout Crossing, at now: Date) {
        crossing.attempts += 1
        crossing.lastAttemptAt = now
    }

    /// The queued command was typed into the pane.
    public static func delivered(_ crossing: inout Crossing, at now: Date) {
        crossing.state = .compacting
        crossing.lastCompactAt = now
    }

    /// The command cmds typed was worked on and the agent is idle again: armed again. The tries stay counted until the
    /// figure falls below `threshold - hysteresis`: a compaction that does not help must not go on forever (#1209).
    public static func compacted(_ crossing: inout Crossing) {
        crossing.state = .armed
    }
}

