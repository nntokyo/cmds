import AppKit
import Combine
import CmdsCore
import os
import UserNotifications

private let uploadLog = Logger(subsystem: "tokyo.n-n.cmds", category: "upload")

extension Notification.Name {
    /// Mirrors `AppController.changes`; `userInfo` has `"change"` (`StateChange`) and,
    /// when applicable, `"workspaceID"` / `"paneID"` strings.
    static let cmdsStateDidChange = Notification.Name("cmdsStateDidChange")
}

/// What changed in `AppController`. Subscribers re-read the state they care about.
enum StateChange: Equatable {
    /// Workspace list, order or selection changed (also on create/close).
    case workspaces
    /// Metadata, layout or focus of one workspace changed.
    case workspace(id: String)
    /// Title, cwd, url or attention of one pane changed.
    case pane(workspaceID: String, paneID: String)
    /// A pane posted a notification (OSC 9/777, bell, `notify`). Emitted even when the pane is focused.
    case notification(workspaceID: String, paneID: String, title: String?, body: String)

    var workspaceID: String? {
        switch self {
        case .workspaces: return nil
        case .workspace(let id): return id
        case .pane(let id, _), .notification(let id, _, _, _): return id
        }
    }

    var paneID: String? {
        switch self {
        case .pane(_, let id), .notification(_, let id, _, _): return id
        default: return nil
        }
    }
}

enum SplitDirection: String, Sendable {
    case right
    case down

    var axis: SplitAxis { self == .right ? .horizontal : .vertical }
}

/// Single source of truth for workspaces and panes. UI, socket API and sync server all go through it.
/// Methods taking an optional ID fall back to the selected workspace / its focused pane.
/// Errors are `RPCError`s so the socket layer can forward them unchanged.
@MainActor
final class AppController {
    static let shared = AppController()

    private(set) var workspaces: [Workspace] = []
    /// Panes closed in this run: "pane not found" says what happened to an id (#757).
    private(set) var closedPanes = ClosedPanes()
    /// Workspaces closed in this run, to open again (AppController+ClosedWorkspaces, #1118).
    var closedWorkspaces = ClosedWorkspaces<SessionState.WorkspaceState>()
    private(set) var selectedWorkspaceID: String?
    /// Sidebar groups that are collapsed (#525; AppController+Groups). Saved with the session.
    var collapsedGroups: Set<String> = []
    /// The main window; used to decide whether a focused pane is actually visible to the user.
    weak var window: NSWindow?
    let socketPath = CmdsEnv.appSocketPath()

    /// Fires synchronously on the main actor after every state change.
    var changes: AnyPublisher<StateChange, Never> { subject.eraseToAnyPublisher() }

    /// Fires on the main actor after each resource-usage sample (~every 2 s): per-workspace CPU/memory and
    /// `systemStats`. Kept out of `changes` so usage never triggers full UI refreshes, session saves or
    /// socket events.
    var usageChanges: AnyPublisher<Void, Never> { usageSubject.eraseToAnyPublisher() }

    /// Machine-wide usage from the latest sample; nil until two samples were taken (~1 s after launch).
    private(set) var systemStats: SystemStats?
    /// `systemStats` plus the memory breakdown (sidebar tooltip).
    private(set) var systemSample: SystemSample?
    /// Processes started from our terminals, from the latest scan (`system.processes`, AppController+Processes, #193).
    private(set) var scannedProcesses: [ScannedProcess] = [] {
        didSet {
            sidebarProcessLists = [:]
            processScans += 1
        }
    }
    /// How many scans came in: tells a new one from the same one shown again.
    private(set) var processScans = 0
    /// The sidebar's process lists (leftovers, each row's heaviest), made once per scan and state change rather than
    /// for every row and footer refresh (#1170). Emptied when the scan or the panes change (`emitNow`).
    var sidebarProcessLists: [ProcessListRequest: ProcessList] = [:]
    /// When to post the "memory is short" notification (AppController+Processes).
    var memoryAlarm = MemoryPressureAlarm()

    /// Latest account limits per agent kind (from whichever pane reported them last). Written only by
    /// AppController+Agents.
    var agentLimitsByKind: [AgentKind: AgentLimits] = [:]
    /// Claude Code's limits per account (#1095): key `AgentLimits.account` ("" for Claude Code's default folder), as
    /// panes signed in to different accounts report different figures. Written only by AppController+Agents.
    var claudeLimitsByAccount: [String: AgentLimits] = [:]
    /// The reset of the Codex limit last announced (`noteAgentLimits`, #620): a snapshot below 100 % in between does
    /// not make the same limit new again.
    var codexLimitPosted: Date?
    /// What the early warnings told already (`warnBeforeLimit`); nil until the first report.
    var limitWarnings: LimitWarnings?
    /// The last one's text (`debug.limit_warning`).
    var lastLimitWarning: (title: String, body: String)?
    /// The last metadata scan's panes running Codex, with the working directory and start of their Codex (sessions
    /// are filled in from the panes' usage when a hook arrives): where Codex hook events may go (`codexHook`).
    var codexPanes: [String: CodexHook.Pane] = [:]
    /// The `CMDS_PANE_ID`s of the Codex services (app-server daemon) the last scan saw: a hook carrying one of them
    /// may be the daemon's, not its own pane's.
    var codexServicePanes: Set<String> = []
    /// Codex hook events that arrived before their pane was known, retried after each scan (#1162).
    var codexHookParking = CodexHookParking()
    /// A usage refresh is pending (`scheduleAgentRefresh`, AppController+Agents).
    var agentRefreshScheduled = false
    /// When the socket API last served a request (system uptime): the CLI, MCP tools, agents' hooks and orchestrators
    /// polling `list_agents` / `list_ports` keep the metadata scan at its full pace (`needsTimelyScan`, #1158).
    var lastAPIRequestAt: TimeInterval = -.infinity
    /// Agent usage without updates for this long is marked stale (idle agent).
    static let agentStaleAfter: TimeInterval = 180
    /// Reported usage without a process to watch is dropped after this long without updates.
    static let unwatchedAgentTimeout: TimeInterval = 30 * 60

    private let subject = PassthroughSubject<StateChange, Never>()
    let usageSubject = PassthroughSubject<Void, Never>()
    /// IDs keep counting across launches (and instances), so a stale ID held by a script or the phone
    /// never reaches a different pane after a restart. An isolated instance counts for itself, in its support
    /// folder (#1298), from far above the numbers of the cmds in use: an ID never means a pane in both.
    /// Two isolated instances may use the same numbers.
    private var nextWorkspaceNumber: Int {
        get { nextNumber("nextWorkspaceNumber") }
        set { setNextNumber(newValue, "nextWorkspaceNumber") }
    }
    private var nextPaneNumber: Int {
        get { nextNumber("nextPaneNumber") }
        set { setNextNumber(newValue, "nextPaneNumber") }
    }
    private static let isolatedNumbersFile = CmdsEnv.supportDirectoryOverride().map { ($0 as NSString).appendingPathComponent("next-numbers.json") }
    private lazy var isolatedNumbers: [String: Int] = Self.isolatedNumbersFile
        .flatMap { FileManager.default.contents(atPath: $0) }
        .flatMap { try? JSONDecoder().decode([String: Int].self, from: $0) } ?? [:]

    private func nextNumber(_ key: String) -> Int {
        let shared = max(1, UserDefaults.standard.integer(forKey: key))
        return Self.isolatedNumbersFile == nil ? shared : isolatedNumbers[key] ?? shared + 1_000_000
    }

