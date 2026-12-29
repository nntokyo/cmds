import Foundation

/// What the menu bar item shows (#95): the workspaces where an agent ran, each with one state, in menu order, and how
/// many need the user and how many work (the status bar badges).
public struct MenuBarSummary: Equatable, Sendable {
    /// A workspace's state in the menu bar, in menu order.
    public enum State: Int, Comparable, Sendable, CaseIterable {
        /// Orange: an agent asks, and does not go on without an answer.
        case needsUser
        /// Something failed, not seen yet (#1364).
        case failed
        case working
        case done
        /// A bell or a program's notice, not seen yet (#1364).
        case notice
        case idle
        case stopped

        public static func < (lhs: State, rhs: State) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// One workspace as the menu bar sees it.
    public struct Entry: Equatable, Sendable {
        public var id: String
        /// nil: no agent ran here in this run (not listed).
        public var state: State?

        /// `needsUser` wins over what the agent is doing (`activity`, the sidebar badge).
        public init(id: String, needsUser: Bool, activity: State?) {
            self.id = id
            state = needsUser ? .needsUser : activity
        }

        /// As the sidebar shows it (#1364).
        public init(id: String, mark: StateMark?) {
            self.id = id
            state = switch mark {
            case .question: .needsUser
            case .failure: .failed
            case .finished: .done
            case .notice: .notice
            case .working: .working
            case .idle: .idle
            case .stopped: .stopped
            case nil: nil
            }
        }
    }

    /// Workspaces with an agent, those that need the user first, then what failed, working, done, notices, idle, stopped; sidebar order
    /// within each.
    public let entries: [Entry]

    public init(_ entries: [Entry]) {
        self.entries = entries.enumerated()
            .compactMap { index, entry in entry.state.map { (index, $0, entry) } }
            .sorted { ($0.1, $0.0) < ($1.1, $1.0) }
            .map(\.2)
    }

    /// A run of the menu's list (#543): a workspace group's entries under its name, or (nil) those without a group.
    public struct Section: Equatable, Sendable {
        public var group: String?
        public var entries: [Entry]
    }

    /// The entries by workspace group: a section per group that has one, the most urgent first (the state of its
    /// first entry, then the sidebar's group order), entries in `entries`' order inside each. Workspaces without a
    /// group make one section (nil) placed the same way. No group at all: one section, as `entries`.
    /// `groups`: the sidebar's groups in order with their members (`WorkspaceGrouping.groups`).
    public func sections(groups: [(name: String, members: [String])]) -> [Section] {
        var groupOf: [String: String] = [:]
        var rank: [String: Int] = [:]
        for (index, group) in groups.enumerated() {
            rank[group.name] = index
            for id in group.members { groupOf[id] = group.name }
        }
        guard entries.contains(where: { groupOf[$0.id] != nil }) else { return entries.isEmpty ? [] : [Section(group: nil, entries: entries)] }
        var sections: [Section] = []
        for entry in entries {
            let group = groupOf[entry.id]
            if let index = sections.firstIndex(where: { $0.group == group }) {
                sections[index].entries.append(entry)
            } else {
                sections.append(Section(group: group, entries: [entry]))
            }
        }
        // `entries` is sorted by state, so a section's first entry is its most urgent; ties: sidebar order (no group last).
        return sections.enumerated().sorted { a, b in
            let stateA = a.element.entries[0].state ?? .stopped, stateB = b.element.entries[0].state ?? .stopped
            if stateA != stateB { return stateA < stateB }
            let rankA = a.element.group.flatMap { rank[$0] } ?? Int.max, rankB = b.element.group.flatMap { rank[$0] } ?? Int.max
            return rankA != rankB ? rankA < rankB : a.offset < b.offset
        }.map(\.element)
    }

    public var needingUserCount: Int { entries.count { $0.state == .needsUser } }
    public var workingCount: Int { entries.count { $0.state == .working } }
}
