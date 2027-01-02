import Foundation
import CmdsCore

/// One vertical tab: a split tree of panes plus sidebar metadata.
@MainActor
final class Workspace {
    let id: String
    /// User-assigned title; nil means "derive from the working directory".
    var customTitle: String?
    var root: SplitNode?
    var panes: [String: Pane] = [:]
    var focusedPaneID: String?
    var zoomedPaneID: String?

    /// Working directory of the focused terminal pane.
    var workingDirectory: String?
    /// The worktree cmds created this workspace in (`cmds new --worktree`; canonical path), kept when the terminal
    /// leaves it. Saved with the session.
    var worktreePath: String?
    var gitBranch: String?
    /// Variables for the terminals opened in this workspace (Workspace › Environment Variables…, #174 G23). Saved
    /// with the session.
    var environment = WorkspaceEnvironment()
    /// The command of Workspace › Run Check (#1369), given by a person in the app only, and the tag of the pane it runs in. Saved with the session.
    var checkCommand: String?
    var checkPaneTag: String?
    /// This workspace's own login profile (`WorkspaceProfile`), named when its first browser pane opens. Saved with the
    /// session, so the name stays when the folder changes.
    var browserProfile: String?
    /// Browser panes opened here default to `browserProfile` (a workspace created with this version, or switched on
    /// with Use This Workspace's Profile). Workspaces from before keep their sign-ins: false, so they go on with the
    /// profile they used (the shared data unless chosen) and nobody has to sign in again. Saved with the session.
    var separateSignIns = true
    /// What `StandingSignIn` (#1342) knows this workspace by, set when a page is first allowed in it: `id` is another one after each start and
    /// could then be another workspace's. Saved with the session.
    var standingSignInID: String?
    /// The sidebar group it is in (#525, `WorkspaceGrouping`); members stay next to each other in
    /// `AppController.workspaces`. Saved with the session.
    var group: String?
    /// The login profile new browser panes here use, chosen in Settings › Browser › Login Profiles… (`.some(nil)`: the
    /// shared data); nil: automatic (the profile the workspace's panes use, else `browserProfile`). Saved with the
    /// session.
    var chosenBrowserProfile: String??
    /// Changes and ahead / behind of a local repository (MetadataMonitor, the sidebar's branch line).
    var gitSummary: GitSummary?
    /// Files this workspace's worktree changed that another worktree of the same repository changed too (#174 G18).
    var gitOverlaps: [GitOverlap] = []
    /// The branch's pull request and checks (PullRequestMonitor).
    var pullRequest: PullRequestSummary?
    /// The other workspaces' titles for `gitOverlaps` (the sidebar's tooltip), by id.
    var gitOverlapTitles: [String: String] = [:]
    var ports: [Int] = []
    var notificationText: String? {
        didSet { notificationSetAt = Date() }
    }
    /// When `notificationText` was set, a status text too.
    private(set) var notificationSetAt = Date.distantPast
    /// The pane whose notification `notificationText` is (nil for `sidebar.set_status` text) and when it came: typing
    /// in that pane or its agent working again clears it.
    var notificationPaneID: String?
    var notificationDate: Date?
    /// How `notificationText` reads: its colour and symbol in the sidebar (#174 G21).
    var notificationLevel = NotificationLevel.info

    /// CPU of the processes in this workspace's terminals (100 = one core); nil until sampled.
    private(set) var cpuPercent: Double?
    /// Sum of their physical footprints; nil until sampled or when none was found.
    private(set) var memoryBytes: UInt64?
    private(set) var processCount = 0
    /// Consecutive samples above one full core (the sidebar tints CPU once this is sustained).
    private(set) var busySamples = 0
    /// CPU stayed above one full core for `sustainedBusySamples` samples in a row.
    var isCPUBusy: Bool { busySamples >= Self.sustainedBusySamples }
    private static let sustainedBusySamples = 2

    init(id: String) {
        self.id = id
    }

    func applyUsage(_ usage: ResourceUsage?) {
        cpuPercent = usage?.cpuPercent.map { ($0 * 10).rounded() / 10 }
        memoryBytes = usage?.memoryBytes
        processCount = usage?.processCount ?? 0
        busySamples = (cpuPercent ?? 0) > 100 ? busySamples + 1 : 0
    }

    /// Drops the sidebar notification text and where it came from.
    func clearNotificationText() {
        notificationText = nil
        notificationPaneID = nil
        notificationDate = nil
        notificationLevel = .info
    }

    /// `:3000  :5173` (sidebar row and rail tooltip).
    var portsText: String { Self.portsText(ports) }

    /// Between the ports of `portsText`.
    static let portSeparator = "  "

    static func portsText(_ ports: [Int]) -> String { ports.map { ":\($0)" }.joined(separator: portSeparator) }

    var hasTerminal: Bool { panes.values.contains { $0.kind == .terminal } }

    /// The focused pane is an SSH pane: `workingDirectory`/`gitBranch` are on its host. (Files panes, also those on an
    /// SSH host, never change the workspace's location.)
    var isRemote: Bool { focusedPane?.ssh != nil }

