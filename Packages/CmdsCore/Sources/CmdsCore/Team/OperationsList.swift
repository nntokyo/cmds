import Foundation

/// The rows of the operations view (#1482, #1488; docs/design/detailed-design.html, section 11): what is under way and
/// what has stopped, from what cmds knows already. Pure: the app gives it one reading of the team board, the queue and
/// the schedules, and turns the cases into texts.
public struct OperationsList: Equatable, Sendable {
    /// Settings › Agents › Operations mode: off at first.
    public static let enabledKey = "operations.enabled"
    /// The two “go on” settings were shown when the mode was first turned on.
    public static let introShownKey = "operations.introShown"
    /// A row's pane text (an instruction's first line) is at most this long.
    public static let detailLimit = 200

    /// What a stopped agent needs.
    public enum Need: Equatable, Sendable {
        /// The agent repeats the request itself.
        case stillTrying
        /// “Carry on after API and network errors” will answer, or its line waits already.
        case cmdsGoesOn
        /// A person tells it to go on.
        case goOn
        case signIn
        /// Its account is at a limit: until when, if the agent reports it, or the account it is moved to.
        case limit(resetsAt: Date?)

        /// Somebody has to do something; the others go on by themselves.
        public var needsPerson: Bool { self == .goOn || self == .signIn }
    }

    public enum Status: Equatable, Sendable {
        case working, background
        /// An account switch moves the session.
        case switching(to: String?)
        /// An instruction waits for the pane: why (nil: it is being typed), and how many more wait behind it.
        case waiting(PaneQueueHold?, behind: Int)
        case scheduleRuns
        case stopped(TurnError.Kind, Need)
    }

    public struct Row: Equatable, Sendable, Identifiable {
        public var id: String
        /// The pane a click goes to; nil when it is not open.
        public var pane: String?
        /// The agent, or the schedule's name.
        public var title: String
        public var workspace: String?
        public var status: Status
        public var since: Date?
        /// The state was there when it was first looked at: it lasts at least since then.
        public var sinceAtLeast: Bool
        public var detail: String?

        public init(id: String, pane: String?, title: String, workspace: String? = nil, status: Status, since: Date? = nil,
                    sinceAtLeast: Bool = false, detail: String? = nil) {
            self.id = id
            self.pane = pane
            self.title = title
            self.workspace = workspace
            self.status = status
            self.since = since
            self.sinceAtLeast = sinceAtLeast
            self.detail = detail
        }
    }

    /// A member of the board with what only the app knows about its pane.
    public struct Agent: Sendable {
        public var member: TeamMember
        /// Its turn is not over: an error on screen is one it is still trying to get past (#1481).
        public var busy: Bool
        /// `Recovery.willAnswer`, or its line waits in the queue.
        public var recovers: Bool

        public init(_ member: TeamMember, busy: Bool, recovers: Bool) {
            self.member = member
            self.busy = busy
            self.recovers = recovers
        }
    }

    public struct Instruction: Sendable {
        public var id: String
        /// Kept apart for a pane that is not open any more (`pane` nil).
        public var paneTag: String
        public var pane: String?
        public var workspace: String?
        public var text: String
        public var createdAt: Date
        public var hold: PaneQueueHold?

        public init(id: String, paneTag: String, pane: String?, workspace: String?, text: String, createdAt: Date, hold: PaneQueueHold?) {
            self.id = id
            self.paneTag = paneTag
            self.pane = pane
            self.workspace = workspace
            self.text = text
            self.createdAt = createdAt
            self.hold = hold
        }
    }

    public struct ScheduleRunning: Sendable {
        public var id: String
        public var name: String
        public var pane: String?
        public var startedAt: Date

        public init(id: String, name: String, pane: String?, startedAt: Date) {
            self.id = id
            self.name = name
            self.pane = pane
            self.startedAt = startedAt
        }
    }

    public var underWay: [Row]
    public var stopped: [Row]

    public static let empty = OperationsList(underWay: [], stopped: [])

