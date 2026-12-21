import AppKit
import CmdsCore

/// Closed workspaces opened again (#1118): File › Reopen Closed Workspace (⌥⇧⌘T) and the dashboard's Workspaces
/// section. A workspace is kept as the session file keeps it when it closes (with its last pane too), in this run of
/// cmds only.
extension AppController {
    /// Keeps `workspace` as it was before it closed (`state`: nil when it had no panes, as when its last pane moved to
    /// another workspace; nothing to open again then).
    func noteClosedWorkspace(_ workspace: Workspace, state: SessionState.WorkspaceState?) {
        guard let state else { return }
        closedWorkspaces.record(workspaceID: workspace.id, title: workspace.displayTitle, place: Self.place(of: state),
                                group: workspace.group, panes: Self.leafCount(state.layout),
                                agents: state.agentSessions?.count ?? 0, state: state)
    }

    /// Opens the closed workspace `id` again (nil: the last one closed) as it was: its layout and folders, its pages and
    /// files, its accounts, and its agent sessions offered to resume (not with Resume Never). It goes back to its group
    /// and is selected. Programs that ran in its terminals do not run again.
    @discardableResult
    func reopenClosedWorkspace(_ id: Int? = nil) throws -> Workspace {
        guard let entry = closedWorkspaces.take(id) else {
            throw RPCError.notFound(id.map { "no closed workspace \($0)" } ?? "no closed workspace to open again")
        }
        // Its worktree removed outside cmds since (`git worktree remove`): it would open in the home folder.
        if let worktree = entry.state.worktree, !FileManager.default.fileExists(atPath: worktree) {
            throw RPCError.notFound("the folder of \(entry.title) is gone")
        }
        var state = entry.state
        // A session someone carried on elsewhere since (Agent History, `claude --resume`) is not offered a second time.
        let live = Set(workspaces.flatMap { $0.panes.values }
            .flatMap { [$0.agentSession?.sessionID, $0.resumeOffer?.sessionID].compactMap { $0 } })
        state.agentSessions = state.agentSessions?.filter { !live.contains($0.session.sessionID) }.map {
            // Closed by a person, not cut off by a restart: nothing to tell it to continue.
            var saved = $0
            saved.interrupted = false
            // An account switch that was resuming would resume on its own: offered like the rest.
            saved.switchResuming = nil
            return saved
        }
        // Somebody is there (they asked for it): offered, never resumed on its own, even with Resume Always (an agent
        // may have been closed to stop it).
        let mode: AgentResumeMode = AgentResumeSettings.mode == .never ? .never : .ask
        let restored = restoreWorkspaces(SessionState(workspaces: [state], selectedIndex: nil), resumeMode: mode)
        guard let workspace = restored.first else {
            closedWorkspaces.restore(entry)
            throw RPCError.notFound("the closed workspace could not be opened again")
        }
        // Back beside its group's other workspaces (a group that is gone is made again).
        normalizeGroups()
        if let group = workspace.group { collapsedGroups.remove(group) }
        setSelectedWorkspace(workspace.id)
        updateDockBadge()
        emit(.workspaces)
        focusSelectedPaneView()
        return workspace
    }

    /// Drops the closings that worked in `folder` (a worktree removed): they would open in the home folder instead.
    func forgetClosedWorkspaces(in folder: String) {
        let root = (folder as NSString).standardizingPath
        closedWorkspaces.forget { entry in
            ([entry.state.worktree, entry.state.workingDirectory].compactMap { $0 }).contains {
                let path = ($0 as NSString).standardizingPath
                return path == root || path.hasPrefix(root + "/")
            }
        }
    }

    /// Where a closed workspace worked, as the console's cards say it: an SSH host, else its folder's name.
    static func place(of state: SessionState.WorkspaceState) -> String? {
        func firstHost(_ node: SessionState.Node) -> String? {
            switch node {
            case .ssh(let host, _): host
            case .split(_, _, let first, let second): firstHost(first) ?? firstHost(second)
            default: nil
            }
        }
        // An SSH workspace's folder is the remote one: its host says more, as on the console's cards.
        if let host = firstHost(state.layout) { return host }
        return state.workingDirectory.map { ConsoleWorkspaceOrder.folderName($0) }
    }

    static func leafCount(_ node: SessionState.Node) -> Int {
        if case .split(_, _, let first, let second) = node { return leafCount(first) + leafCount(second) }
        return 1
    }
}
