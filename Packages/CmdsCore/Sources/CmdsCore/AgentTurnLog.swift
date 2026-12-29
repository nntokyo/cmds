import Foundation

// Agent turns (docs/guide/ai-agents.md "Turn log", #1096): one entry for each prompt an agent answered in any pane,
// with what it cost, kept after the pane closes so Window › Agent Turns can list and search them across panes.
// Prompts are never kept (`ClaudeHook.forwardedInput` drops them): a turn is named by its pane and time.

/// One prompt and the agent's answer to it.
public struct AgentTurn: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var agent: AgentKind
    public var startedAt: Date
    /// When the agent finished (its `Stop`), or the last report of the turn when no finish was seen.
    public var endedAt: Date
    public var workspace: String?
    public var pane: String
    public var paneID: String
    /// The Claude account the pane runs under; nil for the default one or another agent.
    public var account: String?
    public var model: String?
    public var sessionID: String?
    /// What the turn cost, USD, from the agent's session total; nil when the agent reports no cost.
    public var costUSD: Double?

    public init(id: UUID = UUID(), agent: AgentKind, startedAt: Date, endedAt: Date, workspace: String?, pane: String,
                paneID: String, account: String? = nil, model: String? = nil, sessionID: String? = nil,
                costUSD: Double? = nil) {
        self.id = id
        self.agent = agent
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.workspace = workspace
        self.pane = pane
        self.paneID = paneID
        self.account = account
        self.model = model
        self.sessionID = sessionID
        self.costUSD = costUSD
    }

    public var duration: TimeInterval { max(0, endedAt.timeIntervalSince(startedAt)) }

    /// Case- and diacritic-insensitive match of every word of `query` against the workspace, pane, account, model
    /// and agent.
    public func matches(_ query: String) -> Bool {
        let words = query.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return true }
        let fields = [workspace, pane, account, model, agent.displayName, agent.rawValue].compactMap { $0 }
        return words.allSatisfy { word in
            fields.contains { $0.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }
}

/// The kept turns, newest first. `agent-turns.json` in the support directory: `{"version": 1, "turns": [...]}`.
public struct AgentTurnLog: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public static let capacity = 2000

    public var version: Int
    public private(set) var turns: [AgentTurn]

    public init(turns: [AgentTurn] = []) {
        version = Self.currentVersion
        self.turns = []
        for turn in turns { append(turn) }
    }

    /// Adds `turn` in time order (by start); the oldest beyond `capacity` are dropped.
    public mutating func append(_ turn: AgentTurn) {
        turns.removeAll { $0.id == turn.id }
        let position = turns.firstIndex { $0.startedAt < turn.startedAt } ?? turns.count
        guard position < Self.capacity else { return }
        turns.insert(turn, at: position)
        if turns.count > Self.capacity { turns.removeLast(turns.count - Self.capacity) }
    }

    public mutating func removeAll() { turns.removeAll() }

    public func matching(_ query: String) -> [AgentTurn] { turns.filter { $0.matches(query) } }

    /// The sum of the known costs of `turns`, nil when none is known.
    public static func totalCost(_ turns: [AgentTurn]) -> Double? {
        let costs = turns.compactMap(\.costUSD)
        return costs.isEmpty ? nil : costs.reduce(0, +)
    }

    private enum CodingKeys: String, CodingKey { case version, turns }

    /// A file of a newer version, or without `turns`, is not read (it is moved aside rather than overwritten).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let fileVersion = try c.decode(Int.self, forKey: .version)
        guard fileVersion <= Self.currentVersion else {
            throw DecodingError.dataCorruptedError(forKey: .version, in: c,
                                                   debugDescription: "agent-turns.json version \(fileVersion) is newer")
        }
        self.init(turns: try c.decode([AgentTurn].self, forKey: .turns))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(turns, forKey: .turns)
    }
}

/// When the turn log may be written again (#1279). The file holds up to 2,000 turns and is written whole, so with many
/// agents at work a write after every turn is most of what cmds writes to the disk.
public struct AgentTurnLogSpacing: Equatable, Sendable {
    /// At most one write in this time; about what a crash can lose of the log.
    public static let interval: TimeInterval = 5 * 60
    private var last: Date?

    public init() {}

    /// Whether to write now, noted as done if so. `force`: cmds quits, or the person cleared the list.
    public mutating func take(at now: Date, force: Bool = false) -> Bool {
        // A clock set back must not hold the log until it has caught up.
        if !force, let last, now >= last, now.timeIntervalSince(last) < Self.interval { return false }
        last = now
        return true
    }
}

/// Follows each pane's current turn from the hooks and status-line reports: a turn starts at the prompt
/// (`UserPromptSubmit`), its cost is the session total's growth since then, and it is logged when the next prompt
/// starts, the agent exits, the pane closes, or a while after the agent finished (the status line reports the last
/// cost a moment after `Stop`).
public struct AgentTurnTracker: Sendable {
    /// After the agent finished, later reports still count toward the turn for this long.
    public static let settle: TimeInterval = 60
    /// A session no older than the turn plus this began with the turn.
    static let newSessionSlack: TimeInterval = 10

    public struct Context: Equatable, Sendable {
        public var workspace: String?
        public var pane: String
        public var account: String?

        public init(workspace: String?, pane: String, account: String?) {
            self.workspace = workspace
            self.pane = pane
            self.account = account
        }
    }

    struct Open: Sendable {
        var turn: AgentTurn
        /// The pane's last session total when the prompt was sent, of `turn.sessionID` (nil: none known).
        var baseline: Double?
        /// The total the turn's cost counts from, set by its first report.
        var startCost: Double?
        var lastCost: Double?
        /// A report arrived during the turn: without one the cost is unknown, not 0.
        var reported = false
        var finishedAt: Date?
    }

