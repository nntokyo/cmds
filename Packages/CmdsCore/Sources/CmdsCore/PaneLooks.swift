import Foundation

/// When a pane is looked at again (its processes, its whole screen with styles) while a queued instruction or a scheduled
/// prompt waits for it. A look on every tick for the hours a permission prompt stays unanswered was half of the app's
/// main-thread work (#1264). Looking later only delays the text: whether it is typed is decided by a fresh look.
public struct PaneLooks: Equatable, Sendable {
    /// What a look saw in the way of the text.
    public enum Obstacle: Equatable, Sendable {
        /// Nothing, or something that is over in a moment: a screen that has to settle, a switch, a resume, other typing.
        case passing
        /// The agent reports that it works, or that a subagent does: no text goes in, whatever the screen shows (#1225).
        case work
        /// macOS is late to tell what runs there (#1311): each such look may hold the main thread for half a second.
        case late
        /// A person, a program or a limit: a question, a dialog, typed text. Often for hours, but also for the moment
        /// in which a shell or an agent starts.
        case held
    }

    /// What the agent in the pane reports, known without a look.
    public struct Report: Equatable, Sendable {
        public var activity: AgentActivity
        public var subagentRunning: Bool

        public init(activity: AgentActivity = .none, subagentRunning: Bool = false) {
            self.activity = activity
            self.subagentRunning = subagentRunning
        }
    }

    /// How often a pane is looked at while something stays in the way; else on every tick. As long as Claude Code's
    /// screen has to be still (`PaneReadiness.agentIdleTime`), so two equal looks can be enough for that.
    public static let interval: TimeInterval = 2
    /// How long something other than work is in the way before the looks get fewer.
    public static let heldTime: TimeInterval = 15

    private struct Look: Equatable {
        var at: Date
        var obstacle: Obstacle
        var report: Report
        /// Since when every look saw something in the way.
        var since: Date
    }
    private var last: Look?

    public init() {}

    /// Whether this tick looks. At once when the agent reports something else than at the last look.
    public func due(at now: Date, report: Report) -> Bool {
        guard let last, last.report == report, now >= last.at else { return true }
        switch last.obstacle {
        case .passing: return true
        case .held where last.at.timeIntervalSince(last.since) < Self.heldTime: return true
        case .work, .late, .held: return now.timeIntervalSince(last.at) >= Self.interval
        }
    }

    /// After each look.
    public mutating func looked(at now: Date, report: Report, saw obstacle: Obstacle) {
        let since = last.flatMap { $0.obstacle == .passing || $0.since > now ? nil : $0.since } ?? now
        last = Look(at: now, obstacle: obstacle, report: report, since: since)
    }

    /// The next tick looks.
    public mutating func reset() { last = nil }
}