    public init(underWay: [Row], stopped: [Row]) {
        self.underWay = underWay
        self.stopped = stopped
    }

    /// `readingSince`: when the view began to look. The board knows how long a state lasts only while it is read, so a
    /// state that was there at the first look may be older, and what the board knows of it from before may be wrong: only the
    /// time from the first look on is sure. `instructions` are in the order of the queue.
    public init(agents: [Agent], instructions: [Instruction], schedules: [ScheduleRunning], readingSince: Date) {
        var work: [Row] = [], stopped: [Row] = []
        for agent in agents where agent.member.kind.isAgent {
            let member = agent.member
            func row(_ status: Status, detail: String? = nil) -> Row {
                Row(id: "agent:\(member.pane)", pane: member.pane, title: member.agent ?? member.kind.rawValue,
                    workspace: member.workspaceTitle, status: status, since: max(member.since, readingSince),
                    sinceAtLeast: member.since <= readingSince, detail: detail)
            }
            switch member.state {
            case .working: work.append(row(.working))
            case .background: work.append(row(.background))
            case .switching: work.append(row(.switching(to: member.switchingTo)))
            case .error:
                // A failed command is no agent's error.
                guard let error = member.error, error.kind != .exit else { continue }
                stopped.append(row(.stopped(error.kind, Self.need(error.kind, agent: agent)), detail: error.line.map(Self.cut)))
            // Waits for a person (the part “To decide”), for work, or was ended.
            case .asks, .idle, .stopped: continue
            }
        }
        let runs = schedules.map {
            Row(id: "schedule:\($0.id)", pane: $0.pane, title: $0.name, status: .scheduleRuns, since: $0.startedAt)
        }
        // One row for each pane: the instruction that goes in next says why it waits.
        var heads: [String] = [], waiting: [String: [Instruction]] = [:]
        for item in instructions {
            if waiting[item.paneTag] == nil { heads.append(item.paneTag) }
            waiting[item.paneTag, default: []].append(item)
        }
        let queue = heads.compactMap { tag -> Row? in
            guard let items = waiting[tag], let head = items.first else { return nil }
            let agent = agents.first { $0.member.pane == head.pane }?.member
            return Row(id: "queue:\(tag)", pane: head.pane, title: agent?.agent ?? "", workspace: head.workspace,
                       status: .waiting(head.hold, behind: items.count - 1), since: head.createdAt, detail: Self.cut(head.text))
        }
        underWay = Self.oldestFirst(work) + Self.oldestFirst(runs) + Self.oldestFirst(queue)
        let sorted = Self.oldestFirst(stopped)
        self.stopped = sorted.filter(\.needsPerson) + sorted.filter { !$0.needsPerson }
    }

    private static func need(_ kind: TurnError.Kind, agent: Agent) -> Need {
        if agent.busy { return .stillTrying }
        switch kind {
        case .login: return .signIn
        case .limit:
            // The window that is used up; of several, the last one to open again.
            return .limit(resetsAt: agent.member.limits?.filter { $0.usedPercent >= 100 }.compactMap(\.resetsAt).max())
        case .api, .network, .exit: return agent.recovers ? .cmdsGoesOn : .goOn
        }
    }

    private static func oldestFirst(_ rows: [Row]) -> [Row] {
        rows.sorted { ($0.since ?? .distantPast, $0.id) < ($1.since ?? .distantPast, $1.id) }
    }

    /// The first line that says something, without control characters.
    private static func cut(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        let plain = String(String.UnicodeScalarView(line.unicodeScalars.map { scalar in
            [.control, .format].contains(scalar.properties.generalCategory) && scalar.value != 0x200D ? " " : scalar
        }))
        return plain.count > detailLimit ? plain.prefix(detailLimit - 1) + "…" : plain
    }
}

extension OperationsList.Row {
    public var needsPerson: Bool {
        if case .stopped(_, let need) = status { return need.needsPerson }
        return false
    }
}
