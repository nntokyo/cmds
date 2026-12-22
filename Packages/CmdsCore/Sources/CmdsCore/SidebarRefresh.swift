import Foundation

/// The rows whose workspace changed (#1170): every row (`all`, a change to the list, the order, the selection or a
/// setting) or the rows of the workspaces in `ids`. State changes are collected here and applied once per run-loop
/// turn, and only while the window is seen. Rows not in it are still compared with what they show (a cheap model
/// comparison); only theirs get the costlier work (usage and agent lines, heights).
public struct SidebarDirtyRows: Equatable, Sendable {
    public private(set) var all = false
    public private(set) var ids: Set<String> = []

    public init() {}

    /// Every row.
    public static var everything: SidebarDirtyRows {
        var rows = SidebarDirtyRows()
        rows.note(nil)
        return rows
    }

    /// Nothing to bring up to date.
    public var isEmpty: Bool { !all && ids.isEmpty }

    /// A change to workspace `id` (nil: to the list, its order, the selection; every row).
    public mutating func note(_ id: String?) {
        guard !all else { return }
        if let id { ids.insert(id) } else {
            all = true
            ids = []
        }
    }

    /// Whether `id`'s row is to be brought up to date.
    public func contains(_ id: String) -> Bool { all || ids.contains(id) }

    /// What was collected; empty again after.
    public mutating func take() -> SidebarDirtyRows {
        defer { self = SidebarDirtyRows() }
        return self
    }
}

/// When the collected sidebar changes are applied (#1170): one refresh per run-loop turn however many changes came in
/// it, and none while the window is not seen (covered, minimized, on another Space or off screen): then the rows wait,
/// marked stale, and are brought up to date when it is seen again. A change to which rows there are (a workspace
/// added, closed, moved or grouped) is applied at the end of the turn, seen or not: the tiled view and the API follow
/// the rows.
public struct SidebarRefreshGate: Sendable {
    public private(set) var pending = SidebarDirtyRows()
    /// A refresh is scheduled for the end of this run-loop turn.
    public private(set) var scheduled = false

    public init() {}

    public enum Action: Equatable, Sendable {
        /// Nothing to do.
        case idle
        /// Bring these rows up to date now.
        case apply(SidebarDirtyRows)
        /// Not seen: keep them for when it is.
        case wait
    }

    /// A state change; true when a refresh must be scheduled (the first change since the last one ran).
    public mutating func note(_ workspaceID: String?) -> Bool {
        pending.note(workspaceID)
        guard !scheduled else { return false }
        scheduled = true
        return true
    }

    /// The scheduled refresh runs. `seen`: the window may be seen; `structural`: the rows themselves changed.
    public mutating func run(seen: Bool, structural: Bool) -> Action {
        scheduled = false
        return flush(seen: seen, structural: structural)
    }

    /// The window is seen again (or a reader needs the rows now: `seen` true).
    public mutating func flush(seen: Bool, structural: Bool = false) -> Action {
        guard !pending.isEmpty || structural else { return .idle }
        guard seen || structural else { return .wait }
        var rows = pending.take()
        if structural { rows.note(nil) }
        return .apply(rows)
    }
}