    private func setNextNumber(_ number: Int, _ key: String) {
        guard let file = Self.isolatedNumbersFile else { return UserDefaults.standard.set(number, forKey: key) }
        isolatedNumbers[key] = number
        do {
            try FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])  // as SocketServer makes it
            try JSONEncoder().encode(isolatedNumbers).write(to: URL(fileURLWithPath: file), options: .atomic)
        } catch { NSLog("cmds: next numbers not saved: \(error.localizedDescription)") }
    }
    private var saveWorkItem: DispatchWorkItem?
    /// Polls panes with a queued agent-session resume until their shell prompt is ready (AppController+AgentSessions).
    var resumeTimer: Timer?
    var resumeWatchTimer: Timer?
    var resumeTurns = ResumeTurns()
    var attentionTour = AttentionTour()
    /// Follows subagent transcripts while any subagent is listed (AppController+Subagents).
    var subagentTimer: Timer?
    /// The user's Claude Code accounts (AppController+Accounts.swift), from `claude-accounts.json` in the support
    /// directory. Changed only through AppController+Accounts, which saves it.
    var claudeAccounts = AppController.loadClaudeAccounts()
    /// Sessions of agents on a local model (#1121), kept across restarts (`local-model-sessions.json`): never
    /// remembered for resuming (`rememberAgentSession`) or continued by a schedule.
    var localModelSessionIDs = LocalModelSessions.load(from: LocalModelSessions.url())
    /// Recent agent sessions of every pane (AppController+AgentSessions), from `agent-history.json` in the support
    /// directory; written with the session when `agentHistoryDirty`.
    var agentHistory = AppController.loadAgentHistory()
    var agentHistoryDirty = false
    /// Agent turns with their cost (AppController+AgentTurns, #1096), from `agent-turns.json`; written at most
    /// every five minutes, and at quit (`AgentTurnLogSpacing`, #1279).
    var agentTurns = AppController.loadAgentTurns()
    var agentTurnsDirty = false
    var agentTurnLogSpacing = AgentTurnLogSpacing()
    var agentTurnTracker = AgentTurnTracker()
    var agentTurnTimer: Timer?
    /// `TagHandover` records (saved in `session.json`, #919).
    var tagSessions: [TagHandover.Record] = []
    /// The pull request of each workspace's branch (#174 G16).
    lazy var pullRequests = PullRequestMonitor(controller: self)
    /// Point at Element reports being followed, by the terminal they went to (AppController+PointAtElement.swift).
    var elementPointFollows: [String: ElementPointFollow] = [:]
    /// Drives account switches in progress (AppController+Accounts).
    var accountSwitchTimer: Timer?
    /// "from→to": the instruction items that differ between two accounts' config folders, read when a switch is
    /// offered and named when it happens (#858).
    var accountConfigWarnings: [String: [String]] = [:]
    /// The pairs being read for it now: the panes of one round share a read.
    var accountConfigReading: Set<String> = []
    /// Schedules (App/Sources/Schedule): started by the app delegate after session restore.
    private(set) lazy var scheduleRunner = ScheduleRunner(controller: self)
    /// Instructions kept for busy panes (`cmds queue`).
    private(set) lazy var paneQueue = PaneQueueRunner(controller: self)
    /// Text that waits for an input box cmds does not find (AppController+InputBoxWait, #1320).
    var inputBoxWaits = InputBoxWaits()
    /// `team.status` (#839).
    private(set) lazy var teamBoard = TeamBoardSource(controller: self)
    private(set) lazy var powerNotice = PowerNoticeRunner(controller: self)
    private(set) lazy var stallNotice = StallNoticeRunner(controller: self)
    /// Opt-in automatic compaction (#865).
    private(set) lazy var contextWatch = ContextWatchRunner(controller: self)
    private(set) lazy var recovery = RecoveryRunner(controller: self)
    /// The operations view lies over the panes (#1488; `OperationsPart`): no pane counts as seen or takes the keyboard.
    /// Set by `setOperationsShown` only.
    var operationsShown = false
    var onOperationsShown: (() -> Void)?
    var onOperationsEnabled: (() -> Void)?
    let subagentSubject = PassthroughSubject<Void, Never>()
    /// Fires on the main actor when subagent cards changed (current action, tokens, elapsed time). Adding or
    /// dropping a subagent is a pane change in `changes` instead.
    var subagentChanges: AnyPublisher<Void, Never> { subagentSubject.eraseToAnyPublisher() }

    // Tiled view (AppController+Tiling.swift).
    var tileMode: TileMode = .off {
        // An explicit arrangement belongs to a chosen set only.
        didSet { if case .selected = tileMode {} else { tileArrangement = nil } }
    }
    /// Rows of tiles the user arranged by dragging (or ⌃⇧⌘ + arrow); nil = the automatic grid. Holds exactly the ids
    /// of `tileMode`'s `.selected` set.
    var tileArrangement: TileArrangement?
    /// Tiles per row of the automatic grid on screen (set by the window; the grid depends on its aspect).
    var currentTileShape: (() -> [Int])?
    /// The tile shown alone for now (⇧⌘↩ while tiled).
    var tileZoomedWorkspaceID: String?
    /// Divider positions per tiling set and grid shape (`tileRatiosKey`).
    var tileRatios: [String: TileRatios] = [:]
    /// How often agents point the user to a pane (#1385).
    var panePointers = PanePointer.Limit()
    /// The selected workspace had no row in the sidebar when it was selected (`TileSource.tiled`).
    var selectedWithoutRow = false
    /// The last chosen set (View › Tile Selected Workspaces brings it back).
    var lastTileSelection: [String] = []
    /// Workspace ids in sidebar order with its filter applied (set by the window); nil = all workspaces.
    var visibleWorkspaceOrder: (() -> [String])?

    var selectedWorkspace: Workspace? { selectedWorkspaceID.flatMap(workspace(id:)) }
    var focusedPane: Pane? { selectedWorkspace?.focusedPane }

    /// Text a person sent to `paneID` some other way than its keyboard (the iPhone, the menu bar's reply, the
    /// assistant): counts as their typing, so queued text, schedules and recovery lines wait (#919).
    func noteHumanInput(paneID: String) { pane(id: paneID)?.terminal?.noteHumanInput() }

    func workspace(id: String) -> Workspace? { workspaces.first { $0.id == id } }

    /// Every selection change goes through here: choosing a workspace outside the tiled set leaves the tiled view.
    func setSelectedWorkspace(_ id: String?) {
        if id != selectedWorkspaceID { tileZoomedWorkspaceID = nil }
        // Any workspace of the set (also one beyond the 9-tile cap, which then takes the last tile) keeps tiling.
        if let id, isTiling, !tileCandidates.contains(id) { tileMode = .off }
        // A workspace in a collapsed group shows its group (⌘N, next/previous, a notification, the API).
        if let group = id.flatMap(workspace(id:))?.group { collapsedGroups.remove(group) }
        if id != selectedWorkspaceID {
            selectedWithoutRow = tileMode == .all && id.map { visibleWorkspaceOrder?().contains($0) == false } == true
        }
        selectedWorkspaceID = id
    }

    func pane(id: String) -> Pane? {
        for workspace in workspaces { if let pane = workspace.panes[id] { return pane } }
        return nil
    }

    // MARK: - Queries

    func listWorkspaces() -> [WorkspaceInfo] {
        workspaces.map { $0.info(selected: $0.id == selectedWorkspaceID, groupCollapsed: isCollapsed($0)) }
    }

    func workspaceInfo(id: String?) throws -> WorkspaceInfo {
        let workspace = try resolveWorkspace(id)
        return workspace.info(selected: workspace.id == selectedWorkspaceID, groupCollapsed: isCollapsed(workspace))
    }

    func listPanes(workspaceID: String? = nil) throws -> [PaneInfo] {
        try resolveWorkspace(workspaceID).paneInfos()
    }

    func paneInfo(id: String?) throws -> PaneInfo {
        let pane = try resolvePane(id)
        return pane.info(focused: workspace(id: pane.workspaceID)?.focusedPaneID == pane.id)
    }

    func workspaceID(forPane paneID: String) -> String? { pane(id: paneID)?.workspaceID }

    /// Result of the socket method `system.stats`.
    func statsSnapshot() -> StatsSnapshot {
        let limits = activeAgentLimits()
        return StatsSnapshot(system: systemStats, workspaces: workspaces.map {
            WorkspaceStats(id: $0.id, cpuPercent: $0.cpuPercent, memoryBytes: $0.memoryBytes)
        }, agentLimits: limits.isEmpty ? nil : limits, keepAwake: KeepAwakeManager.shared.status)
    }

    // MARK: - Workspaces

    /// Creates and selects a workspace with one terminal pane. `cwd` defaults to the home directory.
    /// With `select: false` (scheduled runs) it is added in the background: the selection and the keyboard stay where
    /// they are.
    @discardableResult
    func createWorkspace(title: String? = nil, cwd: String? = nil, command: String? = nil,
                         account: ClaudeAccount? = nil, select: Bool = true) -> WorkspaceInfo {
        let workspace = makeWorkspace()
        workspace.customTitle = title
        let directory = cwd.map { ($0 as NSString).expandingTildeInPath } ?? NSHomeDirectory()
        let pane = makePane(kind: .terminal, in: workspace, cwd: directory, command: command, url: nil, account: account)
        workspace.root = SplitNode(paneID: pane.id)
        workspace.focusedPaneID = pane.id
        workspace.workingDirectory = directory
        workspace.gitBranch = GitInfo.branch(at: directory)
        workspaces.append(workspace)
        guard select else {
            emit(.workspaces)
            return workspace.info(selected: false)
        }
        setSelectedWorkspace(workspace.id)
        emit(.workspaces)
        focusSelectedPaneView()
        return workspace.info(selected: true)
    }

    /// Creates and selects a workspace with one SSH pane, connected right away.
    @discardableResult
    func createSSHWorkspace(_ launch: SSHLaunch, title: String? = nil) throws -> WorkspaceInfo {
        let workspace = makeWorkspace()
        workspace.customTitle = title
        let pane = makeSSHPane(launch, in: workspace)
        workspace.root = SplitNode(paneID: pane.id)
        workspace.focusedPaneID = pane.id
        updateLocation(of: workspace, from: pane)
        workspaces.append(workspace)
        setSelectedWorkspace(workspace.id)
        try connectSSH(pane: pane, emitChange: false)
        emit(.workspaces)
        focusSelectedPaneView()
        return workspace.info(selected: true)
    }

    func selectWorkspace(id: String) throws {
        let workspace = try resolveWorkspace(id)
        guard workspace.id != selectedWorkspaceID else { return }
        setSelectedWorkspace(workspace.id)
        if isWindowKey, let pane = workspace.focusedPane { attentionSeen(pane) }
        emit(.workspaces)
        focusSelectedPaneView()
    }

    /// `closingState`: the workspace as it was before its last pane closed (`closePane`), to open it again.
    /// `keepsToReopen`: false for a state import that replaces every workspace (they would push out the person's own
    /// closings).
    func closeWorkspace(id: String?, closingState: SessionState.WorkspaceState? = nil,
                        keepsToReopen: Bool = true) throws {
        let workspace = try resolveWorkspace(id)
        guard let index = workspaces.firstIndex(where: { $0 === workspace }) else { return }
        // Kept to open again (File › Reopen Closed Workspace), read before its panes go.
        if keepsToReopen { noteClosedWorkspace(workspace, state: closingState ?? workspaceState(workspace)) }
        workspace.panes.values.forEach { noteClosed($0); $0.tearDown() }
        workspace.panes.removeAll()
        let tiled = tiledWorkspaceIDs
        workspaces.remove(at: index)
        normalizeGroups()  // a group left empty is gone, also its collapsed state
        workspaceDidClose(workspace.id)
        removeChangesFolder(workspaceID: workspace.id)
        if selectedWorkspaceID == workspace.id {
            // Stay in the tiled view when another tile is left: the next tile takes the keyboard.
            let next = TileSource.afterClosing(workspace.id, before: tiled, left: tiledWorkspaceIDs)
            setSelectedWorkspace(next ?? (workspaces.isEmpty ? nil : workspaces[min(index, workspaces.count - 1)].id))
        }
        updateDockBadge()
        emit(.workspaces)
        refocusSelectedPaneView()
    }

    func renameWorkspace(id: String?, title: String) throws {
        let workspace = try resolveWorkspace(id)
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        workspace.customTitle = trimmed.isEmpty ? nil : trimmed
        emit(.workspace(id: workspace.id))
    }

    /// Moves a workspace to `newIndex` of the order (`WorkspaceGrouping.move`: between two members of a group it
    /// joins it, beside its own group it stays in it, elsewhere it leaves it). The API's index and the compact rail.
    func moveWorkspace(id: String, to newIndex: Int) throws {
        guard workspaces.contains(where: { $0.id == id }) else {
            throw RPCError.notFound("workspace not found: \(id)")
        }
        let groups = Dictionary(uniqueKeysWithValues: workspaces.compactMap { w in w.group.map { (w.id, $0) } })
        let result = WorkspaceGrouping.move(id, to: newIndex, order: workspaces.map(\.id), groupOf: groups)
        let byID = Dictionary(uniqueKeysWithValues: workspaces.map { ($0.id, $0) })
        for workspace in workspaces { workspace.group = result.groupOf[workspace.id] }
        workspaces = result.order.compactMap { byID[$0] }
        normalizeGroups()
        emit(.workspaces)
    }

    /// The same workspaces in another order (AppController+Groups, which keeps groups together). No emit.
    func replaceWorkspaceOrder(_ ordered: [Workspace]) {
        guard ordered.count == workspaces.count, Set(ordered.map(\.id)) == Set(workspaces.map(\.id)) else { return }
        workspaces = ordered
    }

    /// Adds a workspace made elsewhere (a pane moved into a new one, AppController+PaneMove) at `index`. Without a
    /// group of its own, inside a group (between two members) it joins that group. No emit.
    func insertWorkspace(_ workspace: Workspace, at index: Int) {
        let index = max(0, min(index, workspaces.count))
        if workspace.group == nil, index > 0, let group = workspaces[index - 1].group, workspaces[safe: index]?.group == group {
            workspace.group = group
        }
        workspaces.insert(workspace, at: index)
        normalizeGroups()
    }

    /// Sets the sidebar notification text without lighting the ring.
    func setStatus(workspaceID: String?, text: String, level: NotificationLevel = .info) throws {
        let workspace = try resolveWorkspace(workspaceID)
        workspace.clearNotificationText()
        workspace.notificationText = text.isEmpty ? nil : text
        workspace.notificationLevel = text.isEmpty ? .info : level
        emit(.workspace(id: workspace.id))
    }

    // MARK: - Panes

    /// Splits `paneID` (default: focused pane) and focuses the new pane.
    /// New terminals start in the source pane's directory unless `cwd` is given. With `focus: false` the source
    /// pane keeps focus (scripts and agents opening a helper pane must not take the user's keyboard).
    /// `recordOpener` (API requests naming their pane): a pane split off a terminal pane remembers it as its opener
    /// (`Pane.openedBy`): the agent there may close it (#165), and read and type into it if it is a terminal (#171).
    @discardableResult
    func split(paneID: String? = nil, direction: SplitDirection, kind: PaneKind = .terminal,
               url: String? = nil, cwd: String? = nil, command: String? = nil, focus: Bool = true,
               ssh: SSHLaunch? = nil, file: PreviewTarget? = nil, account: ClaudeAccount? = nil,
               filesHost: String? = nil, recordOpener: Bool = false, asTab: Bool = false,
               profile: String?? = nil, keepsZoom: Bool = false) throws -> PaneInfo {
        let source = try resolvePane(paneID)
        if account != nil, kind != .terminal || ssh != nil || (source.ssh != nil && cwd == nil && command == nil) {
            throw RPCError.invalidParams("an account is for local terminal panes (its config directory is on this Mac)")
        }
        guard let workspace = workspace(id: source.workspaceID),
              let leaf = workspace.root?.leaf(for: source.id) else {
            throw RPCError.notFound("pane not found: \(source.id)")
        }
        // A plain terminal split of an SSH pane opens another connection to the same host, in its remote directory.
        var ssh = ssh
        if ssh == nil, kind == .terminal, cwd == nil, command == nil, let sourceSSH = source.ssh {
            ssh = (try? SSHLaunch(host: sourceSSH.launch.host, remoteCwd: source.workingDirectory)) ?? sourceSSH.launch
        }
        let pane: Pane
        if let ssh, kind == .terminal {
            pane = makeSSHPane(ssh, in: workspace)
            try connectSSH(pane: pane, emitChange: false)
        } else if let filesHost, kind == .files {
            pane = makeRemoteFilesPane(host: filesHost, path: cwd ?? "", in: workspace)
        } else {
            // Remote paths mean nothing here: local terminals split from an SSH pane start in the workspace's
            // local directory (else home).
            let localSource = source.ssh == nil && source.files?.isRemote != true ? source.workingDirectory : nil
            let localWorkspace = workspace.isRemote ? nil : workspace.workingDirectory
            let directory = cwd.map { ($0 as NSString).expandingTildeInPath } ?? localSource ?? localWorkspace ?? NSHomeDirectory()
            // A browser's login profile: as asked (`.some(nil)`: the shared data), else a source browser's. A terminal's
            // profile is only for pages opened from it by command (`openBrowser`); a new terminal starts with the shared
            // data: each session picks its own.
            // Nobody chose one, and not split from a browser: the one the workspace uses (`defaultBrowserProfile`).
            var browserProfile: String? = kind == .browser ? (profile ?? source.browser?.profile) : nil
            if kind == .browser, profile == nil, source.browser == nil {
                browserProfile = defaultBrowserProfile(for: workspace.id)
            }
            pane = makePane(kind: kind, in: workspace, cwd: directory, command: command, url: url, file: file, account: account,
                            profile: browserProfile)
        }
        if recordOpener, source.kind == .terminal { pane.openedBy = source.id }
        // `keepsZoom`: a tab opened in the background for the console's Start leaves the layout as it is.
        if !keepsZoom { workspace.zoomedPaneID = nil }
        if asTab {
            // Without focus, a group whose tab has the keyboard gets it in the background.
            let keyboardHere = !focus && workspace.focusedPaneID.map(leaf.tabs.contains) == true
            leaf.addTab(pane.id, after: source.id, select: !keyboardHere)
        } else {
            leaf.split(axis: direction.axis, newPaneID: pane.id)
        }
        guard focus else {
            emit(.workspace(id: workspace.id))
            return pane.info(focused: false)
        }
        applyFocus(pane, in: workspace)
        emit(.workspace(id: workspace.id))
        if workspace.id == selectedWorkspaceID { pane.focus() }
        return pane.info(focused: true)
    }

    /// Focuses a pane, selecting its workspace if needed. Clears its attention ring.
    func focusPane(id: String) throws {
        let pane = try resolvePane(id)
        guard let workspace = workspace(id: pane.workspaceID) else { return }
        let changedWorkspace = workspace.id != selectedWorkspaceID
        setSelectedWorkspace(workspace.id)
        applyFocus(pane, in: workspace)
        attentionSeen(pane)
        emit(changedWorkspace ? .workspaces : .workspace(id: workspace.id))
        pane.focus()
    }

    /// Closes a pane; the split tree collapses. Closing the last pane closes the workspace. With `openedBy`, only a
    /// pane opened from that terminal pane (`Pane.openedBy`; `cmds mcp` close_pane, #165). `refocus` false: the keys
    /// stay where they are (a pane closed by itself while you type elsewhere, as the console's Start that ran out of
    /// time; the content area still keeps them when they were in it).
    func closePane(id: String?, openedBy: String? = nil, refocus: Bool = true) throws {
        let pane = try resolvePane(id)
        if let openedBy, pane.openedBy != openedBy {
            throw RPCError.invalidParams("pane \(pane.id) was not opened from pane \(openedBy)")
        }
        guard let workspace = workspace(id: pane.workspaceID), let root = workspace.root else { return }
        let next = nextFocus(afterRemoving: pane.id, from: workspace)
        // The workspace closes with its last pane: read as it is, to open it again.
        let closingState = workspace.panes.count == 1 ? workspaceState(workspace) : nil
        noteClosed(pane)
        pane.tearDown()
        workspace.panes[pane.id] = nil
        workspace.root = SplitNode.removing(pane.id, from: root)
        if workspace.zoomedPaneID == pane.id { workspace.zoomedPaneID = nil }
        updateDockBadge()
        guard workspace.root != nil else {
            try closeWorkspace(id: workspace.id, closingState: closingState)
            return
        }
        if workspace.focusedPaneID == pane.id, let next = next() { applyFocus(next, in: workspace) }
        emit(.workspace(id: workspace.id))
        if refocus, workspace.id == selectedWorkspaceID { refocusSelectedPaneView() }
    }

    /// With `openedBy` (`cmds mcp` terminal_send, #171): only into a pane opened from that terminal pane.
    /// `caller`: the pane an agent or script sends from (its CLI's CMDS_PANE_ID, MCP's terminal); nil for cmds itself
    /// and a terminal outside cmds. A caller cannot type into another pane while it asks something only the person
    /// answers (#858): a guard against an agent answering a permission prompt by mistake, not a boundary (a process
    /// that hides its pane is not stopped).
    /// `peer`: the calling process (the socket's peer, #965). When it runs in an agent's pane, the call is that agent's
    /// whatever `caller` says: leaving out CMDS_PANE_ID, or declaring the target's own pane, does not get it past.
    /// `gate`: the text comes from outside (`pane.send_text`, #1305): it stays out of a conversion in progress, and of an
    /// agent's question or dialog unless `answer`; with `ifEmpty` it goes only into an empty input nobody types in.
    func sendText(paneID: String?, text: String, openedBy: String? = nil, caller: String? = nil, peer: pid_t? = nil,
                  gate: (ifEmpty: Bool, answer: Bool)? = nil) throws {
        try checkOpener(paneID, openedBy)
        let terminal = try terminal(for: paneID)
        let target = try resolvePane(paneID)
        let live = terminal.liveScreenText() ?? terminal.visibleText()
        // MCP is always an agent. Otherwise the process that really calls decides first: one running in an agent's
        // pane is that agent, whatever pane it declares; only when it runs in none does the declared pane count,
        // and then only when that pane runs an agent (a person's `cmds send` in a shell is theirs).
        // Asked only when the answer decides: a late one (#1301) refuses, it does not count as "no agent".
        func agentCaller(unreported: Bool = false) throws -> String? {
            if let openedBy { return openedBy }
            let running = peer.map { agentPaneInTime(runningProcess: $0, unreported: unreported) }
            if let pane = running?.pane { return pane.id }
            if running?.late == true { throw RPCError(code: 409, message: PaneSendGate.Refusal.late.message) }
            if let caller, pane(id: caller)?.agentUsage != nil { return caller }
            return nil
        }
        // The live rows: a view scrolled back over old output does not show the prompt that waits (#965).
        if AgentPromptOptions.asksThePerson(screen: live), let from = try agentCaller(), target.id != from {
            throw RPCError(code: 409, message: PaneSendGate.Refusal.question.message)
        }
        let now = Date()
        if let gate {
            // In a shell or a program only a conversion keeps ordinary text out: what is on screen does not matter.
            let front = gate.ifEmpty ? .agent : target.inputForeground(terminal, now: now).foreground
            var input = front == .shell || front == .other ? (state: .unknown, personTyping: false) : target.inputState(terminal, live: live, now: now)
            if gate.ifEmpty, now.timeIntervalSince(target.textSentAt) < PaneSendGate.sentTextSettles { input.state = .unknown }
            let answers = try PaneSendGate.mayAnswer(asked: gate.answer, byAgent: gate.answer && agentCaller(unreported: true) != nil,
                                                 opener: openedBy != nil, text: text)
            if let refusal = PaneSendGate.refusal(state: input.state, composing: target.isConverting(terminal, now: now),
                                                  personTyping: input.personTyping, ifEmpty: gate.ifEmpty, answer: answers) {
                throw RPCError(code: 409, message: refusal.message)
            }
        }
        target.textSentAt = now
        terminal.sendText(text)
    }

    /// The pane running an agent whose terminal `pid` runs in (a process started from that agent, its shell commands).
    func agentPane(runningProcess pid: pid_t) -> Pane? { agentPaneInTime(runningProcess: pid, unreported: false).pane }

    /// `agentPane`; `late`: none was found, but a late answer of macOS may hide it (#1301).
    /// `unreported`: also one whose agent has not reported to cmds.
    func agentPaneInTime(runningProcess pid: pid_t, unreported: Bool) -> (pane: Pane?, late: Bool) {
        var late = false
        for pane in workspaces.flatMap(\.orderedPanes) where pane.kind == .terminal && (unreported || pane.agentUsage != nil) {
            switch PaneProcessProbe.runsInTime(pid, inTerminalOf: pane) {
            case false?: continue
            case nil: late = true
            case true?: // it runs in no other pane
                if pane.agentUsage != nil { return (pane, false) }
                guard let agent = pane.agentInFrontInTime else { return (nil, true) }
                return (agent ? pane : nil, false)
            }
        }
        return (nil, late)
    }

    /// An instruction or reply for an agent as one paste, line breaks inside it (`TerminalSurface.pastePrompt`); the
    /// caller presses Return after it. `sendText` would take each line break as Return (#765).
    func pastePrompt(paneID: String?, text: String) throws {
        try terminal(for: paneID).pastePrompt(text)
    }

    /// Text as one paste, as given (the phone's multi-line input, `PhoneInputText`).
    func pasteText(paneID: String?, text: String) throws {
        try terminal(for: paneID).pasteText(text)
    }

    /// `pane.wait_command`: the next command to finish in a terminal pane after the `after`-th (default: the last one
    /// finished so far, so a command running now), as `FinishedCommand` JSON, or `{timedOut: true}` after `timeout`.
    /// With `openedBy` (MCP terminal_wait) only a pane opened from that terminal.
    func waitForCommand(paneID: String?, after: Int?, timeout: TimeInterval, openedBy: String?) async throws -> JSONValue {
        // `exit 3` closes the pane before the wait arrives: answer with the shell's code, not "pane not found" (#835).
        if let paneID, pane(id: paneID) == nil,
           let ended = closedPanes.shellExit(paneID, after: after, openedBy: openedBy) {
            return try JSONValue.from(ended)
        }
        try checkOpener(paneID, openedBy)
        let pane = try resolvePane(paneID)
        guard pane.terminal != nil else { throw RPCError.invalidParams("pane \(pane.id) is not a terminal") }
        let since = after ?? pane.lastCommand?.seq ?? 0
        guard let finished = await pane.waitForCommand(after: since, timeout: timeout) else {
            if pane.isClosing { throw RPCError.notFound("pane \(pane.id) closed") }
            return .object(["timedOut": .bool(true), "seq": .number(Double(pane.lastCommand?.seq ?? 0))])
        }
        return try JSONValue.from(finished)
    }

    /// `browser.upload_folder` (#1041): a private folder for files over `BrowserUpload.maxBytes`, for a browser pane
    /// `openedBy`'s terminal opened.
    func browserUploadFolder(paneID: String, openedBy: String) throws -> JSONValue {
        let pane = try resolvePane(paneID)
        guard pane.id != openedBy, pane.openedBy == openedBy, resolvePaneIfTerminal(openedBy), pane.browser != nil else {
            throw RPCError(code: 403, message: "pane \(pane.id) was not opened from terminal pane \(openedBy): files go only to a browser pane your terminal opened")
        }
        let (id, url) = try BrowserUploadStaging.prepare(pane: pane.id, opener: openedBy)
        return ["id": .string(id), "path": .string(url.path)]
    }

    /// `browser.upload`: only into a browser pane `openedBy`'s terminal opened; noted in `<support dir>/uploads.log` and
    /// shown in the workspace's sidebar text (file names, sizes, the page's origin).
    func browserUpload(paneID: String, _ action: BrowserPageAction, openedBy: String) async throws -> JSONValue {
        guard case .upload(_, let files, _) = action else { throw RPCError.invalidParams("not an upload") }
        let pane = try resolvePane(paneID)
        guard pane.id != openedBy, pane.openedBy == openedBy, resolvePaneIfTerminal(openedBy) else {
            throw RPCError(code: 403, message: "pane \(pane.id) was not opened from terminal pane \(openedBy): files go only to a browser pane your terminal opened (open the page with browser_open, in the same login profile, and upload there)")
        }
        // Staged files (#1041): only from the folder handed out for this pane and terminal; unused on failure, it goes.
        let staging = files.first?.staging
        if let staging, !BrowserUploadStaging.isPending(staging, pane: pane.id, opener: openedBy) {
            throw RPCError.invalidParams("the staging folder was not handed out for this pane, was used already, or expired: ask for a new one")
        }
        // The page the files are given to (a click may then navigate elsewhere).
        let origin = browser(of: pane)?.currentURL.flatMap(Self.origin(of:)) ?? "(no page)"
        let result: JSONValue
        do {
            result = try await browserPageAction(paneID: paneID, action)
        } catch {
            if let staging { BrowserUploadStaging.discard(staging, pane: pane.id, opener: openedBy) }
            throw error
        }
        let names = files.map { "\($0.name) (\(ByteCountFormatter.string(fromByteCount: Int64($0.size), countStyle: .file)))" }
        noteUpload(files, origin: origin, pane: pane.id, opener: openedBy)
        let text = String(localized: "Uploaded \(names.joined(separator: ", ")) to \(origin)",
                          comment: "sidebar status after an agent gave files to a page; arguments: file names with sizes, the page's origin")
        try? setStatus(workspaceID: pane.workspaceID, text: text, level: .warning)
        return result
    }

    /// `browser.sign_in` (#510): an agent signs in with a saved password, only in a browser pane `openedBy`'s terminal
    /// opened, after the user allows it and confirms with Touch ID (BrowserPane.agentSignIn). Every request is noted in
    /// `<support dir>/signins.log` and the sidebar; the password is never returned.
    /// `caller`: `openedBy` when cmds saw itself that the request comes from that terminal.
    func browserSignIn(paneID: String, openedBy: String?, caller: String? = nil) async throws -> JSONValue {
        let pane = try resolvePane(paneID)
        if let done = try await standingSignIn(pane, opener: openedBy, caller: caller) { return done }
        guard let openedBy else {
            throw RPCError(code: 403, message: "browser.sign_in needs openedBy (the terminal pane that opened the browser pane), unless the user allowed this page with Confirm Password Without Asking… in the pane's key button, also for programs outside cmds' terminals")
        }
        guard pane.id != openedBy, pane.openedBy == openedBy, resolvePaneIfTerminal(openedBy) else {
            let message = "pane \(pane.id) was not opened from terminal pane \(openedBy): sign in only in a browser pane your terminal opened"
            noteSignIn(origin: pane.browser?.currentURL.flatMap(Self.origin(of:)) ?? "(no page)", outcome: "refused: \(message)",
                       pane: pane.id, opener: openedBy)
            throw RPCError(code: 403, message: message)
        }
        guard let browser = pane.browser else { throw RPCError.invalidParams("pane \(pane.id) is not a browser pane") }
        let terminal = self.pane(id: openedBy).map { $0.title.isEmpty ? openedBy : $0.title } ?? openedBy
        let requester = String(localized: "The agent in “\(terminal)”", comment: "browser_sign_in sheet: who asks; argument: the terminal's title")
        let origin = browser.currentURL.flatMap(Self.origin(of:)) ?? "(no page)"
        do {
            let result = try await browser.whileAgentWorks { try await browser.agentSignIn(requester: requester) }
            noteSignIn(origin: result.site.origin, outcome: result.movedOn ? "submitted" : "submitted, the page did not move on", pane: pane.id, opener: openedBy)
            let text = String(localized: "An agent signed in to \(result.site.display) with a saved password",
                              comment: "sidebar status after browser_sign_in; argument: the site")
            try? setStatus(workspaceID: pane.workspaceID, text: text, level: .warning)
            return ["site": .string(result.site.origin), "submitted": .bool(result.submitted), "emptied": .bool(!result.movedOn)]
        } catch let error as RPCError {
            noteSignIn(origin: origin, outcome: "refused: \(error.message)", pane: pane.id, opener: openedBy)
            throw error
        }
    }

    /// Where the user allowed it once (#1342, `StandingSignIns`): cmds answers "Confirm your password" on a page of its own; the caller loads the pane
    /// again. Nil: not allowed there, or it takes a person and one can be asked, so the user is asked as before.
    private func standingSignIn(_ pane: Pane, opener: String?, caller: String?) async throws -> JSONValue? {
        guard let browser = pane.browser else { return nil }
        let origin = browser.currentURL.flatMap(Self.origin(of:)) ?? "(no page)", from = opener ?? "(outside)"
        let request = StandingSignIn.Request(page: browser.currentURL, profile: browser.profile.flatMap(BrowserProfiles.storeID(of:)), workspace: workspace(id: pane.workspaceID)?.standingSignInID,
                                             fromTerminal: caller.flatMap { self.pane(id: $0) }?.workspaceID == pane.workspaceID)
        do {
            switch try await StandingSignIns.shared.signIn(request, userAgent: browser.webView.customUserAgent) {
            case nil: return nil
            case .notNeeded(let entry)?:
                noteSignIn(origin: origin, outcome: "without asking: not needed", pane: pane.id, opener: from)
                return ["site": .string(entry.site.origin), "submitted": .bool(false), "emptied": .bool(false), "standing": .string("notNeeded")]
            case .done(let entry, let first)?:
                noteSignIn(origin: origin, outcome: "password confirmed without asking", pane: pane.id, opener: from)
                if first {
                    raiseAttention(pane: pane, title: nil, body: String(localized: "cmds confirmed your password at \(entry.site.display) without asking, as you allowed. You are not told each time from now on: Settings › Browser shows the last use.", comment: "notification (#1342); argument: the site"))
                }
                return ["site": .string(entry.site.origin), "submitted": .bool(true), "emptied": .bool(false), "standing": .string("done")]
            case .sent(let entry, let first, let stopped)?:
                if stopped { noteUnsureSignIn(entry, pane: pane) }
                noteSignIn(origin: origin, outcome: "password sent without asking, not known whether it got through", pane: pane.id, opener: from)
                if first {
                    raiseAttention(pane: pane, title: nil, body: String(localized: "cmds sent your password at \(entry.site.display) without asking, as you allowed. The site does not ask any more, but cmds could not check that it got through. You are not told each time from now on: Settings › Browser shows the last use.", comment: "notification (#1342); argument: the site"))
                }
                return ["site": .string(entry.site.origin), "submitted": .bool(true), "emptied": .bool(false), "standing": .string("sent")]
            }
        } catch {
            noteSignIn(origin: origin, outcome: "without asking: \(error.message)", pane: pane.id, opener: from)
            if let entry = error.stopped {
                raiseAttention(pane: pane, title: nil, body: String(localized: "cmds could not confirm your password at \(entry.site.display) and has stopped. Check first that you can confirm it there yourself, then resume it in Settings › Browser.", comment: "notification (#1342); argument: the site"), level: .warning)
            }
            if let entry = error.unsure { noteUnsureSignIn(entry, pane: pane) }
            if let entry = error.firstSent {
                raiseAttention(pane: pane, title: nil, body: String(localized: "cmds sent your password at \(entry.site.display) without asking, as you allowed, but the site may still ask here. You are not told each time from now on: Settings › Browser shows the last use.", comment: "notification (#1342); argument: the site"))
            }
            if error.canAsk, let opener, pane.id != opener, pane.openedBy == opener, resolvePaneIfTerminal(opener) { return nil }
            throw RPCError(code: 409, message: error.message)
        }
    }

    private func noteUnsureSignIn(_ entry: StandingSignIn, pane: Pane) {
        raiseAttention(pane: pane, title: nil, body: String(localized: "cmds sent your password at \(entry.site.display) three times in a row without seeing whether it got through, and has stopped. Check there yourself, then resume it in Settings › Browser.", comment: "notification (#1342); argument: the site"), level: .warning)
    }

    /// One line per request: time, origin, outcome, browser pane, terminal pane (0600, beside the session).
    private func noteSignIn(origin: String, outcome: String, pane: String, opener: String) {
        let url = CmdsEnv.supportDirectoryURL().appendingPathComponent("signins.log")
        let line = "\(ISO8601DateFormatter().string(from: Date()))\t\(origin)\t\(outcome)\t\(pane)\t\(opener)\n"
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            FileManager.default.createFile(atPath: url.path, contents: Data(line.utf8), attributes: [.posixPermissions: 0o600])
        }
        uploadLog.info("agent sign-in at \(origin, privacy: .public) in \(pane, privacy: .public) from \(opener, privacy: .public): \(outcome, privacy: .public)")
    }

    private func resolvePaneIfTerminal(_ id: String) -> Bool { pane(id: id)?.kind == .terminal }

    private func browser(of pane: Pane) -> BrowserPane? { pane.browser }

    /// `https://note.com`, `http://localhost:5173`.
    static func origin(of url: URL) -> String? {
        guard let scheme = url.scheme, let host = url.host else { return url.scheme.map { "\($0):" } }
        return "\(scheme)://\(host)" + (url.port.map { ":\($0)" } ?? "")
    }

    /// One line per file: time, origin, file name, bytes, browser pane, terminal pane (0600, kept beside the session).
    private func noteUpload(_ files: [BrowserUpload.File], origin: String, pane: String, opener: String) {
        let url = CmdsEnv.supportDirectoryURL().appendingPathComponent("uploads.log")
        let time = ISO8601DateFormatter().string(from: Date())
        let lines = files.map { "\(time)\t\(origin)\t\($0.name)\t\($0.size)\t\(pane)\t\(opener)\n" }.joined()
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(lines.utf8))
            try? handle.close()
        } else {
            FileManager.default.createFile(atPath: url.path, contents: Data(lines.utf8), attributes: [.posixPermissions: 0o600])
        }
        uploadLog.info("upload of \(files.count) file(s) to \(origin, privacy: .public) in \(pane, privacy: .public) from \(opener, privacy: .public)")
    }

    /// `openedBy` given: the pane must have been opened from that pane (`Pane.openedBy`), never be it.
    private func checkOpener(_ paneID: String?, _ openedBy: String?) throws {
        guard let openedBy else { return }
        let pane = try resolvePane(paneID)
        guard pane.id != openedBy, pane.openedBy == openedBy else {
            throw RPCError.invalidParams("pane \(pane.id) was not opened from pane \(openedBy)")
        }
    }

    /// Like `sendText`, but printable text arrives as keystrokes rather than a paste.
    func typeText(paneID: String?, text: String) throws {
        try terminal(for: paneID).typeText(text)
    }

    /// Visible screen text, or scrollback + screen capped to `scrollback` lines.
    /// With `openedBy` (`cmds mcp` terminal_read, #171): only a pane opened from that terminal pane.
    func readText(paneID: String?, scrollback: Int? = nil, openedBy: String? = nil) throws -> String {
        try checkOpener(paneID, openedBy)
        let terminal = try terminal(for: paneID)
        if let scrollback { return terminal.scrollbackText(maxLines: scrollback) }
        return terminal.visibleText()
    }

    /// Rows above the screen (#969): 0 on the alternate screen (Claude Code, vim, less keep none) or before anything
    /// scrolled off; nil when the engine cannot tell.
    func historyRowCount(paneID: String?) throws -> Int? {
        try terminal(for: paneID).scrollbar().map { max(0, $0.total - $0.rows) }
    }

    /// `pane.export` and Pane › Export Scrollback… (#253): the pane's whole scrollback and screen, as plain text or
    /// with `ansi` colours, into a new file at `path` (absolute; an existing one only with `force`) with mode 0600.
    /// Read in chunks of rows (`ScrollbackExport.Job`) with the main actor free between them, written beside the target
    /// and moved into place at the end, so a failure leaves no partial file. Returns `{path, rows, lost, bytes}`.
    func exportScrollback(paneID: String?, path: String, ansi: Bool, force: Bool) async throws -> JSONValue {
        let terminal = try terminal(for: paneID)
        let target = try ScrollbackExport.validatedPath(path, force: force)
        guard let scrollbar = terminal.scrollbar() else { throw ScrollbackExport.cannotReadTerminal }
        let writer = try PrivateFileWriter(path: target, force: force)
        var job = ScrollbackExport.Job(scrollbar: scrollbar, ansi: ansi)
        do {
            while !job.isDone {
                try writer.write(try job.step(scrollbar: terminal.scrollbar()) { terminal.screenText($0, ansi: $1) })
                await Task.yield()  // input, drawing and other requests go on between chunks
            }
            try writer.finish()
        } catch {
            writer.cancel()
            throw error
        }
        return ["path": .string(target), "rows": .number(Double(job.rowsWritten)), "lost": .number(Double(job.lost)),
                "bytes": .number(Double(writer.bytes))]
    }

    /// Up to `maxRows` rows above the pane's visible screen, oldest first; nil when output got in the way
    /// (`TerminalSurface.historyRows`).
    func historyRows(paneID: String?, maxRows: Int) throws -> [String]? {
        try terminal(for: paneID).historyRows(maxRows: maxRows)
    }

    /// `historyRows` with each row's style runs (`TerminalSurface.historyStyledRows`).
    func historyStyledRows(paneID: String?, maxRows: Int) throws -> [StyledRow]? {
        try terminal(for: paneID).historyStyledRows(maxRows: maxRows)
    }

    /// Where the pane's visible screen is in its whole screen (`TerminalSurface.scrollbar`).
    func scrollbar(paneID: String?) throws -> TerminalScrollbar? {
        try terminal(for: paneID).scrollbar()
    }

    /// Visible screen with its grid size and cursor, read back to back. `styled`: the rows' colours and attributes too
    /// (`TerminalSurface.visibleStyledRows`; nil when the engine cannot read them), with the text read along with them.
    func screenState(paneID: String?, styled: Bool = false) throws
        -> (text: String, styles: [[StyleRun]]?, grid: (rows: Int, cols: Int)?, cursor: (row: Int, col: Int)?) {
        let terminal = try terminal(for: paneID)
        if styled, let rows = terminal.visibleStyledRows() {
            return (rows.map(\.text).joined(separator: "\n"), rows.map(\.runs), terminal.gridSize,
                    terminal.cursorPosition)
        }
        return (terminal.visibleText(), nil, terminal.gridSize, terminal.cursorPosition)
    }

    /// Lights the pane's ring (unless it is the focused pane in the key window), updates the sidebar
    /// text and posts a macOS notification while the app is inactive.
    func notify(paneID: String?, title: String?, body: String, level: NotificationLevel = .info) throws {
        raiseAttention(pane: try resolvePane(paneID), title: title, body: body, level: level)
    }

    func toggleZoom(paneID: String? = nil) throws {
        let pane = try resolvePane(paneID)
        guard let workspace = workspace(id: pane.workspaceID) else { return }
        workspace.zoomedPaneID = workspace.zoomedPaneID == nil && workspace.showsSeveralPanes ? pane.id : nil
        applyFocus(pane, in: workspace)
        emit(.workspace(id: workspace.id))
        if workspace.id == selectedWorkspaceID { pane.focus() }
    }

    // MARK: - Preview

    /// `pane.open_file`: shows a local file in a preview pane split off `paneID` (default: focused pane). When
    /// `paneID` is a preview pane, the file replaces what it shows instead. `path` must be absolute and an existing
    /// file (the CLI resolves relative paths against its cwd).
    @discardableResult
    func openFile(paneID: String? = nil, path: String, direction: SplitDirection = .right, focus: Bool = true,
                  format: PreviewFormat? = nil, recordOpener: Bool = false) throws -> PaneInfo {
        let target = try PreviewTarget.checked(path: path, format: format)
        let source = try resolvePane(paneID)
        // A file replaces a file and issues replace issues (#1119); a file opened from an issues pane, or issues from a
        // file's preview, get a pane of their own.
        if let preview = source.preview, (preview.format == .issues) == (target.format == .issues) {
            preview.open(path: target.path, format: target.format)
            if focus { try focusPane(id: source.id) }
            return try paneInfo(id: source.id)
        }
        return try split(paneID: source.id, direction: direction, kind: .preview, focus: focus, file: target,
                         recordOpener: recordOpener)
    }

    /// ⌘-click on a file path in a terminal (or Space in a files pane): shows it in the workspace's preview pane if it
    /// has one, else in a new preview split to the right. The pane keeps the keyboard, but not with `focus` (Find in Project).
    func openFileFromTerminal(_ pane: Pane, path: String, line: Int? = nil, column: Int? = nil, focus: Bool = false) {
        guard let workspace = workspace(id: pane.workspaceID) else { return }
        // A preview on screen, else one in the background of another place (brought to the front); never a tab of
        // the terminal's own group, which would hide the terminal.
        let ownGroup = workspace.root?.leaf(for: pane.id)?.tabs ?? [pane.id]
        // Not an issues pane (#1119): a file never replaces a repository's issues.
        func showsFiles(_ pane: Pane) -> Bool { pane.kind == .preview && pane.preview?.format != .issues }
        let existing = workspace.visiblePanes.first(where: showsFiles)
            ?? workspace.orderedPanes.first { showsFiles($0) && !ownGroup.contains($0.id) }
        do {
            let shown = try openFile(paneID: existing?.id ?? pane.id, path: path, focus: false)
            // The path as it was opened (`/private/tmp` is `/tmp` there).
            if let line, let preview = self.pane(id: shown.id)?.preview { preview.go(to: FileReference(path: preview.path, line: line, column: column)) }
            if let existing, workspace.root?.leaf(for: existing.id)?.selectTab(existing.id) == true {
                emit(.workspace(id: workspace.id))
            }
            if focus { try focusPane(id: shown.id) }
        } catch {
            NSSound.beep()
        }
    }

    /// The folder whose repository's issues File › New Issues Pane shows, and that Find in Project searches (#1368), for `pane` (#1119): a terminal's working
    /// directory, a files pane's folder, a preview's file's folder (an issues list's own), else the workspace's folder.
    /// Nil on an SSH host.
    func issuesFolder(for pane: Pane) -> String? {
        if let preview = pane.preview {
            return preview.format == .issues ? preview.path : (preview.path as NSString).deletingLastPathComponent
        }
        if let files = pane.files { return files.host == nil ? files.folder : nil }
        // The folder is on the server (the workspace's own folder would be another one).
        if pane.ssh != nil { return nil }
        if let directory = pane.workingDirectory { return directory }
        return workspace(id: pane.workspaceID)?.localWorkingDirectory
    }

    /// The file shown in a preview pane (for the phone's `requestFile`; never a path from the request).
    func previewFile(paneID: String) throws -> String {
        let pane = try resolvePane(paneID)
        guard let preview = pane.preview else { throw RPCError.invalidParams("pane \(pane.id) is not a preview pane") }
        guard preview.format != .issues else { throw RPCError.invalidParams("pane \(pane.id) shows a repository's issues, not a file") }
        guard preview.fileExists else { throw RPCError.notFound("file not found: \(preview.fileName)") }
        return preview.path
    }

    /// Where a files pane is and whether it shows hidden files: what a paired phone may browse in it (sync
    /// `requestListing`, `requestFile` with a path; #26 phase 4). Throws for a pane that is not a files pane.
    func filesPaneFolder(paneID: String) throws -> (location: FileLocation, showHidden: Bool) {
        let pane = try resolvePane(paneID)
        guard let files = pane.files else { throw RPCError.invalidParams("pane \(pane.id) is not a files pane") }
        return (files.location, files.showHidden)
    }

    // MARK: - UI commands

    func selectWorkspace(at index: Int) {
        guard workspaces.indices.contains(index) else { return }
        try? selectWorkspace(id: workspaces[index].id)
    }

    /// The pane a click on the workspace goes to instead of its focused one: it asks the person something (#1355).
    func paneThatAsks(in workspace: Workspace) -> String? {
        WaitingPaneChoice.pane(of: workspace.orderedPanes.map {
            .init(id: $0.id, asks: $0.agentActivity == .needsInput || $0.attentionKind == .question, since: $0.attention ? $0.attentionDate : nil)
        }, focused: workspace.focusedPaneID)
    }

    /// ⌘1–9: the workspace; pressed again, its pane that asks something (`WaitingPaneChoice`).
    func workspaceNumberPressed(_ index: Int, isRepeat: Bool) {
        guard let workspace = workspaces[safe: index] else { return }
        switch WaitingPaneChoice.numberPressed(isSelected: workspace.id == selectedWorkspaceID, isRepeat: isRepeat) {
        case .select: selectWorkspace(at: index)
        case .goToWaiting: if let id = paneThatAsks(in: workspace) { try? focusPane(id: id) }
        case .nothing: break
        }
    }

    func selectAdjacentWorkspace(offset: Int) {
        guard !workspaces.isEmpty else { return }
        let current = workspaces.firstIndex { $0.id == selectedWorkspaceID } ?? 0
        let count = workspaces.count
        selectWorkspace(at: ((current + offset) % count + count) % count)
    }

    /// ⇧⌘U: the next pane that calls, questions first (`AttentionTour`, #1358).
    func jumpToNextAttention() {
        let calls = workspaces.flatMap(\.orderedPanes).compactMap { pane in
            pane.attentionKind.map { AttentionTour.Call(pane: pane.id, kind: $0, since: pane.attentionDate ?? .distantPast) }
        }
        if let next = attentionTour.next(calls, focused: focusedPane?.id) { try? focusPane(id: next) }
    }

    var attentionCount: Int { workspaces.reduce(0) { $0 + $1.panes.values.filter(\.attention).count } }

    /// Called when the window becomes key / the app becomes active: the visible focused pane is "seen".
    func windowDidBecomeKey() {
        guard !operationsShown else { return }  // no pane is seen (#1488)
        focusedPane?.failureBehindQuestion = nil
        if let pane = focusedPane, pane.attentionKind?.endsWhenSeen == true {
            clearAttention(pane)
            emit(.workspace(id: pane.workspaceID))
        }
    }

    // MARK: - Pane callbacks

    func paneDidBecomeFocused(_ pane: Pane) {
        guard !operationsShown else { return }  // nobody clicks or types behind the operations view (#1488)
        guard let workspace = workspace(id: pane.workspaceID), !pane.isClosing else { return }
        guard workspace.focusedPaneID != pane.id || pane.attentionKind?.endsWhenSeen == true || workspace.id != selectedWorkspaceID else { return }
        let changedWorkspace = workspace.id != selectedWorkspaceID
        setSelectedWorkspace(workspace.id)
        applyFocus(pane, in: workspace)
        attentionSeen(pane)
        emit(changedWorkspace ? .workspaces : .workspace(id: workspace.id))
    }

    func paneDidChange(_ pane: Pane) {
        emit(.pane(workspaceID: pane.workspaceID, paneID: pane.id))
    }

    func paneDidChangeWorkingDirectory(_ pane: Pane) {
        guard let workspace = workspace(id: pane.workspaceID) else { return }
        followTerminal(pane, in: workspace)
        if workspace.focusedPaneID == pane.id, pane.workingDirectory != nil {
            updateLocation(of: workspace, from: pane)
            emit(.workspace(id: workspace.id))
        }
        emit(.pane(workspaceID: workspace.id, paneID: pane.id))
    }

    /// Applies a resource-usage sample (from the same background scan). Workspaces missing from `usage`
    /// had no live process. `system` is nil until the sampler has two readings. `processes`: every process started
    /// from our terminals (#193).
    func applyResourceUsage(_ usage: [String: ResourceUsage], system: SystemSample?, processes: [ScannedProcess] = []) {
        PerfProbe.measure("usage.apply") {
            for workspace in workspaces { workspace.applyUsage(usage[workspace.id]) }
            scannedProcesses = processes
            if let system {
                systemSample = system
                systemStats = system.stats
                checkMemoryPressure(system)
            }
        }
        PerfProbe.measure("usage.send") { usageSubject.send() }
    }

    // MARK: - Session

    func sessionState() -> SessionState {
        let states = workspaces.compactMap(workspaceState)
        var state = SessionState(workspaces: states, selectedIndex: workspaces.firstIndex { $0.id == selectedWorkspaceID })
        let groups = Set(workspaces.compactMap(\.group))
        let collapsed = collapsedGroups.filter(groups.contains).sorted()
        state.collapsedGroups = collapsed.isEmpty ? nil : collapsed
        state.tagSessions = tagSessions.isEmpty ? nil : SessionState.TagSessions(tagSessions)
        saveTiling(into: &state, savedWorkspaces: workspaces.filter { $0.root != nil })
        return state
    }

    /// One workspace as the session file keeps it (layout, folders, agent sessions, accounts, tags…); nil without
    /// panes. Also what a closed workspace opens again from (`closedWorkspaces`, #1118).
    func workspaceState(_ workspace: Workspace) -> SessionState.WorkspaceState? {
        func node(_ split: SplitNode, in workspace: Workspace) -> SessionState.Node {
            switch split.content {
            case .leaf(let id):
                // A tab group as even columns (older versions read that); `tabGroups` stacks them again.
                guard split.isTabGroup else { return paneNode(id, in: workspace) }
                return SplitNode.evenColumns(split.tabs.map { paneNode($0, in: workspace) }) { ratio, first, second in
                    .split(axis: .horizontal, ratio: ratio, first: first, second: second)
                } ?? paneNode(id, in: workspace)
            case .split(let axis, let first, let second):
                return .split(axis: axis, ratio: split.ratio, first: node(first, in: workspace), second: node(second, in: workspace))
            }
        }
        func paneNode(_ id: String, in workspace: Workspace) -> SessionState.Node {
            let pane = workspace.panes[id]
            if pane?.kind == .browser {
                let emulation = pane?.browser?.emulation
                return .browser(url: pane?.url, emulation: emulation?.isDefault == false ? emulation : nil,
                                responsive: pane?.browser?.responsive)
            }
            if pane?.kind == .mail { return .browser(url: nil, emulation: nil, responsive: nil) }  // `paneMails`
            if let preview = pane?.preview { return .preview(path: preview.path, format: preview.forcedFormat?.rawValue) }
            if let files = pane?.files {
                return .files(path: files.folder, showHidden: files.showHidden ? true : nil,
                              follow: files.followsTerminal ? true : nil, host: files.host, tree: files.treeRoot)
            }
            if let pane, let ssh = pane.ssh {
                let cwd = (try? SSHLaunch.validateRemoteCwd(pane.workingDirectory)) ?? ssh.launch.remoteCwd
                return .ssh(host: ssh.launch.host, remoteCwd: cwd)
            }
            return .terminal(cwd: pane?.workingDirectory)
        }
        guard let root = workspace.root else { return nil }
        let agentSessions = root.paneIDs.enumerated().compactMap { index, id -> SessionState.PaneAgentSession? in
            guard let pane = workspace.panes[id], let session = savedAgentSession(pane) else { return nil }
            // Working now, or restored as cut off and not told to continue yet.
            let interrupted = pane.agentActivity == .busy || pane.resumeInterrupted
            // Always written (absent: saved by an older cmds, which the transcript then tells).
            return SessionState.PaneAgentSession(paneIndex: index, session: session, interrupted: interrupted,
                                                 switchResuming: pane.accountSwitch?.saved,
                                                 lineage: pane.sessionLineage.isEmpty ? nil : pane.sessionLineage,
                                                 restartNotes: pane.restartNotes.inARow == 0 ? nil : pane.restartNotes.inARow)
        }
        let paneAccounts = root.paneIDs.enumerated().compactMap { index, id -> SessionState.PaneAccount? in
            guard let pane = workspace.panes[id], pane.ssh == nil, let account = pane.claudeAccount else { return nil }
            return SessionState.PaneAccount(paneIndex: index, account: account)
        }
        let paneProfiles = root.paneIDs.enumerated().compactMap { index, id -> SessionState.PaneProfile? in
            guard let pane = workspace.panes[id], pane.ssh == nil, let profile = pane.profileForOpenedPages else { return nil }
            return SessionState.PaneProfile(paneIndex: index, profile: profile)
        }
        let paneMails = root.paneIDs.enumerated().compactMap { index, id -> SessionState.PaneMail? in
            guard let mail = workspace.panes[id]?.mail else { return nil }
            return SessionState.PaneMail(paneIndex: index, account: mail.model.saved?.account, folder: mail.model.saved?.folder)
        }
        let paneTags = root.paneIDs.enumerated().compactMap { index, id -> SessionState.PaneTag? in
            guard let pane = workspace.panes[id], pane.ssh == nil, let tag = pane.scheduleTag else { return nil }
            return SessionState.PaneTag(paneIndex: index, tag: tag)
        }
        let paneOpeners = root.paneIDs.enumerated().compactMap { index, id -> SessionState.PaneOpener? in
            guard let opener = workspace.panes[id]?.openedBy, let openerIndex = root.paneIDs.firstIndex(of: opener) else {
                return nil
            }
            return SessionState.PaneOpener(paneIndex: index, openerIndex: openerIndex,
                                           agentTab: workspace.panes[id]?.agentTabOrder)
        }
        // Shown as a chat, or to be shown so once a remembered agent session runs again.
        let chatPanes = root.paneIDs.enumerated().compactMap { index, id -> Int? in
            guard let pane = workspace.panes[id], pane.kind == .terminal, pane.ssh == nil else { return nil }
            let wanted = pane.chatWanted != nil && pane.chatWanted == (pane.agentSession ?? pane.resumeOffer)?.sessionID
            return pane.chatView != nil || wanted ? index : nil
        }
        let paneIDs = root.paneIDs
        let tabGroups = root.tabGroups.compactMap { group -> SessionState.TabGroup? in
            let indices = group.tabs.compactMap { paneIDs.firstIndex(of: $0) }
            guard indices.count == group.tabs.count, let shown = group.paneID else { return nil }
            return SessionState.TabGroup(paneIndices: indices, selected: group.tabs.firstIndex(of: shown) ?? 0)
        }
        return SessionState.WorkspaceState(
            title: workspace.customTitle, workingDirectory: workspace.workingDirectory,
            layout: node(root, in: workspace),
            focusedPaneIndex: workspace.focusedPaneID.flatMap { root.paneIDs.firstIndex(of: $0) },
            agentSessions: agentSessions.isEmpty ? nil : agentSessions,
            paneAccounts: paneAccounts.isEmpty ? nil : paneAccounts,
            paneTags: paneTags.isEmpty ? nil : paneTags,
            paneOpeners: paneOpeners.isEmpty ? nil : paneOpeners,
            worktree: workspace.worktreePath,
            tabGroups: tabGroups.isEmpty ? nil : tabGroups,
            paneProfiles: paneProfiles.isEmpty ? nil : paneProfiles,
            paneMails: paneMails.isEmpty ? nil : paneMails,
            environment: workspace.environment.isEmpty ? nil : workspace.environment.lines,
            checkCommand: workspace.checkCommand, checkPaneTag: workspace.checkPaneTag,
            browserProfile: workspace.browserProfile, separateSignIns: workspace.separateSignIns, standingSignInID: workspace.standingSignInID,
            chosenBrowserProfile: workspace.chosenBrowserProfile.map { $0 ?? "" }, group: workspace.group,
            chatPanes: chatPanes.isEmpty ? nil : chatPanes)
    }

    /// Recreates workspaces from a saved session (cwd + layout; running programs are not restored).
    func restore(_ state: SessionState) {
        let restored = restoreWorkspaces(state, resumeMode: AgentResumeSettings.mode, atLaunch: true)
        collapsedGroups = Set(state.collapsedGroups ?? [])
        tagSessions = state.tagSessions?.records ?? []
        TagHandover.prune(&tagSessions, now: Date())
        normalizeGroups()
        selectedWorkspaceID = restored[safe: state.selectedIndex ?? 0]?.id ?? workspaces.first?.id
        if let group = selectedWorkspace?.group { collapsedGroups.remove(group) }
        restoreTiling(state, workspaces: restored)
        emit(.workspaces)
        focusSelectedPaneView()
    }

    /// Appends the workspaces of `state` (after any existing ones) and applies their agent sessions with `resumeMode`.
    /// Does not select, emit or focus; returns the new workspaces in order. Also used by `state.import`.
    func restoreWorkspaces(_ state: SessionState, resumeMode: AgentResumeMode, atLaunch: Bool = false) -> [Workspace] {
        var restored: [Workspace] = []
        let fileManager = FileManager.default
        func existing(_ path: String?) -> String {
            guard let path, fileManager.fileExists(atPath: path) else { return NSHomeDirectory() }
            return path
        }
        // Leaves are built in reading order, so their index matches `paneAccounts`.
        var leafIndex = 0
        var accounts: [Int: ClaudeAccount] = [:]
        var profiles: [Int: String] = [:]
        var mails: [Int: SessionState.PaneMail] = [:]
        // Panes that will be background tabs: browsers among them load their page only when first shown.
        var background: Set<Int> = []
        func build(_ node: SessionState.Node, in workspace: Workspace) -> SplitNode {
            if case .split = node {} else { leafIndex += 1 }
            switch node {
            case .terminal(let cwd):
                let account = accounts[leafIndex - 1]
                return SplitNode(paneID: makePane(kind: .terminal, in: workspace, cwd: existing(cwd), command: nil, url: nil,
                                                  account: account, profile: profiles[leafIndex - 1]).id)
            case .browser where mails[leafIndex - 1] != nil:
                let mail = mails[leafIndex - 1]
                return SplitNode(paneID: makePane(kind: .mail, in: workspace, cwd: nil, command: nil, url: nil, mail: (mail?.account, mail?.folder)).id)
            case .browser(let url, let emulation, let responsive):
                // Checked again: a hand-edited session.json must not reach WebKit with odd values.
                let pane = makePane(kind: .browser, in: workspace, cwd: nil, command: nil, url: url,
                                    emulation: (try? emulation?.validated()) ?? nil,
                                    deferLoad: background.contains(leafIndex - 1) && responsive == nil,
                                    profile: profiles[leafIndex - 1])
                if let responsive = (try? responsive?.validated()) ?? nil { pane.browser?.setResponsive(responsive) }
                return SplitNode(paneID: pane.id)
            case .preview(let path, let format):
                // A missing file shows a placeholder (and appears when it is created again).
                let target = PreviewTarget(path: path, format: format.flatMap(PreviewFormat.init(rawValue:)))
                return SplitNode(paneID: makePane(kind: .preview, in: workspace, cwd: nil, command: nil, url: nil, file: target).id)
            case .files(let path, let showHidden, let follow, let host, let tree):
                // A folder on an SSH host (or an S3 bucket) never connects on launch: the pane offers Connect (⌘R).
                let remote = host.flatMap { try? RemoteFilesHost.validate($0) }
                let pane = remote.map { makeRemoteFilesPane(host: $0, path: path, in: workspace, connect: false) }
                    ?? makePane(kind: .files, in: workspace, cwd: existing(path), command: nil, url: nil)
                pane.files?.restore(showHidden: showHidden ?? false, followsTerminal: follow ?? false, tree: tree)
                return SplitNode(paneID: pane.id)
            case .ssh(let host, let remoteCwd):
                // Never connects on launch: the pane shows "Not connected — Connect (⌘R)".
                guard let launch = try? SSHLaunch(host: host, remoteCwd: remoteCwd) else {
                    return SplitNode(paneID: makePane(kind: .terminal, in: workspace, cwd: NSHomeDirectory(), command: nil, url: nil).id)
                }
                let pane = makeSSHPane(launch, in: workspace)
                pane.setSSHOverlay(.notConnected)
                return SplitNode(paneID: pane.id)
            case .split(let axis, let ratio, let first, let second):
                return SplitNode(axis: axis, ratio: ratio, first: build(first, in: workspace), second: build(second, in: workspace))
            }
        }
        for saved in state.workspaces {
            let workspace = makeWorkspace()
            workspace.customTitle = saved.title
            workspace.worktreePath = saved.worktree
            // Line by line: a hand-edited session.json loses only its bad lines.
            let variables = (saved.environment ?? []).compactMap { try? WorkspaceEnvironment.parse($0).entries.first }
            workspace.environment = WorkspaceEnvironment(entries: Array(variables.prefix(WorkspaceEnvironment.maxEntries)))
            (workspace.checkCommand, workspace.checkPaneTag) = (saved.checkCommand, saved.checkPaneTag)
            workspace.browserProfile = saved.browserProfile
            // Saved before workspaces had their own sign-ins (or imported from then): they keep the shared data.
            workspace.separateSignIns = saved.separateSignIns ?? false
            workspace.standingSignInID = saved.standingSignInID
            workspace.chosenBrowserProfile = saved.chosenBrowserProfile.map { $0.isEmpty ? nil : $0 }
            workspace.group = saved.group
            leafIndex = 0
            accounts = Dictionary((saved.paneAccounts ?? []).compactMap { entry in
                claudeAccounts.account(named: entry.account).map { (entry.paneIndex, $0) }
            }) { first, _ in first }
            // Checked again: a hand-edited session.json must not name odd profiles.
            profiles = Dictionary((saved.paneProfiles ?? []).compactMap { entry in
                ((try? BrowserProfile.validated(entry.profile)) ?? nil).map { (entry.paneIndex, $0) }
            }) { first, _ in first }
            mails = Dictionary((saved.paneMails ?? []).map { ($0.paneIndex, $0) }) { first, _ in first }
            background = Set((saved.tabGroups ?? []).flatMap { group -> [Int] in
                group.paneIndices.enumerated().filter { $0.offset != group.selected }.map(\.element)
            })
            if let focused = saved.focusedPaneIndex { background.remove(focused) }
            var root = build(saved.layout, in: workspace)
            let ids = root.paneIDs
            // Tab groups: indices of distinct panes, each pane in one group at most (a hand-edited file may say more).
            var grouped = Set<Int>()
            for group in saved.tabGroups ?? [] {
                let indices = group.paneIndices
                guard indices.count > 1, indices.allSatisfy({ ids.indices.contains($0) && !grouped.contains($0) }),
                      Set(indices).count == indices.count else { continue }
                let tabs = indices.map { ids[$0] }
                guard let stacked = SplitNode.stacking(tabs, selected: tabs[safe: group.selected], in: root) else { continue }
                root = stacked
                grouped.formUnion(indices)
            }
            workspace.root = root
            workspace.focusedPaneID = ids[safe: saved.focusedPaneIndex ?? 0] ?? ids.first
            // The focused pane is on screen: its tab is the one shown.
            if let focused = workspace.focusedPaneID { root.leaf(for: focused)?.selectTab(focused) }
            if let focused = workspace.focusedPane, focused.ssh != nil {
                updateLocation(of: workspace, from: focused)
            } else {
                let focusedLocal = workspace.focusedPane?.files?.isRemote == true ? nil : workspace.focusedPane?.workingDirectory
                workspace.workingDirectory = focusedLocal ?? existing(saved.workingDirectory)
                workspace.gitBranch = workspace.workingDirectory.flatMap(GitInfo.branch(at:))
            }
            workspaces.append(workspace)
            restored.append(workspace)
            restoreAgentSessions(saved.agentSessions, in: workspace, mode: resumeMode, atLaunch: atLaunch)
            restoreScheduleTags(saved.paneTags, in: workspace)
            for index in saved.chatPanes ?? [] {
                // Only with the session restored for the pane (not with Resume set to Never).
                guard let pane = workspace.orderedPanes[safe: index], pane.kind == .terminal, pane.ssh == nil,
                      let session = pane.agentSession ?? pane.resumeOffer else { continue }
                pane.chatWanted = session.sessionID
            }
            for entry in saved.paneOpeners ?? [] {
                guard let opener = ids[safe: entry.openerIndex], workspace.panes[opener]?.kind == .terminal,
                      let pane = ids[safe: entry.paneIndex].flatMap({ workspace.panes[$0] }), pane.id != opener else {
                    continue
                }
                pane.openedBy = opener
                if let order = entry.agentTab, pane.browser != nil {
                    pane.agentTabOrder = order
                    Self.agentTabCounter = max(Self.agentTabCounter, order)
                }
            }
        }
        return restored
    }

    func saveSession() {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        PerfProbe.measure("session.save") { SessionStore.save(sessionState()) }
        PerfProbe.measure("session.agentHistory") { saveAgentHistoryIfNeeded() }
        saveAgentTurnsIfNeeded()
    }

    func saveSessionBeforeQuit() {
        saveSession()
        saveAgentTurnsIfNeeded(force: true)
        PerfProbe.measure("session.finish") { SessionStore.finish() }
    }

    // MARK: - Internals

    var isWindowKey: Bool { NSApp.isActive && window?.isKeyWindow == true }

    /// A command ended in `pane` (shell integration): a long one in a pane you are not looking at lights its ring and
    /// notifies, as a program's own notification would (`LongCommand`).
    func paneCommandFinished(_ pane: Pane, exitCode: Int?, duration: TimeInterval) {
        localModelCommandFinished(pane, duration: duration)
        guard LongCommand.notifies(duration: duration, threshold: AppSettings.shared.longCommandSeconds,
                                   visible: isVisiblyFocused(pane), agentRunning: pane.agentActivity != .none) else { return }
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.allowedUnits = duration >= 3600 ? [.hour, .minute] : [.minute, .second]
        let span = formatter.string(from: duration.rounded()) ?? "\(Int(duration)) s"
        let title: String
        let failed = exitCode.map { $0 != 0 } ?? false
        if let exitCode, failed {
            title = String(localized: "Command failed (exit \(exitCode))", comment: "notification title when a long command ends with an error")
        } else {
            title = String(localized: "Command finished", comment: "notification title when a long command ends")
        }
        raiseAttention(pane: pane, title: title,
                       body: String(localized: "after \(span) in \(DefaultTitle.localized(pane.title))",
                                    comment: "notification body of a long command; arguments: duration, pane title"),
                       level: failed ? .error : (exitCode == nil ? .info : .success), kind: failed ? .failure : .finished)
    }

    func isVisiblyFocused(_ pane: Pane) -> Bool {
        isWindowKey && !operationsShown && pane.workspaceID == selectedWorkspaceID && focusedPane === pane
    }

    func makeWorkspace() -> Workspace {
        defer { nextWorkspaceNumber += 1 }
        return Workspace(id: "w\(nextWorkspaceNumber)")
    }

    private func makePaneID() -> String {
        defer { nextPaneNumber += 1 }
        return "p\(nextPaneNumber)"
    }

    /// `account`: a terminal whose environment has the account's `CLAUDE_CONFIG_DIR` (AppController+Accounts).
    /// `emulation`: a browser's device size, user agent and color scheme, set before its first request.
    private func makePane(kind: PaneKind, in workspace: Workspace, cwd: String?, command: String?, url: String?,
                          file: PreviewTarget? = nil, account: ClaudeAccount? = nil,
                          emulation: BrowserEmulation? = nil, deferLoad: Bool = false, profile: String? = nil,
                          mail: (account: String?, folder: String?) = (nil, nil)) -> Pane {
        let id = makePaneID()
        let pane: Pane
        switch kind {
        case .terminal:
            let config = localLaunchConfig(paneID: id, workspace: workspace, cwd: cwd, command: command, account: account)
            pane = Pane(id: id, workspaceID: workspace.id, terminal: TerminalEngineProvider.shared.makeSurface(config: config))
            pane.claudeAccount = account?.name
            pane.startedWithCommand = command?.isEmpty == false
            pane.browserProfile = profile
            if pane.workingDirectory == nil { pane.workingDirectory = cwd }
        case .browser:
            let browser = BrowserPane(emulation: emulation ?? BrowserEmulation(), profile: profile)
            pane = Pane(id: id, workspaceID: workspace.id, browser: browser)
            let workspaceID = workspace.id
            if AppSettings.shared.workspaceProfiles {
                // The shared-sign-in notice's button: this workspace's own profile (`WorkspaceProfile`).
                browser.onUseWorkspaceProfile = { [weak self, weak browser, weak pane] in
                    guard let self, let browser,
                          let name = self.workspaceBrowserProfile(for: pane?.workspaceID ?? workspaceID, explicitly: true) else { return }
                    browser.setProfile(name)
                    self.emit(.workspace(id: pane?.workspaceID ?? workspaceID))
                }
            }
            if deferLoad, let url, !url.isEmpty {
                browser.deferLoad(url)  // a background tab: loads when first shown
            } else if let url, !url.isEmpty, (try? browser.navigate(to: url)) != nil {} else { browser.showStartPage() }
        case .preview:
            let preview = PreviewPane(path: file?.path ?? NSHomeDirectory(), format: file?.format)
            pane = Pane(id: id, workspaceID: workspace.id, preview: preview)
        case .files:
            pane = Pane(id: id, workspaceID: workspace.id, files: FilesPane(folder: cwd ?? NSHomeDirectory()))
        case .mail:
            pane = Pane(id: id, workspaceID: workspace.id, mail: MailPane(account: mail.account, folder: mail.folder))
        }
        pane.controller = self
        workspace.panes[id] = pane
        return pane
    }

    /// How a local terminal pane starts (a new pane, or a new shell in a pane whose shell was cut off, #942).
    func localLaunchConfig(paneID: String, workspace: Workspace, cwd: String?, command: String?,
                           account: ClaudeAccount?) -> TerminalLaunchConfig {
        // The workspace's own variables first (#174 G23): cmds' own (`CMDS_*`, PATH) are set over them.
        var environment = workspaceVariables(workspace).merging(terminalEnvironment(paneID: paneID, workspaceID: workspace.id)) { $1 }
        // An account on the default directory is plain `claude` (`ClaudeAccounts.isDefaultConfigDir`, #360).
        if let account, !ClaudeAccounts.isDefaultConfigDir(account.configDir) {
            environment[ClaudeAccounts.configDirVariable] = ClaudeAccounts.expandedPath(account.configDir)
        }
        return TerminalLaunchConfig(workingDirectory: cwd, command: command, environment: environment)
    }

    func terminalEnvironment(paneID: String, workspaceID: String) -> [String: String] {
        var environment = [CmdsEnv.socketPath: socketPath, CmdsEnv.workspaceID: workspaceID, CmdsEnv.paneID: paneID]
        environment["PATH"] = BundledCLI.terminalPATH  // bundled `cmds` CLI first
        // Login shells put /usr/local/bin first: a `cmds` found there hands off to this app's own (CLIHandoff).
        environment[CmdsEnv.cliPath] = BundledCLI.executablePath
        // Isolated instance: hand terminals the resolved directory (a relative CMDS_SUPPORT_DIR would point
        // the CLI elsewhere after `cd`, and it takes precedence over CMDS_SOCKET_PATH).
        if let supportDirectory = CmdsEnv.supportDirectoryOverride() {
            environment[CmdsEnv.supportDirectory] = supportDirectory
        }
        return environment
    }

    /// A files pane on an SSH host (docs/guide/files.md "Folders on SSH hosts"); `connect` false waits for Connect.
    func makeRemoteFilesPane(host: String, path: String, in workspace: Workspace, connect: Bool = true) -> Pane {
        let id = makePaneID()
        let pane = Pane(id: id, workspaceID: workspace.id, files: FilesPane(folder: path, host: host, connect: connect))
        pane.controller = self
        workspace.panes[id] = pane
        return pane
    }

    /// An SSH pane, not connected yet (`connectSSH`).
    private func makeSSHPane(_ launch: SSHLaunch, in workspace: Workspace) -> Pane {
        let id = makePaneID()
        let pane = Pane(id: id, workspaceID: workspace.id, ssh: SSHSession(launch: launch, paneID: id))
        pane.controller = self
        workspace.panes[id] = pane
        return pane
    }

    func applyFocus(_ pane: Pane, in workspace: Workspace) {
        let wasRemote = workspace.isRemote
        workspace.focusedPaneID = pane.id
        pane.focusedAt = Date()
        // A background tab comes to the front of its group.
        if let leaf = workspace.root?.leaf(for: pane.id), leaf.paneID != pane.id { leaf.selectTab(pane.id) }
        if let zoomed = workspace.zoomedPaneID, zoomed != pane.id { workspace.zoomedPaneID = nil }
        followTerminal(pane, in: workspace)
        // Moving to or from an SSH pane always replaces the location (an SSH pane may not know its cwd yet).
        if pane.kind == .terminal,
           pane.ssh != nil || wasRemote || (pane.workingDirectory != nil && pane.workingDirectory != workspace.workingDirectory) {
            updateLocation(of: workspace, from: pane)
        }
        if isWindowKey, workspace.id == selectedWorkspaceID { attentionSeen(pane) }
    }

    /// The person looks at the pane: a question stays until it is answered (#1358).
    func attentionSeen(_ pane: Pane) {
        guard !operationsShown else { return }  // the panes are covered (#1488)
        pane.failureBehindQuestion = nil
        if pane.attentionKind?.endsWhenSeen == true { clearAttention(pane) }
    }

    /// `answered`: its question was; a failure that came meanwhile (since then) is marked now, unless the person is at the pane.
    func clearAttention(_ pane: Pane, answered since: Date? = nil) {
        guard pane.attention else { return }
        let behind = pane.failureBehindQuestion
        pane.setAttention(false)
        if let since, let behind, behind.date >= since, !isVisiblyFocused(pane) {
            pane.setAttention(true, kind: .failure, level: behind.level, at: behind.date)
        }
        updateDockBadge()
        emit(.pane(workspaceID: pane.workspaceID, paneID: pane.id))
    }

    /// Makes the selected workspace's focused pane first responder (after the UI has rebuilt).
    func focusSelectedPaneView() {
        focusedPane?.focus()
    }

    /// The keys are in the console at the right of the window (#1118), where a person types to an agent, or in the
    /// sidebar's filter (#1385).
    var typingOutsidePanes: Bool {
        guard let main = window?.windowController as? MainWindowController else { return false }
        return main.console.hasKeyboard || main.sidebar.filterHasKeyboard
    }

    /// After a pane or workspace changed by itself or from elsewhere (closed by an agent, `cmds close` or the sidebar,
    /// moved, its SSH session back or gone, its shell restarted): the selected workspace's pane takes the keys again,
    /// unless they are in the console or the sidebar's filter. The rest of what is typed there must not run in a terminal.
    func refocusSelectedPaneView() {
        guard !typingOutsidePanes else { return }
        focusSelectedPaneView()
    }

    func updateDockBadge() {
        let count = attentionCount
        NSApp.dockTile.badgeLabel = count > 0 ? String(count) : nil
    }

    /// `account`: the account its action continues with (`accountKey`).
    func postUserNotification(pane: Pane, workspace: Workspace, title: String?, body: String, category: String?,
                              account: String? = nil) {
        let content = UNMutableNotificationContent()
        content.title = title ?? workspace.displayTitle
        content.subtitle = title == nil ? "" : workspace.displayTitle
        content.body = body
        content.sound = .default
        content.userInfo = ["paneID": pane.id]
        if let account { content.userInfo[Self.accountKey] = account }
        if let category { content.categoryIdentifier = category }
        #if DEBUG
        // Tests (`debug.schedule_clock` with `capture`): kept, not shown, so nothing appears on screen.
        if debugCapturesNotifications {
            debugNotifications.append(.object(["title": .string(content.title), "body": .string(body), "pane": .string(pane.id)]
                .merging(account.map { ["account": .string($0)] } ?? [:]) { $1 }))
            return
        }
        #endif
        let request = UNNotificationRequest(identifier: "cmds.\(pane.id).\(UUID().uuidString)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    /// The notification of an agent that points the user to `target` (#1385): its click shows that pane, as any
    /// notification's shows its own; shown while cmds is in front too (`pointerKey`, AppDelegate).
    func postPointer(to target: Pane, title: String, subtitle: String, body: String) {
        #if DEBUG
        if debugCapturesNotifications {
            debugNotifications.append(["title": .string(title), "subtitle": .string(subtitle), "body": .string(body),
                                       "pane": .string(target.id)])
            return
        }
        #endif
        let content = UNMutableNotificationContent()
        content.title = title
        content.subtitle = subtitle
        content.body = body
        content.sound = .default
        content.userInfo = ["paneID": target.id, Self.pointerKey: true]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "cmds.\(target.id).\(UUID().uuidString)",
                                                                     content: content, trigger: nil))
    }

    nonisolated static let pointerKey = "pointsToPane"
    nonisolated static let accountKey = "account"

    func resolveWorkspace(_ id: String?) throws -> Workspace {
        if let id {
            guard let workspace = workspace(id: id) else {
                // A pane id where a workspace was asked for (`cmds close p12`): say whose pane it is (#810).
                if let pane = try? resolvePane(id), let owner = workspaces.first(where: { $0.panes[pane.id] != nil }) {
                    throw RPCError.notFound("\(id) is a pane of workspace \(owner.id), not a workspace: give \(owner.id), "
                        + "or use the pane commands (e.g. cmds close-pane \(id))")
                }
                throw RPCError.notFound("workspace not found: \(id)")
            }
            return workspace
        }
        guard let workspace = selectedWorkspace else { throw RPCError.notFound("no workspace") }
        return workspace
    }

    func resolvePane(_ id: String?) throws -> Pane {
        if let id {
            if let pane = pane(id: id) { return pane }
            // A pane's tag (`cmds tag`): its name across restarts, when the `p…` id changes (#733).
            if ScheduleIDs.isValid(id, prefix: ScheduleIDs.paneTagPrefix), case .pane(let paneID) = resolveScheduleTarget(.tag(id)),
               let pane = pane(id: paneID) {
                return pane
            }
            throw RPCError.notFound(closedPanes.notFound(id))
        }
        guard let pane = focusedPane else { throw RPCError.notFound("no focused pane") }
        return pane
    }

    private func noteClosed(_ pane: Pane) {
        paneQueue.paneClosed(pane)
        DeviceService.shared.paneClosed(pane.id)
        // Closed by the user (its shell still ran): its tag is not handed to a pane resuming its conversation (#919).
        if pane.lastCommand?.shellExited != true, let tag = pane.scheduleTag { forgetTagSession(tag) }
        let detail = pane.browser?.currentURL?.host ?? pane.workingDirectory.map { ($0 as NSString).lastPathComponent }
        closedPanes.record(id: pane.id, kind: pane.kind, detail: detail,
                           shellExit: pane.lastCommand?.shellExited == true ? pane.lastCommand : nil, openedBy: pane.openedBy)
    }

    private func terminal(for paneID: String?) throws -> TerminalSurface {
        let pane = try resolvePane(paneID)
        if pane.ssh != nil, pane.terminal == nil { throw RPCError.invalidParams("SSH pane \(pane.id) is not connected") }
        guard let terminal = pane.terminal else { throw RPCError.invalidParams("pane \(pane.id) is not a terminal") }
        return terminal
    }

    func emit(_ change: StateChange) {
        PerfProbe.measure("emit") { emitNow(change) }
    }

    private func emitNow(_ change: StateChange) {
        // Which panes and workspaces are live decides what is a leftover.
        sidebarProcessLists = [:]
        subject.send(change)
        var userInfo: [String: Any] = ["change": change]
        if let id = change.workspaceID { userInfo["workspaceID"] = id }
        if let id = change.paneID { userInfo["paneID"] = id }
        NotificationCenter.default.post(name: .cmdsStateDidChange, object: self, userInfo: userInfo)
        scheduleSave()
    }

    /// State changes are written to session.json at most this often.
    private static let sessionSaveDelay: TimeInterval = 2

    func scheduleSave() {
        guard saveWorkItem == nil else { return }
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.saveSession() }
        }
        saveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.sessionSaveDelay, execute: item)
    }
}

/// A file for a preview pane: absolute, standardized path plus an optional forced rendering.
struct PreviewTarget {
    var path: String
    var format: PreviewFormat?

    /// Validates a path from the API: absolute, an existing file (not a folder). Issues (#1119): a folder of the
    /// repository (a file stands for its folder).
    static func checked(path raw: String, format: PreviewFormat?) throws -> PreviewTarget {
        guard raw.hasPrefix("/") else { throw RPCError.invalidParams("path must be absolute: \(raw)") }
        let path = (raw as NSString).standardizingPath
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
            throw RPCError.notFound("no such file: \(path)")
        }
        if format == .issues {
            return PreviewTarget(path: isDirectory.boolValue ? path : (path as NSString).deletingLastPathComponent, format: format)
        }
        guard !isDirectory.boolValue else { throw RPCError.invalidParams("\(path) is a folder, not a file") }
        return PreviewTarget(path: path, format: format)
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
