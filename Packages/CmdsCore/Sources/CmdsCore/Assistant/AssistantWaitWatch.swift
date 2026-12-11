import Foundation

/// Announcing every agent that starts waiting for the user (#243 P2, opt-in: Settings › Assistant › Tell me when any
/// agent needs me). Fed with all panes' agent states as the app already tracks them (hooks, title); nothing reads the
/// screen. A pane is announced when it turns to waiting, not for a wait that was there when it was first seen (turning
/// the setting on, launching), and at most once per `repeatInterval` (an agent that asks again and again).
public struct AssistantWaitWatch: Equatable, Sendable {
    /// A pane that waits again within this is not announced again.
    public static let repeatInterval: TimeInterval = 60

    private var last: [String: AgentActivity] = [:]
    private var announced: [String: Date] = [:]

    public init() {}

    /// The panes' states now (every pane with a terminal; others are forgotten). Returns the panes that started
    /// waiting since the last call, in the order given. `skip`: panes reported elsewhere (the follow-through on a task
    /// it gave): taken in, never returned, and their once-a-minute window not started.
    public mutating func update(_ states: [(paneID: String, activity: AgentActivity)], skip: Set<String> = [],
                                now: Date) -> [String] {
        var next: [String: AgentActivity] = [:]
        var started: [String] = []
        for (paneID, activity) in states {
            next[paneID] = activity
            guard activity == .needsInput, let previous = last[paneID], previous != .needsInput,
                  !skip.contains(paneID) else { continue }
            if let at = announced[paneID], now.timeIntervalSince(at) < Self.repeatInterval { continue }
            announced[paneID] = now
            started.append(paneID)
        }
        last = next
        announced = announced.filter { next[$0.key] != nil && now.timeIntervalSince($0.value) < Self.repeatInterval }
        return started
    }

    /// Forgets every pane: the next update only takes the states in (the setting was turned off, the assistant stopped).
    public mutating func reset() {
        last = [:]
        announced = [:]
    }
}
