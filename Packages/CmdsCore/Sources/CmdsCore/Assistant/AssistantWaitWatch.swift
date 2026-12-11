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

    /// A turn is over when its agent has been idle this long (a moment of idle between steps is no end).
    public static let settle: TimeInterval = 5

    private var last: [String: AgentActivity] = [:]
    /// Since when each pane's agent works (this stretch), and how long it worked in the current turn before (the time
    /// it waits for the user is not counted).
    private var busySince: [String: Date] = [:]
    private var worked: [String: TimeInterval] = [:]
    /// Panes first seen working: their turn's start is unknown, so it is not announced.
    private var untracked: Set<String> = []
    /// Panes idle since then, announced as finished once that lasted `settle` (working again: the same turn goes on).
    private var idleSince: [String: Date] = [:]
    private var announcedWaiting: [String: Date] = [:]
    private var announcedFinished: [String: Date] = [:]

    public init() {}

    /// A turn may be over soon: `changes` should be called again in a moment, without a change of state.
    public var isSettling: Bool { !idleSince.isEmpty }

    /// The panes' states now (every pane with a terminal; others are forgotten). Returns the panes that started
    /// waiting since the last call, in the order given. `skip`: panes reported elsewhere (the follow-through on a task
    /// it gave): taken in, never returned, and their once-a-minute window not started.
    public mutating func update(_ states: [(paneID: String, activity: AgentActivity)], skip: Set<String> = [],
                                now: Date) -> [String] {
        changes(states, skip: skip, now: now).waiting
    }

    /// As `update`, with the panes whose agent finished a turn of at least `minimumWork` working and has stayed idle
    /// for `settle` since.
    public mutating func changes(_ states: [(paneID: String, activity: AgentActivity)], skip: Set<String> = [],
                                 now: Date) -> Changes {
        var next: [String: AgentActivity] = [:]
        var changes = Changes()
        for (paneID, activity) in states {
            next[paneID] = activity
            let previous = last[paneID]
            switch activity {
            case .busy:
                if previous == nil { untracked.insert(paneID) }
                idleSince[paneID] = nil
                if busySince[paneID] == nil, !untracked.contains(paneID) { busySince[paneID] = now }
            case .needsInput, .idle, .none:
                if let since = busySince.removeValue(forKey: paneID) { worked[paneID, default: 0] += now.timeIntervalSince(since) }
                if activity == .needsInput {
                    idleSince[paneID] = nil
                } else if activity == .none {
                    endTurn(paneID)
                } else if previous != nil, previous != .idle || idleSince[paneID] != nil {
                    if idleSince[paneID] == nil { idleSince[paneID] = now }
                    if let since = idleSince[paneID], now.timeIntervalSince(since) >= Self.settle {
                        if !untracked.contains(paneID), worked[paneID, default: 0] >= Self.minimumWork, !skip.contains(paneID),
                           !Self.recently(announcedFinished[paneID], now) {
                            announcedFinished[paneID] = now
                            changes.finished.append(paneID)
                        }
                        endTurn(paneID)
                    }
                }
            }
            guard activity == .needsInput, let previous, previous != .needsInput, !skip.contains(paneID),
                  !Self.recently(announcedWaiting[paneID], now) else { continue }
            announcedWaiting[paneID] = now
            changes.waiting.append(paneID)
        }
        last = next
        busySince = busySince.filter { next[$0.key] != nil }
        worked = worked.filter { next[$0.key] != nil }
        idleSince = idleSince.filter { next[$0.key] != nil }
        untracked = untracked.filter { next[$0] != nil }
        announcedWaiting = announcedWaiting.filter { next[$0.key] != nil && !Self.expired($0.value, now) }
        announcedFinished = announcedFinished.filter { next[$0.key] != nil && !Self.expired($0.value, now) }
        return changes
    }

    /// The turn is over (announced or not): the next one is counted from its start.
    private mutating func endTurn(_ paneID: String) {
        busySince[paneID] = nil
        worked[paneID] = nil
        idleSince[paneID] = nil
        untracked.remove(paneID)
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
        worked = [:]
        untracked = []
        idleSince = [:]
        announcedWaiting = [:]
        announcedFinished = [:]
    }
}