    /// `workingDirectory` when it is on this Mac (nil for an SSH pane's remote directory).
    var localWorkingDirectory: String? { isRemote ? nil : workingDirectory }

    /// Host of the focused SSH pane (nil when the focused pane is local).
    var remoteHost: String? { focusedPane?.ssh?.launch.host }

    /// SSH panes in reading order (sidebar host line).
    var sshPanes: [Pane] { orderedPanes.filter { $0.ssh != nil } }

    /// Panes running a coding agent with known usage, in reading order.
    var agentPanes: [Pane] { orderedPanes.filter { $0.agentUsage != nil } }

    /// The agent shown in the sidebar: the focused pane's, else the most recently updated one.
    var primaryAgent: (pane: Pane, usage: AgentUsage)? {
        AgentUsage.primary(agentPanes.compactMap { pane in pane.agentUsage.map { (pane, pane.id == focusedPaneID, $0) } })
            .map { (pane: $0.0, usage: $0.1) }
    }

    /// The most pressing agent state of the panes (needs input > busy > idle > none).
    var agentActivity: AgentActivity { panes.values.map(\.agentActivity).max() ?? .none }

    /// A busy agent here only repeats a request that fails (#1481).
    var agentRetrying: Bool { panes.values.contains { $0.agentRetrying && $0.agentActivity == .busy } }

    /// An agent ran here in this run (the sidebar then shows "Stopped" once it is gone).
    var hadAgent: Bool { panes.values.contains { $0.agentEverSeen } }

    /// The agent's task (its terminal title without the spinner glyph): the focused pane's, else the most pressing one's.
    var agentTopic: String? {
        if let pane = focusedPane, pane.agentActivity != .none, let topic = pane.agentTopic { return topic }
        return orderedPanes.filter { $0.agentTopic != nil && $0.agentActivity != .none }
            .max { $0.agentActivity < $1.agentActivity }?.agentTopic
    }

    var title: String {
        if let customTitle, !customTitle.isEmpty { return customTitle }
        guard let workingDirectory else { return "Workspace" }
        if workingDirectory == NSHomeDirectory() { return "~" }
        return (workingDirectory as NSString).lastPathComponent
    }

    /// `title` for the UI: the default "Workspace" translated (the API keeps `title`).
    var displayTitle: String { DefaultTitle.localized(title) }

    var orderedPanes: [Pane] { (root?.paneIDs ?? []).compactMap { panes[$0] } }
    /// Panes on screen when the workspace is shown: the shown tab of each place, in reading order.
    var visiblePanes: [Pane] { (root?.visiblePaneIDs ?? []).compactMap { panes[$0] } }
    /// More than one pane on screen (a tab group alone counts as one).
    var showsSeveralPanes: Bool { (root?.visiblePaneIDs.count ?? 0) > 1 }
    var focusedPane: Pane? { focusedPaneID.flatMap { panes[$0] } }
    var attention: Bool { panes.values.contains { $0.attention } }
    /// The progress the sidebar shows: a failing pane's, else the newest report (`TerminalProgress.pick`).
    var progress: TerminalProgress? {
        TerminalProgress.pick(panes.values.compactMap { pane in pane.progress.map { ($0, pane.progressAt ?? .distantPast) } })
    }

    func info(selected: Bool, groupCollapsed: Bool = false) -> WorkspaceInfo {
        WorkspaceInfo(id: id, title: title, selected: selected, gitBranch: gitBranch,
                      workingDirectory: workingDirectory, ports: ports, notificationText: notificationText,
                      attention: attention, panes: paneInfos(), layout: root?.layoutNode,
                      cpuPercent: cpuPercent, memoryBytes: memoryBytes, remoteHost: remoteHost,
                      worktree: createdWorktree?.info, gitSummary: isRemote ? nil : gitSummary,
                      gitOverlaps: isRemote || gitOverlaps.isEmpty ? nil : gitOverlaps,
                      pullRequest: isRemote ? nil : pullRequest,
                      notificationLevel: notificationText == nil || notificationLevel == .info ? nil : notificationLevel,
                      group: group, groupCollapsed: group != nil && groupCollapsed ? true : nil)
    }

    /// The worktree cmds created that this workspace is in: the one it was created in, else the one its local
    /// directory is in. nil for any other folder, also for worktrees cmds did not create.
    var createdWorktree: WorktreeRecord? {
        let registry = WorktreeRegistry.shared
        if let worktreePath, let record = registry.record(at: worktreePath) { return record }
        guard !isRemote, let workingDirectory else { return nil }
        return registry.record(containing: workingDirectory)
    }

    func paneInfos() -> [PaneInfo] {
        orderedPanes.map { $0.info(focused: $0.id == focusedPaneID) }
    }
}

extension String {
    /// `/Users/me/src` → `~/src`.
    var abbreviatingHome: String { (self as NSString).abbreviatingWithTildeInPath }
}
