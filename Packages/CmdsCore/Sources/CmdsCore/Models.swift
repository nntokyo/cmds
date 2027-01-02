import Foundation

/// Snapshot types shared by the socket API, the CLI and the iOS companion.
/// The macOS app owns the live state; these are value copies sent over the wire.

public enum PaneKind: String, Codable, CaseIterable, Sendable {
    case terminal
    case browser
    /// A local file shown with Quick Look (Markdown and diffs rendered by cmds). `PaneInfo.file` is its path.
    case preview
    /// A local folder listed by cmds (docs/guide/files.md). `PaneInfo.workingDirectory` is the folder.
    case files
    /// A mail account's folder (#1444). What it shows is told to nobody: `PaneInfo.title` names the folder alone.
    case mail
}

public enum SplitAxis: String, Codable, Sendable {
    /// Children side by side (left | right).
    case horizontal
    /// Children stacked (top / bottom).
    case vertical
}

public struct PaneInfo: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var kind: PaneKind
    public var title: String
    public var focused: Bool
    /// Notification ring is lit (agent needs attention).
    public var attention: Bool
    public var workingDirectory: String?
    public var url: String?
    /// Usage of the AI coding agent running in the pane (Claude Code, Codex); nil when none is known.
    public var agent: AgentUsage?
    /// Set for SSH panes; `workingDirectory` is then a path on that host.
    public var remote: RemoteInfo?
    /// Preview panes: absolute path of the shown file on the Mac.
    public var file: String?
    /// The Claude account (`ClaudeAccount.name`) the pane's Claude Code runs under, when known.
    public var account: String?
    /// The terminal pane an API request opened this browser, preview or files pane from (`Pane.openedBy`, #165).
    public var openedBy: String?
    /// The panes of this pane's tab group in tab order, itself included; nil when the pane is no tab of a group.
    /// Added later: older apps and clients lack it.
    public var tabs: [String]?
    /// A tab of a group that is not the one shown (not on screen; `WorkspaceInfo.layout` has the shown one).
    public var background: Bool?
    /// A browser tab whose page was unloaded to save memory (loads again when shown or used).
    public var suspended: Bool?
    /// The login profile (`BrowserProfile`): a browser pane's, or the one pages opened from a terminal pane use; nil
    /// for the shared default data. Added later: older apps and clients lack it.
    public var profile: String?
    /// Terminal panes: the running program's progress report (OSC 9;4); nil when there is none.
    public var progress: TerminalProgress?
    /// Terminal panes with the shell integration: the last command that finished (OSC 133;D); nil before the first.
    public var lastCommand: FinishedCommand?
    /// Local terminal panes: the pane's tag, its name across cmds restarts (the `p…` id changes); any `pane`
    /// parameter takes it. Made by `pane.tag` (`cmds tag`) or a schedule; nil before. Added later (#733).
    public var tag: String?
    /// Terminal panes with a chat the phone can show (`SyncFeature.chat`): its agent (`AgentKind` raw value: claude,
    /// antigravity); nil when there is none. Added later (#593).
    public var chat: String?
    /// Terminal panes whose agent runs on a local model (#1121, `ollama launch`): the model; `account` is then nil.
    /// Added later.
    public var localModel: String?
    /// Why `attention` is on (#1358). Added later.
    public var attentionKind: AttentionKind?

    public init(id: String, kind: PaneKind, title: String, focused: Bool, attention: Bool,
                workingDirectory: String? = nil, url: String? = nil, agent: AgentUsage? = nil,
                remote: RemoteInfo? = nil, file: String? = nil, account: String? = nil, openedBy: String? = nil,
                tabs: [String]? = nil, background: Bool? = nil, suspended: Bool? = nil, profile: String? = nil,
                progress: TerminalProgress? = nil, lastCommand: FinishedCommand? = nil, tag: String? = nil,
                chat: String? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.focused = focused
        self.attention = attention
        self.workingDirectory = workingDirectory
        self.url = url
        self.agent = agent
        self.remote = remote
        self.file = file
        self.account = account
        self.openedBy = openedBy
        self.tabs = tabs
        self.background = background
        self.suspended = suspended
        self.profile = profile
        self.progress = progress
        self.lastCommand = lastCommand
        self.tag = tag
        self.chat = chat
    }
}

/// An SSH pane (docs/internals/ssh.md): the `ssh` destination it runs and whether the connection is up.
public struct RemoteInfo: Codable, Equatable, Sendable {
    /// As given by the user: `home`, `user@host`, an `~/.ssh/config` alias.
    public var host: String
    /// The `ssh` process is running (false: disconnected, or not connected yet after a relaunch).
    public var connected: Bool
    /// Git branch of the remote shell's directory, reported by `cmds-remote.sh prompt`.
    public var branch: String?

    public init(host: String, connected: Bool, branch: String? = nil) {
        self.host = host
        self.connected = connected
        self.branch = branch
    }
}

