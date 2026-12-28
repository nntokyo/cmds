import Foundation

/// The panes that wait for their agent's resume, and whose turn it is (#1357). After a launch every pane with a session wants to start its
/// agent at once, and many agents starting together make the Mac slow: at most `atOnce` of them start at the same time, those the person
/// sees first. A resume somebody asked for is not held back.
public struct ResumeTurns: Sendable {
    public static let atOnce = 2
    /// An agent that reports nothing (it asks something first, or did not start) gives its place back.
    public static let givesBackAfter: TimeInterval = 20

    public struct Waiting: Equatable, Sendable {
        public var pane: String
        /// Queued by cmds itself as it started.
        public var atLaunch: Bool
        public var visible: Bool
        /// The resume was asked for, or the pane's terminal started.
        public var since: Date

        public init(pane: String, atLaunch: Bool, visible: Bool, since: Date) {
            self.pane = pane
            self.atLaunch = atLaunch
            self.visible = visible
            self.since = since
        }
    }

    /// What a look at a pane led to.
    public enum Look: Equatable, Sendable {
        /// The resume command was typed.
        case typed
        /// Nothing to resume any more.
        case moot
        /// Not at a prompt yet.
        case notReady
    }

    /// The panes whose agent is starting, and since when.
    private var starting: [String: Date] = [:]
    /// The panes not looked at, as every place is taken.
    private var held = Set<String>()

    public init() {}

    public func isHeld(_ pane: String) -> Bool { held.contains(pane) }

    /// The pane's agent reported, or its resume is off. True when that made a place free.
    public mutating func ended(_ pane: String) -> Bool {
        held.remove(pane)
        return starting.removeValue(forKey: pane) != nil
    }

    /// Looks at the panes that may start now, in their order. Returns how long until the next look; nil: nobody waits.
    public mutating func tick(_ waiting: [Waiting], now: Date, look: (String) -> Look) -> TimeInterval? {
        // Also a time after now (the clock was set back) is not waited for.
        starting = starting.filter { (0..<Self.givesBackAfter).contains(now.timeIntervalSince($0.value)) }
        let before = held
        held = []
        var next: TimeInterval?
        for pane in waiting.filter({ !$0.atLaunch }) + waiting.filter({ $0.atLaunch && $0.visible }) + waiting.filter({ $0.atLaunch && !$0.visible }) {
            if pane.atLaunch, starting.count >= Self.atOnce {
                held.insert(pane.pane)
                continue
            }
            switch look(pane.pane) {
            case .typed:
                if pane.atLaunch { starting[pane.pane] = now }
            case .moot: break
            case .notReady:
                // Looked at slowly only after a minute in which it could have started.
                if before.contains(pane.pane) { sinceTurn[pane.pane] = now }
                let since = max(pane.since, sinceTurn[pane.pane] ?? .distantPast)
                next = min(next ?? .infinity, PaneReadiness.resumeLookInterval(waited: now.timeIntervalSince(since)))
            }
        }
        let ids = Set(waiting.map(\.pane))
        sinceTurn = sinceTurn.filter { ids.contains($0.key) }
        if !held.isEmpty, let first = starting.values.min() {
            // The first place that comes back by itself; a report comes sooner.
            next = min(next ?? .infinity, max(0.1, Self.givesBackAfter - now.timeIntervalSince(first)))
        }
        return next
    }

    /// Since when a pane that was held back may start.
    private var sinceTurn: [String: Date] = [:]
}