    private var open: [String: Open] = [:]

    public init() {}

    public var openPaneIDs: [String] { Array(open.keys) }
    /// The turns under way, oldest first (`openTurns(at:working:)`).
    var openRecords: [Open] { open.values.sorted { $0.turn.startedAt < $1.turn.startedAt } }

    /// A prompt was sent in `paneID`. `usage`: the pane's last report of this agent, if any. Returns the pane's
    /// previous turn, now complete.
    public mutating func begin(paneID: String, at now: Date, usage: AgentUsage?, agent: AgentKind,
                               context: Context) -> AgentTurn? {
        let previous = close(paneID: paneID, at: now)
        let usage = usage?.agent == agent ? usage : nil
        let turn = AgentTurn(agent: agent, startedAt: now, endedAt: now, workspace: context.workspace,
                             pane: context.pane, paneID: paneID, account: context.account, model: usage?.model,
                             sessionID: usage?.sessionID)
        open[paneID] = Open(turn: turn, baseline: usage?.costUSD)
        return previous
    }

    /// A status-line report of the pane's agent. Returns a turn it completes: the turn was finished longer than
    /// `settle` ago, or the report is from another session than the turn's earlier reports (the turn ends there).
    public mutating func report(paneID: String, usage: AgentUsage, at now: Date) -> AgentTurn? {
        guard var current = open[paneID], usage.agent == current.turn.agent else { return nil }
        if let finished = current.finishedAt, now.timeIntervalSince(finished) > Self.settle {
            return close(paneID: paneID, at: now)
        }
        if let session = current.turn.sessionID, let reported = usage.sessionID, session != reported {
            // Not yet reported: the prompt went to a new session (`/clear`, a resume) and the pane's last figures
            // were the old one's. Otherwise the session changed during the turn: what it reported so far is all.
            guard !current.reported else { return close(paneID: paneID, at: now) }
            current.turn.sessionID = reported
            current.baseline = nil
        }
        current.turn.sessionID = current.turn.sessionID ?? usage.sessionID
        current.turn.model = usage.model ?? current.turn.model
        if let cost = usage.costUSD {
            if !current.reported {
                current.startCost = current.baseline ?? (Self.beganWithTurn(usage, turnStart: current.turn.startedAt,
                                                                              now: now) ? 0 : cost)
                current.reported = true
            }
            current.lastCost = cost
        }
        if current.finishedAt == nil { current.turn.endedAt = max(current.turn.endedAt, now) }
        open[paneID] = current
        return nil
    }

    /// With no total from before the prompt: whether the session began with this turn (count from 0) or is older,
    /// e.g. cmds started meanwhile (count from this report, so earlier turns are not counted here). The session's
    /// time waiting for the API is at most the turn's for a new session, however long it sat at its first prompt;
    /// without it, the session's age.
    static func beganWithTurn(_ usage: AgentUsage, turnStart: Date, now: Date) -> Bool {
        let elapsed = now.timeIntervalSince(turnStart) + newSessionSlack
        if let api = usage.apiDurationMs { return TimeInterval(api) / 1000 <= elapsed }
        if let age = usage.sessionDurationMs { return TimeInterval(age) / 1000 <= elapsed }
        return false
    }

    /// The agent finished the turn (`Stop`). The turn stays open for the reports that follow (`settle`).
    public mutating func finish(paneID: String, at now: Date) {
        guard var current = open[paneID], current.finishedAt == nil else { return }
        current.finishedAt = now
        current.turn.endedAt = now
        open[paneID] = current
    }

    /// Ends the pane's turn (the agent exited, the pane closed, cmds quits). Returns it.
    @discardableResult
    public mutating func close(paneID: String, at now: Date) -> AgentTurn? {
        guard let current = open.removeValue(forKey: paneID) else { return nil }
        var turn = current.turn
        if current.reported, let last = current.lastCost {
            let start = current.startCost ?? 0
            // A total lower than at the start: the agent restarted its count; what it reports is all this turn's.
            turn.costUSD = last >= start ? last - start : last
        }
        return turn
    }

    /// Turns finished longer than `settle` ago (checked on a timer, so a last turn is logged without a next prompt).
    public mutating func settled(at now: Date) -> [AgentTurn] {
        let done = open.filter { $0.value.finishedAt.map { now.timeIntervalSince($0) > Self.settle } ?? false }.keys
        return done.sorted().compactMap { close(paneID: $0, at: now) }
    }
}

/// Loads and saves `AgentTurnLog` (`agent-turns.json`, mode 0600).
public enum AgentTurnLogStore {
    public static let fileName = "agent-turns.json"

    public static func url(supportDirectory: URL = CmdsEnv.supportDirectoryURL()) -> URL {
        supportDirectory.appendingPathComponent(fileName)
    }

    public struct Loaded {
        public var log: AgentTurnLog
        public var error: Error?
        public var movedAside: URL?
        public var saveBlocked: Bool { error != nil && movedAside == nil }
    }

    public static func load(from url: URL, now: Date = Date()) -> Loaded {
        switch StoredFile.load(AgentTurnLog.self, from: url, now: now) {
        case .missing: return Loaded(log: AgentTurnLog())
        case .loaded(let log): return Loaded(log: log)
        case .unreadable(let error, .success(let moved)): return Loaded(log: AgentTurnLog(), error: error, movedAside: moved)
        case .unreadable(let error, .failure): return Loaded(log: AgentTurnLog(), error: error)
        }
    }

    /// For `SaveQueue`.
    public static func content(_ log: AgentTurnLog, to url: URL) -> SaveQueue.Content {
        SaveQueue.Content(encode: {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            return try encoder.encode(log)
        }, write: { data in
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try PrivateFile.write(data, to: url)
        })
    }
}
