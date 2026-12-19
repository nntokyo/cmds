import Foundation

/// The console's Timeline (#1118): the agents' turns over a span of time, one lane per pane with its turns as bars, so
/// who worked when (and how long, at what cost) shows at a glance. Built from the turn log (`AgentTurnLog`) and the
/// turns under way (`AgentTurnTracker.openTurns`).
public struct AgentTimeline: Equatable, Sendable {
    public struct Bar: Equatable, Sendable, Identifiable {
        public var turn: AgentTurn
        /// Under way: the agent still works on it (its end is now).
        public var working: Bool
        /// Where it starts and ends across the span, from 0 to 1 (cut at the span's edges).
        public var start: Double
        public var end: Double

        public var id: UUID { turn.id }
    }

    public struct Lane: Equatable, Sendable, Identifiable {
        /// The pane's id (turns of one pane in one run of cmds).
        public var id: String
        /// The workspace and pane as the latest turn names them.
        public var workspace: String?
        public var pane: String
        public var agent: AgentKind
        /// In time order.
        public var bars: [Bar]
        /// Time in turns within the span.
        public var busy: TimeInterval
        /// Of the turns whose cost is known; nil when none is.
        public var cost: Double?
        /// The end of its latest turn (now while one is under way).
        public var last: Date
        public var working: Bool { bars.contains { $0.working } }
    }

    public var from: Date
    public var to: Date
    /// The most recently active first.
    public var lanes: [Lane]

    public var turns: Int { lanes.reduce(0) { $0 + $1.bars.count } }
    public var busy: TimeInterval { lanes.reduce(0) { $0 + $1.busy } }
    public var cost: Double? {
        let known = lanes.compactMap(\.cost)
        return known.isEmpty ? nil : known.reduce(0, +)
    }

    /// The turns that overlap `from`...`to` (`logged` and `open`: a pane's turn is in one of them, never both), one
    /// lane per pane.
    public init(logged: [AgentTurn], open: [(turn: AgentTurn, working: Bool)], from: Date, to: Date) {
        self.from = from
        self.to = to
        let span = max(to.timeIntervalSince(from), 1)
        func position(_ date: Date) -> Double { min(max(date.timeIntervalSince(from) / span, 0), 1) }
        let all = logged.map { (turn: $0, working: false) } + open
        let within = all.filter { $0.turn.endedAt >= from && $0.turn.startedAt <= to }
        var lanes: [String: Lane] = [:]
        for item in within.sorted(by: { $0.turn.startedAt < $1.turn.startedAt }) {
            let turn = item.turn
            let start = max(turn.startedAt, from), end = min(max(turn.endedAt, turn.startedAt), to)
            let bar = Bar(turn: turn, working: item.working, start: position(start), end: position(end))
            var lane = lanes[turn.paneID] ?? Lane(id: turn.paneID, workspace: turn.workspace, pane: turn.pane, agent: turn.agent,
                                                  bars: [], busy: 0, cost: nil, last: turn.endedAt)
            lane.bars.append(bar)
            lane.busy += max(0, end.timeIntervalSince(start))
            if let cost = turn.costUSD { lane.cost = (lane.cost ?? 0) + cost }
            if turn.endedAt >= lane.last {
                lane.last = turn.endedAt
                lane.workspace = turn.workspace
                lane.pane = turn.pane
                lane.agent = turn.agent
            }
            lanes[turn.paneID] = lane
        }
        self.lanes = lanes.values.sorted { $0.last != $1.last ? $0.last > $1.last : $0.id < $1.id }
    }

    /// The times to label the span with: its start, `count - 2` evenly between, and its end.
    public func ticks(_ count: Int = 3) -> [(position: Double, date: Date)] {
        guard count >= 2 else { return [(0, from)] }
        let span = to.timeIntervalSince(from)
        return (0..<count).map { index in
            let position = Double(index) / Double(count - 1)
            return (position, from.addingTimeInterval(span * position))
        }
    }
}

extension AgentTimeline {
    /// The lanes put together by `key` (their workspace): the groups in the order of their most recently active lane,
    /// each group's lanes in the timeline's order (most recently active first).
    public func grouped<Key: Hashable>(by key: (Lane) -> Key) -> [(key: Key, lanes: [Lane])] {
        var order: [Key] = []
        var groups: [Key: [Lane]] = [:]
        for lane in lanes {
            let group = key(lane)
            if groups[group] == nil { order.append(group) }
            groups[group, default: []].append(lane)
        }
        return order.map { (key: $0, lanes: groups[$0] ?? []) }
    }
}

extension AgentTurnTracker {
    /// The turns under way, not logged yet (#1118, the console's Timeline): each ended at its finish (`Stop`), or at
    /// `now` while the agent still works on it (`working`).
    public func openTurns(at now: Date) -> [(turn: AgentTurn, working: Bool)] {
        openRecords.map { record in
            var turn = record.turn
            turn.endedAt = record.finishedAt ?? max(now, turn.startedAt)
            return (turn, record.finishedAt == nil)
        }
    }
}
