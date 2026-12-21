import Foundation

/// The workspaces closed most recently in this run of cmds (#1118), newest first, each with what opens it again
/// (`State`: its layout, folders and agent sessions as a session file keeps them). File › Reopen Closed Workspace and
/// the dashboard's Workspaces section open one again.
public struct ClosedWorkspaces<State> {
    public struct Entry {
        /// Counts from 1 in this run of cmds; never given twice.
        public let id: Int
        /// The id the workspace had (gone with it: a workspace opened again gets a new one).
        public let workspaceID: String
        public let title: String
        /// Where it worked: its folder's name, or an SSH host.
        public let place: String?
        public let group: String?
        public let panes: Int
        public let agents: Int
        public let at: Date
        public let state: State
    }

    /// The most recent closings kept.
    public static var capacity: Int { 10 }

    /// Newest first.
    public private(set) var entries: [Entry] = []
    private var lastID = 0

    public init() {}

    /// Keeps a closing; the oldest goes past `capacity`. Its id.
    @discardableResult
    public mutating func record(workspaceID: String, title: String, place: String?, group: String?, panes: Int,
                                agents: Int, at: Date = Date(), state: State) -> Int {
        lastID += 1
        entries.insert(Entry(id: lastID, workspaceID: workspaceID, title: title, place: place, group: group, panes: panes,
                             agents: agents, at: at, state: state), at: 0)
        if entries.count > Self.capacity { entries.removeLast(entries.count - Self.capacity) }
        return lastID
    }

    /// Takes the closing `id` out of the list (nil: the newest), to open it again; nil when there is none.
    public mutating func take(_ id: Int? = nil) -> Entry? {
        guard let index = id.map({ id in entries.firstIndex { $0.id == id } }) ?? (entries.isEmpty ? nil : 0) else {
            return nil
        }
        return entries.remove(at: index)
    }

    /// Drops the closing of `workspaceID` (its folder went with it: a worktree removed on closing).
    public mutating func forget(workspaceID: String) {
        entries.removeAll { $0.workspaceID == workspaceID }
    }

    /// Drops the closings `matching` says (their folder is gone).
    public mutating func forget(where matching: (Entry) -> Bool) {
        entries.removeAll(where: matching)
    }

    /// Keeps `entry` again as it was (a closing taken out while its folder was removed, when the removal failed).
    public mutating func restore(_ entry: Entry) {
        guard !entries.contains(where: { $0.id == entry.id }) else { return }
        entries.insert(entry, at: entries.firstIndex { $0.id < entry.id } ?? entries.endIndex)
        if entries.count > Self.capacity { entries.removeLast(entries.count - Self.capacity) }
    }
}

extension ClosedWorkspaces: Sendable where State: Sendable {}
extension ClosedWorkspaces.Entry: Sendable where State: Sendable {}
