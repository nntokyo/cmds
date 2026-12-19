import AppKit
import CmdsCore

/// Closed workspaces opened again (#1118): File › Reopen Closed Workspace (⇧⌘T) and the console's Workspaces tab. A
/// workspace is kept as the session file keeps it when it closes (with its last pane too), in this run of cmds only.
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
    /// files, its accounts, and its agent sessions offered or resumed as at launch (Settings › Agents). It goes back to
    /// its group and is selected. Programs that ran in its terminals do not run again.
    @discardableResult
    func reopenClosedWorkspace(_ id: Int? = nil) throws -> Workspace {
        guard let entry = closedWorkspaces.take(id) else {
            throw RPCError.notFound(id.map { "no closed workspace \($0)" } ?? "no closed workspace to open again")
        }
        let restored = restoreWorkspaces(SessionState(workspaces: [entry.state], selectedIndex: nil),
                                         resumeMode: AgentResumeSettings.mode)
        guard let workspace = restored.first else {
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

    /// Where a closed workspace worked, as the console's cards say it: an SSH host, else its folder's name.
    static func place(of state: SessionState.WorkspaceState) -> String? {
        func firstHost(_ node: SessionState.Node) -> String? {
            switch node {
            case .ssh(let host, _): host
            case .split(_, _, let first, let second): firstHost(first) ?? firstHost(second)
            default: nil
            }
        }
        if state.workingDirectory == nil, let host = firstHost(state.layout) { return host }
        return state.workingDirectory.map { ConsoleWorkspaceOrder.folderName($0) } ?? firstHost(state.layout)
    }

    static func leafCount(_ node: SessionState.Node) -> Int {
        if case .split(_, _, let first, let second) = node { return leafCount(first) + leafCount(second) }
        return 1
    }
}