/// Split tree as sent over the wire.
public indirect enum LayoutNode: Codable, Equatable, Sendable {
    case pane(id: String)
    case split(axis: SplitAxis, ratio: Double, first: LayoutNode, second: LayoutNode)
}

extension WorkspaceInfo {
    /// The error for a selector that names no workspace: a pane id or tag says whose pane it is (#810).
    public static func notFound(_ selector: String, in list: [WorkspaceInfo]) -> String {
        if let owner = list.first(where: { $0.panes.contains { $0.id == selector || $0.tag == selector } }) {
            return "\(selector) is a pane of workspace \(owner.id), not a workspace: give \(owner.id), "
                + "or use the pane commands (e.g. cmds close-pane \(selector))"
        }
        return "workspace not found: \(selector)"
    }
}

public struct WorkspaceInfo: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var selected: Bool
    public var gitBranch: String?
    public var workingDirectory: String?
    public var ports: [Int]
    /// Latest notification text shown in the sidebar.
    public var notificationText: String?
    /// How `notificationText` reads (#174 G21); nil for `info`.
    public var notificationLevel: NotificationLevel?
    public var attention: Bool
    public var panes: [PaneInfo]
    public var layout: LayoutNode?
    /// CPU use of all processes in the workspace's terminals, Activity Monitor style
    /// (100 = one core, so it can exceed 100). nil until sampled.
    public var cpuPercent: Double?
    /// Sum of the physical footprints ("Memory" in Activity Monitor) of those processes.
    /// nil until sampled or when no process was found.
    public var memoryBytes: UInt64?
    /// `ssh` destination when the focused terminal pane is an SSH pane: `workingDirectory` and `gitBranch` are then
    /// remote. CPU/memory always describe local processes (for an SSH pane: the ssh client).
    public var remoteHost: String?
    /// The worktree cmds created for this workspace (`cmds new --worktree`); nil for any other directory, also for
    /// worktrees made outside cmds.
    public var worktree: WorktreeInfo?
    /// Uncommitted changes and commits ahead / behind the upstream of the local working directory (#174 G16); nil
    /// outside a repository, for remote directories, or until read.
    public var gitSummary: GitSummary?
    /// Other workspaces of the same repository, in another worktree, that changed some of the same files (#174 G18);
    /// nil when there are none.
    public var gitOverlaps: [GitOverlap]?
    /// The pull request of the branch and its checks, from the GitHub CLI (#174 G16); nil when there is none or it
    /// is not asked (not GitHub, no `gh`, main branches, turned off).
    public var pullRequest: PullRequestSummary?
    /// The sidebar group it is in (#525); nil without one. Members of a group are next to each other in the list.
    public var group: String?
    /// Its group is collapsed in the sidebar; nil when not.
    public var groupCollapsed: Bool?

    public init(id: String, title: String, selected: Bool, gitBranch: String? = nil, workingDirectory: String? = nil,
                ports: [Int] = [], notificationText: String? = nil, attention: Bool = false,
                panes: [PaneInfo] = [], layout: LayoutNode? = nil,
                cpuPercent: Double? = nil, memoryBytes: UInt64? = nil, remoteHost: String? = nil,
                worktree: WorktreeInfo? = nil, gitSummary: GitSummary? = nil, gitOverlaps: [GitOverlap]? = nil,
                pullRequest: PullRequestSummary? = nil, notificationLevel: NotificationLevel? = nil,
                group: String? = nil, groupCollapsed: Bool? = nil) {
        self.id = id
        self.title = title
        self.selected = selected
        self.gitBranch = gitBranch
        self.workingDirectory = workingDirectory
        self.ports = ports
        self.notificationText = notificationText
        self.notificationLevel = notificationLevel
        self.attention = attention
        self.panes = panes
        self.layout = layout
        self.cpuPercent = cpuPercent
        self.memoryBytes = memoryBytes
        self.remoteHost = remoteHost
        self.worktree = worktree
        self.gitSummary = gitSummary
        self.gitOverlaps = gitOverlaps
        self.pullRequest = pullRequest
        self.group = group
        self.groupCollapsed = groupCollapsed
    }
}

/// A sidebar group of workspaces (#525, `workspace.groups`): its members in order.
public struct WorkspaceGroupInfo: Codable, Equatable, Sendable {
    public var name: String
    public var collapsed: Bool
    public var workspaces: [String]

    public init(name: String, collapsed: Bool, workspaces: [String]) {
        self.name = name
        self.collapsed = collapsed
        self.workspaces = workspaces
    }
}

/// A TCP port a process in a workspace listens on (`WorkspaceInfo.ports`), opened as `url` (`cmds ports`, MCP
/// list_ports, a click on a port in the sidebar, the command palette; #171).
public enum ListeningPort {
    public static func url(_ port: Int) -> String { "http://localhost:\(port)" }
}

extension Sequence where Element == WorkspaceInfo {
    /// Every listening port with its workspace, in workspace (sidebar) order.
    public var listeningPorts: [(workspace: WorkspaceInfo, port: Int)] {
        flatMap { workspace in workspace.ports.map { (workspace: workspace, port: $0) } }
    }
}
