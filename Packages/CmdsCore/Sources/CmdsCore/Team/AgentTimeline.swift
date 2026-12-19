import Foundation

/// The console's Timeline (#1118): the agents' turns over a span of time, one lane per pane with its turns as bars, so
/// who worked when (and how long, at what cost) shows at a glance. Built from the turn log (`AgentTurnLog`) and the
/// turns under way (`AgentTurnTracker.openTurns`).
public struct AgentTimeline: Equatable, Sendable {
    public struct Bar: Equatable, Sendable, Identifiable {
        public var turn: AgentTurn
        /// Under way: its pane's agent still works on it (its end is now).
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
            // One under way is drawn to the span's end (now), whatever time it counts to so far.
            let bar = Bar(turn: turn, working: item.working, start: position(start),
                          end: item.working ? 1 : position(end))
            var lane = lanes[turn.paneID] ?? Lane(id: turn.paneID, workspace: turn.workspace, pane: turn.pane, bars: [],
                                                  busy: 0, cost: nil, last: turn.endedAt)
            lane.bars.append(bar)
            lane.busy += max(0, end.timeIntervalSince(start))
            if let cost = turn.costUSD { lane.cost = (lane.cost ?? 0) + cost }
            if turn.endedAt >= lane.last {
                lane.last = turn.endedAt
                lane.workspace = turn.workspace
                lane.pane = turn.pane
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

extension AgentTimeline {
    /// An open pane, as the turns name theirs (`reassigned`).
    public struct OpenPane: Equatable, Sendable {
        public var id: String
        /// Its workspace's title as kept (`AgentTurn.workspace`), not as shown.
        public var workspace: String?
        /// Its title as it is now (with an agent's status glyph, if any).
        public var pane: String
        /// The agent known to run (or to have run) there; nil: none known yet (a reopened pane before its agent
        /// starts).
        public var agent: AgentKind?
        /// The agent sessions known to it: the one reporting now, the one saved or offered for resuming, the
        /// conversation it resumed.
        public var sessions: Set<String>

        public init(id: String, workspace: String?, pane: String, agent: AgentKind?, sessions: Set<String> = []) {
            self.id = id
            self.workspace = workspace
            self.pane = pane
            self.agent = agent
            self.sessions = sessions
        }
    }

    /// `turns` with those of panes no longer open moved to the open pane that took their place (#1118): cmds gives
    /// panes new ids when it starts again or reopens a closed workspace, so a pane's earlier turns would show in a lane
    /// of their own. A closed pane goes to the one open pane that knows one of its turns' sessions (a resumed
    /// conversation; any number of closed panes may go to it). Else, by name: the closed pane's latest turn and the
    /// open pane have the same workspace (one not shared by two open workspaces, `sharedWorkspaces`), the same title
    /// without an agent's status glyph, and the same agent (an open pane with no agent known yet matches any), and
    /// each is the other's only match. Otherwise its turns stay where they are.
    public static func reassigned(_ turns: [AgentTurn], to panes: [OpenPane],
                                  sharedWorkspaces: Set<String> = []) -> [AgentTurn] {
        let open = Set(panes.map(\.id))
        var latest: [String: AgentTurn] = [:]
        var sessions: [String: Set<String>] = [:]
        for turn in turns where !open.contains(turn.paneID) {
            if let session = turn.sessionID { sessions[turn.paneID, default: []].insert(session) }
            if let seen = latest[turn.paneID], seen.endedAt > turn.endedAt { continue }
            latest[turn.paneID] = turn
        }
        func agentFits(_ pane: OpenPane, _ turn: AgentTurn) -> Bool { pane.agent == nil || pane.agent == turn.agent }
        var moved: [String: String] = [:]
        // By session.
        for (paneID, turn) in latest {
            guard let known = sessions[paneID] else { continue }
            let fits = panes.filter { !$0.sessions.isDisjoint(with: known) && agentFits($0, turn) }
            if fits.count == 1 { moved[paneID] = fits[0].id }
        }
        // By name, one to one.
        var candidates: [String: [String]] = [:]
        for (paneID, turn) in latest where moved[paneID] == nil {
            guard let workspace = turn.workspace, !sharedWorkspaces.contains(workspace) else { continue }
            let name = topic(turn.pane)
            candidates[paneID] = panes.filter {
                $0.workspace == workspace && topic($0.pane) == name && agentFits($0, turn)
            }.map(\.id)
        }
        var claims: [String: Int] = [:]
        for ids in candidates.values { for id in ids { claims[id, default: 0] += 1 } }
        for (paneID, ids) in candidates where ids.count == 1 && claims[ids[0]] == 1 { moved[paneID] = ids[0] }
        guard !moved.isEmpty else { return turns }
        return turns.map { turn in
            guard let paneID = moved[turn.paneID] else { return turn }
            var turn = turn
            turn.paneID = paneID
            return turn
        }
    }

    /// A pane's title without the status glyph an agent puts before it ("✳ Fix login" and "⠐ Fix login" are one).
    static func topic(_ title: String) -> String {
        let parsed = AgentTitle.parse(title)
        guard let glyph = parsed.glyphCharacter else { return title.trimmingCharacters(in: .whitespacesAndNewlines) }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.first == glyph ? String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces) : trimmed
    }
}

extension AgentTurnTracker {
    /// The turns under way, not logged yet (#1118, the console's Timeline): each ended at its finish (`Stop`); one not
    /// finished ends at `now` and is `working` while its pane's agent works (`working`: those panes' ids), else at its
    /// last report. Claude Code sends no `Stop` for a turn interrupted with Esc, so a turn left open is not taken as
    /// still under way.
    public func openTurns(at now: Date, working: Set<String>) -> [(turn: AgentTurn, working: Bool)] {
        openRecords.map { record in
            var turn = record.turn
            if let finished = record.finishedAt {
                turn.endedAt = finished
                return (turn, false)
            }
            guard working.contains(turn.paneID) else { return (turn, false) }
            turn.endedAt = max(now, turn.startedAt)
            return (turn, true)
        }
    }
}
