import Foundation

/// Announcing every agent that starts waiting for the user (#605) or finishes its turn (#610), #243 P2, each opt-in.
/// Fed with all panes' agent states as the app already tracks them (hooks, title); nothing reads the screen. A pane is
/// announced when it turns to waiting (or from working to idle), not for a state it was in when first seen (turning a
/// setting on, launching), and at most once per `repeatInterval` for each kind (an agent that asks again and again).
public struct AssistantWaitWatch: Equatable, Sendable {
    /// A pane that waits again (or finishes again) within this is not announced again.
    public static let repeatInterval: TimeInterval = 60
    /// A turn shorter than this is not announced as finished (a quick answer needs no report).
    public static let minimumWork: TimeInterval = 30

    /// What changed since the last update.
    public struct Changes: Equatable, Sendable {
        /// Panes that started waiting for the user.
        public var waiting: [String] = []
        /// Panes whose agent finished a turn of at least `minimumWork`.
        public var finished: [String] = []
        public init(waiting: [String] = [], finished: [String] = []) {
            self.waiting = waiting
            self.finished = finished
        }
    }

    private var last: [String: AgentActivity] = [:]
    /// When each pane's agent started working (the current turn).
    private var busySince: [String: Date] = [:]
    private var announcedWaiting: [String: Date] = [:]
    private var announcedFinished: [String: Date] = [:]

    public init() {}

    /// The panes' states now (every pane with a terminal; others are forgotten). Returns the panes that started
    /// waiting since the last call, in the order given. `skip`: panes reported elsewhere (the follow-through on a task
    /// it gave): taken in, never returned, and their once-a-minute window not started.
    public mutating func update(_ states: [(paneID: String, activity: AgentActivity)], skip: Set<String> = [],
                                now: Date) -> [String] {
        changes(states, skip: skip, now: now).waiting
    }

    /// As `update`, with the panes that finished a turn too.
    public mutating func changes(_ states: [(paneID: String, activity: AgentActivity)], skip: Set<String> = [],
                                 now: Date) -> Changes {
        var next: [String: AgentActivity] = [:]
        var changes = Changes()
        for (paneID, activity) in states {
            next[paneID] = activity
            let previous = last[paneID]
            if activity == .busy {
                // From the start of the turn (working again after a wait for the user is the same turn).
                if previous != nil, busySince[paneID] == nil { busySince[paneID] = now }
            } else if activity != .needsInput {
                // A wait for the user is part of the turn; idle or gone ends it.
                defer { busySince[paneID] = nil }
                if activity == .idle, previous == .busy || previous == .needsInput, let since = busySince[paneID],
                   now.timeIntervalSince(since) >= Self.minimumWork, !skip.contains(paneID),
                   !Self.recently(announcedFinished[paneID], now) {
                    announcedFinished[paneID] = now
                    changes.finished.append(paneID)
                }
            }
            guard activity == .needsInput, let previous, previous != .needsInput, !skip.contains(paneID),
                  !Self.recently(announcedWaiting[paneID], now) else { continue }
            announcedWaiting[paneID] = now
            changes.waiting.append(paneID)
        }
        last = next
        busySince = busySince.filter { next[$0.key] != nil }
        announcedWaiting = announcedWaiting.filter { next[$0.key] != nil && !Self.expired($0.value, now) }
        announcedFinished = announcedFinished.filter { next[$0.key] != nil && !Self.expired($0.value, now) }
        return changes
    }

    private static func recently(_ date: Date?, _ now: Date) -> Bool {
        date.map { now.timeIntervalSince($0) < repeatInterval } ?? false
    }

    private static func expired(_ date: Date, _ now: Date) -> Bool { now.timeIntervalSince(date) >= repeatInterval }

    /// Forgets every pane: the next update only takes the states in (the settings were turned off, the assistant
    /// stopped).
    public mutating func reset() {
        last = [:]
        busySince = [:]
        announcedWaiting = [:]
        announcedFinished = [:]
    }
}
