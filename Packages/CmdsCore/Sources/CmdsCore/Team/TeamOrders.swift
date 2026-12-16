import Foundation

/// Instructions a manager hands out with `cmds team send` (#846, phase 2 of #838): a kept instruction (`PaneQueue`, which
/// decides when it may be typed) plus a record of who sent what to whom, when it went in, and a check time. At the check
/// time the sender is told how the pane stands, in a line with no pane text (docs/internals/orchestration.md).
public struct TeamOrder: Codable, Equatable, Sendable, Identifiable {
    public enum Outcome: String, Codable, Sendable {
        /// Kept; not typed yet.
        case waiting
        /// Typed, and the agent was seen starting on it.
        case delivered
        /// Typed with Return; the agent was not seen starting.
        case unconfirmed
        /// Taken out of the queue before it was typed.
        case cancelled
        /// Pasted, but the agent left before Return.
        case failed
    }

    /// The kept instruction's id (`PaneQueue.Item.id`).
    public var id: String
    /// The sending pane's id when sent (for display) and its tag, which finds it after a restart: told at the check time.
    public var from: String?
    public var fromTag: String?
    /// The target pane's tag, and its id when sent (for display).
    public var toTag: String
    public var toPane: String
    /// The workspace's title when sent: for `cmds team orders` only. It can come from a folder name the pane chose, so
    /// it never goes into a check line typed into an agent.
    public var toWorkspace: String
    /// The first line of the text, at most `summaryLimit` characters (the sender's own words).
    public var summary: String
    public var queuedAt: Date
    public var typedAt: Date?
    public var outcome: Outcome
    /// When to tell the sender how the pane stands; nil: no check.
    public var checkAt: Date?
    /// When it was checked, what the check found, and whether the sender was told (only while an agent ran there).
    public var checkedAt: Date?
    public var checkNote: String?
    public var told: Bool?

    public static let summaryLimit = 100

    /// A check time not yet reached.
    public var checkOpen: Bool { checkAt != nil && checkedAt == nil }

    public init(id: String, from: String?, fromTag: String? = nil, toTag: String, toPane: String, toWorkspace: String, text: String,
                queuedAt: Date, checkAt: Date?) {
        self.id = id
        self.from = from
        self.fromTag = fromTag
        self.toTag = toTag
        self.toPane = toPane
        self.toWorkspace = toWorkspace
        let first = text.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init) ?? ""
        self.summary = TeamBoard.cut(first.trimmingCharacters(in: .whitespaces))
        self.queuedAt = queuedAt
        self.outcome = .waiting
        self.checkAt = checkAt
    }

}

public struct TeamOrderBook: Codable, Sendable {
    public static let fileName = "team-orders.json"
    /// Orders kept, newest last.
    public static let capacity = 200
    /// `--check` minutes.
    public static let checkRange = 1...24 * 60

    public private(set) var orders: [TeamOrder] = []

    public init() {}

    public static func url(supportDirectory: URL = CmdsEnv.supportDirectoryURL()) -> URL {
        supportDirectory.appendingPathComponent(fileName)
    }

    /// Over capacity, the oldest closed orders go first; an open check is dropped only when all 200 are open.
    public mutating func add(_ order: TeamOrder) {
        orders.append(order)
        while orders.count > Self.capacity {
            let index = orders.firstIndex { !$0.checkOpen } ?? 0
            orders.remove(at: index)
        }
    }

    /// The kept instruction `id` left the queue. `typedAt`: when Return was pressed (else `at`).
    public mutating func ended(id: String, _ outcome: PaneQueue.Outcome, at: Date, typedAt: Date? = nil) {
        guard let index = orders.firstIndex(where: { $0.id == id }) else { return }
        switch outcome {
        case .delivered: orders[index].outcome = .delivered
        case .unconfirmed: orders[index].outcome = .unconfirmed
        case .cancelled: orders[index].outcome = .cancelled
        case .failed: orders[index].outcome = .failed
        }
        if outcome == .delivered || outcome == .unconfirmed { orders[index].typedAt = typedAt ?? at }
    }

    /// Orders whose check time has come, however they ended: one still waiting, taken out or not finished is checked
    /// too, so the sender learns it.
    public func due(at now: Date) -> [TeamOrder] {
        orders.filter { $0.checkOpen && ($0.checkAt ?? .distantFuture) <= now }
    }

    public mutating func checked(id: String, note: String, told: Bool, at now: Date) {
        guard let index = orders.firstIndex(where: { $0.id == id }) else { return }
        orders[index].checkedAt = now
        orders[index].checkNote = note
        orders[index].told = told
    }

    public var hasOpenChecks: Bool { orders.contains(where: \.checkOpen) }

    /// Did the pane work after the order went in? From the board's history (`TeamTracker`): a `working` or `background`
    /// state that began at or after `typedAt`, or was the state then (it started before the board saw it). The queue
    /// types only into a free agent, so work from then on is work on it (or on what it led to).
    public static func worked(history: [TeamTracker.Change], since typedAt: Date) -> Bool {
        // A switch quits Claude Code only once it is idle, and the queue types nothing during one: a switch after the
        // order went in follows the turn the order started (#858).
        let busy: Set<MemberState> = [.working, .background, .switching]
        if history.contains(where: { $0.at >= typedAt && busy.contains($0.state) }) { return true }
        return history.last { $0.at < typedAt }.map { busy.contains($0.state) } ?? false
    }

    /// The line the sender gets at the check time: ids, states and minutes, never pane text (not even the workspace's
    /// title, which can be a folder name the pane chose).
    public static func checkLine(_ order: TeamOrder, member: TeamMember?, worked: Bool, now: Date) -> String {
        let to = member?.pane ?? order.toPane
        let minutes = Int(now.timeIntervalSince(order.queuedAt) / 60)
        let what: String
        switch order.outcome {
        case .waiting:
            what = member == nil ? "was not typed: the pane closed first" : "has not gone in yet: the pane was not free to take it"
        case .delivered, .unconfirmed:
            what = worked ? "went in and the pane worked on it" : "went in, but the pane has not been seen working since"
        case .cancelled:
            what = "was taken out of the queue before it was typed"
        case .failed:
            what = "was pasted, but the agent left before Return"
        }
        let state = member.map { "; it is \($0.stateLabel) now" } ?? "; the pane is closed now"
        return "[cmds team] Check of your instruction \(order.id) to \(to), sent \(minutes) min ago: it \(what)\(state)."
    }

    public static func load(from url: URL) -> StoredFile.LoadResult<TeamOrderBook> {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return StoredFile.load(TeamOrderBook.self, from: url, decoder: decoder)
    }

    public func save(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(self).write(to: url, options: [.atomic])
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
