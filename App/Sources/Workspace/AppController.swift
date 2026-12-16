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
    private(set) var scannedProcesses: [ScannedProcess] = []
    /// When to post the "memory is short" notification (AppController+Processes).
    var memoryAlarm = MemoryPressureAlarm()

    /// Latest account limits per agent kind (from whichever pane reported them last). Written only by
    /// AppController+Agents.
    var agentLimitsByKind: [AgentKind: AgentLimits] = [:]
    /// The reset of the Codex limit last announced (`noteAgentLimits`, #620): a snapshot below 100 % in between does
    /// not make the same limit new again.
    var codexLimitPosted: Date?
    /// The last metadata scan's panes running Codex, with its working directory (nil when unknown): where Codex hook
    /// events may go (`codexHook`).
    var codexPaneDirectories: [String: String?] = [:]
    /// A usage refresh is pending (`scheduleAgentRefresh`, AppController+Agents).
    var agentRefreshScheduled = false
    /// Agent usage without updates for this long is marked stale (idle agent).
    static let agentStaleAfter: TimeInterval = 180
    /// Reported usage without a process to watch is dropped after this long without updates.
    static let unwatchedAgentTimeout: TimeInterval = 30 * 60

    private let subject = PassthroughSubject<StateChange, Never>()
    let usageSubject = PassthroughSubject<Void, Never>()
    /// IDs keep counting across launches (and instances), so a stale ID held by a script or the phone
    /// never reaches a different pane after a restart.
    private var nextWorkspaceNumber: Int {
        get { max(1, UserDefaults.standard.integer(forKey: "nextWorkspaceNumber")) }
        set { UserDefaults.standard.set(newValue, forKey: "nextWorkspaceNumber") }
    }
    private var nextPaneNumber: Int {
        get { max(1, UserDefaults.standard.integer(forKey: "nextPaneNumber")) }
        set { UserDefaults.standard.set(newValue, forKey: "nextPaneNumber") }
    }
    private var saveWorkItem: DispatchWorkItem?
    /// Polls panes with a queued agent-session resume until their shell prompt is ready (AppController+AgentSessions).
    var resumeTimer: Timer?
    /// Follows subagent transcripts while any subagent is listed (AppController+Subagents).
    var subagentTimer: Timer?
    /// The user's Claude Code accounts (AppController+Accounts.swift), from `claude-accounts.json` in the support
    /// directory. Changed only through AppController+Accounts, which saves it.
    var claudeAccounts = AppController.loadClaudeAccounts()
    /// Recent agent sessions of every pane (AppController+AgentSessions), from `agent-history.json` in the support
    /// directory; written with the session when `agentHistoryDirty`.
    var agentHistory = AppController.loadAgentHistory()
    var agentHistoryDirty = false
    /// The pull request of each workspace's branch (#174 G16).
    lazy var pullRequests = PullRequestMonitor(controller: self)
    /// Point at Element reports being followed, by the terminal they went to (AppController+PointAtElement.swift).
    var elementPointFollows: [String: ElementPointFollow] = [:]
    /// Drives account switches in progress (AppController+Accounts).
    var accountSwitchTimer: Timer?
    /// "from→to": the instruction items that differ between two accounts' config folders, read when a switch is
    /// offered and named when it happens (#858).
    var accountConfigWarnings: [String: [String]] = [:]
    /// Schedules (App/Sources/Schedule): started by the app delegate after session restore.
    private(set) lazy var scheduleRunner = ScheduleRunner(controller: self)
    /// Instructions kept for busy panes (`cmds queue`).
    private(set) lazy var paneQueue = PaneQueueRunner(controller: self)
    /// `team.status` (#839).
    private(set) lazy var teamBoard = TeamBoardSource(controller: self)
    private(set) lazy var powerNotice = PowerNoticeRunner(controller: self)
    private(set) lazy var stallNotice = StallNoticeRunner(controller: self)
    /// Opt-in automatic compaction (#865).
    private(set) lazy var contextWatch = ContextWatchRunner(controller: self)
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
    /// The last chosen set (View › Tile Selected Workspaces brings it back).
    var lastTileSelection: [String] = []
    /// Workspace ids in sidebar order with its filter applied (set by the window); nil = all workspaces.
    var visibleWorkspaceOrder: (() -> [String])?

    var selectedWorkspace: Workspace? { selectedWorkspaceID.flatMap(workspace(id:)) }
    var focusedPane: Pane? { selectedWorkspace?.focusedPane }

    func workspace(id: String) -> Workspace? { workspaces.first { $0.id == id } }

    /// Every selection change goes through here: choosing a workspace outside the tiled set leaves the tiled view.
    func setSelectedWorkspace(_ id: String?) {
        if id != selectedWorkspaceID { tileZoomedWorkspaceID = nil }
        // Any workspace of the set (also one beyond the 9-tile cap, which then takes the last tile) keeps tiling.
        if let id, isTiling, !tileCandidates.contains(id) { tileMode = .off }
        // A workspace in a collapsed group shows its group (⌘N, next/previous, a notification, the API).
        if let group = id.flatMap(workspace(id:))?.group { collapsedGroups.remove(group) }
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
        if isWindowKey, let pane = workspace.focusedPane { clearAttention(pane) }
        emit(.workspaces)
        focusSelectedPaneView()
    }

    func closeWorkspace(id: String?) throws {
        let workspace = try resolveWorkspace(id)
        guard let index = workspaces.firstIndex(where: { $0 === workspace }) else { return }
        workspace.panes.values.forEach { noteClosed($0); $0.tearDown() }
        workspace.panes.removeAll()
        let tiled = tiledWorkspaceIDs
        workspaces.remove(at: index)
        normalizeGroups()  // a group left empty is gone, also its collapsed state
        workspaceDidClose(workspace.id)
        removeChangesFolder(workspaceID: workspace.id)
        if selectedWorkspaceID == workspace.id {
            // Stay in the tiled view when another tile is left: the next tile takes the keyboard.
            let remainingTiles = tiledWorkspaceIDs
            let next = tiled.firstIndex(of: workspace.id).flatMap { position in
                remainingTiles.isEmpty ? nil : remainingTiles[min(position, remainingTiles.count - 1)]
            }
            setSelectedWorkspace(next ?? (workspaces.isEmpty ? nil : workspaces[min(index, workspaces.count - 1)].id))
        }
        updateDockBadge()
        emit(.workspaces)
        focusSelectedPaneView()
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
               profile: String?? = nil) throws -> PaneInfo {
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
        workspace.zoomedPaneID = nil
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
        clearAttention(pane)
        emit(changedWorkspace ? .workspaces : .workspace(id: workspace.id))
        pane.focus()
    }

    /// Closes a pane; the split tree collapses. Closing the last pane closes the workspace. With `openedBy`, only a
    /// pane opened from that terminal pane (`Pane.openedBy`; `cmds mcp` close_pane, #165).
    func closePane(id: String?, openedBy: String? = nil) throws {
        let pane = try resolvePane(id)
        if let openedBy, pane.openedBy != openedBy {
            throw RPCError.invalidParams("pane \(pane.id) was not opened from pane \(openedBy)")
        }
        guard let workspace = workspace(id: pane.workspaceID), let root = workspace.root else { return }
        let next = nextFocus(afterRemoving: pane.id, from: workspace)
        noteClosed(pane)
        pane.tearDown()
        workspace.panes[pane.id] = nil
        workspace.root = SplitNode.removing(pane.id, from: root)
        if workspace.zoomedPaneID == pane.id { workspace.zoomedPaneID = nil }
        updateDockBadge()
        guard workspace.root != nil else {
            try closeWorkspace(id: workspace.id)
            return
        }
        if workspace.focusedPaneID == pane.id, let next = next() { applyFocus(next, in: workspace) }
        emit(.workspace(id: workspace.id))
        if workspace.id == selectedWorkspaceID { focusSelectedPaneView() }
    }

    /// With `openedBy` (`cmds mcp` terminal_send, #171): only into a pane opened from that terminal pane.
    /// `caller`: the pane an agent or script sends from (its CLI's CMDS_PANE_ID, MCP's terminal); nil for cmds itself
    /// and a terminal outside cmds. A caller cannot type into another pane while it asks something only the person
    /// answers (#858): a guard against an agent answering a permission prompt by mistake, not a boundary (a process
    /// that hides its pane is not stopped).
    func sendText(paneID: String?, text: String, openedBy: String? = nil, caller: String? = nil) throws {
        try checkOpener(paneID, openedBy)
        let terminal = try terminal(for: paneID)
        // MCP is always an agent; the CLI only when its pane runs one (a person's `cmds send` in a shell is theirs).
        let agentCaller = openedBy ?? caller.flatMap { pane(id: $0)?.agentUsage != nil ? $0 : nil }
        if let from = agentCaller, try resolvePane(paneID).id != from,
           AgentPromptOptions.asksThePerson(screen: terminal.visibleText()) {
            throw RPCError.invalidParams("the pane shows a question only the user answers (a permission prompt, a choice or an account question); nothing was typed")
        }
        terminal.sendText(text)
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

    /// `browser.upload`: only into a browser pane `openedBy`'s terminal opened; noted in `<support dir>/uploads.log` and
    /// shown in the workspace's sidebar text (file names, sizes, the page's origin).
    func browserUpload(paneID: String, _ action: BrowserPageAction, openedBy: String) async throws -> JSONValue {
        guard case .upload(_, let files, _) = action else { throw RPCError.invalidParams("not an upload") }
        let pane = try resolvePane(paneID)
        guard pane.id != openedBy, pane.openedBy == openedBy, resolvePaneIfTerminal(openedBy) else {
            throw RPCError(code: 403, message: "pane \(pane.id) was not opened from terminal pane \(openedBy): files go only to a browser pane your terminal opened (open the page with browser_open, in the same login profile, and upload there)")
        }
        // The page the files are given to (a click may then navigate elsewhere).
        let origin = browser(of: pane)?.currentURL.flatMap(Self.origin(of:)) ?? "(no page)"
        let result = try await browserPageAction(paneID: paneID, action)
        let names = files.map { "\($0.name) (\(ByteCountFormatter.string(fromByteCount: Int64($0.data.count), countStyle: .file)))" }
        noteUpload(files, origin: origin, pane: pane.id, opener: openedBy)
        let text = String(localized: "Uploaded \(names.joined(separator: ", ")) to \(origin)",
                          comment: "sidebar status after an agent gave files to a page; arguments: file names with sizes, the page's origin")
        try? setStatus(workspaceID: pane.workspaceID, text: text, level: .warning)
        return result
    }

    /// `browser.sign_in` (#510): an agent signs in with a saved password, only in a browser pane `openedBy`'s terminal
    /// opened, after the user allows it and confirms with Touch ID (BrowserPane.agentSignIn). Every request is noted in
    /// `<support dir>/signins.log` and the sidebar; the password is never returned.
    func browserSignIn(paneID: String, openedBy: String) async throws -> JSONValue {
        let pane = try resolvePane(paneID)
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
            let result = try await browser.agentSignIn(requester: requester)
            noteSignIn(origin: result.site.origin, outcome: result.submitted ? "submitted" : "filled", pane: pane.id, opener: openedBy)
            let text = String(localized: "An agent signed in to \(result.site.display) with a saved password",
                              comment: "sidebar status after browser_sign_in; argument: the site")
            try? setStatus(workspaceID: pane.workspaceID, text: text, level: .warning)
            return ["site": .string(result.site.origin), "submitted": .bool(result.submitted)]
        } catch let error as RPCError {
            noteSignIn(origin: origin, outcome: "refused: \(error.message)", pane: pane.id, opener: openedBy)
            throw error
        }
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
        let lines = files.map { "\(time)\t\(origin)\t\($0.name)\t\($0.data.count)\t\(pane)\t\(opener)\n" }.joined()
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

    // MARK: - Browser

    /// Counts agents' tabs as they open (`Pane.agentTabOrder`).
    static var agentTabCounter = 0

    /// A page in a browser pane: with `tabs` (default: Settings › Browser › Open new pages in tabs) a new tab of the browser
    /// pane that asked, else of the workspace's browser tabs; a browser split beside the pane otherwise.
    @discardableResult
    /// `profile`: the login profile (`.some(nil)`: the shared data); nil: the asking pane's (`Pane.profileForOpenedPages`)
    /// when the request names it (`recordOpener`: `cmds browser open`, an agent's browser_open), else a browser's own.
    /// Links from other apps and port clicks thus never land in the profile an agent set for the focused terminal.
    func openBrowser(paneID: String? = nil, url: String, focus: Bool = true, recordOpener: Bool = false,
                     tabs: Bool? = nil, reuse: Bool = false, profile: String?? = nil) throws -> PaneInfo {
        // Nothing to load (`http://exa mple.com`): an error, not a blank pane. Empty input opens the start page.
        if !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, BrowserPane.url(fromUserInput: url) == nil {
            throw RPCError.invalidParams("cannot load \"\(url.prefix(200))\": not a valid URL")
        }
        let requester = try resolvePane(paneID)
        let asked = profile
        var profile: String? = asked ?? (recordOpener ? requester.profileForOpenedPages : requester.browser?.profile)
        // Nobody chose one (not asked, not a browser's tab, no profile set for the terminal): the one the workspace uses.
        if asked == nil, profile == nil, requester.kind != .browser, !(recordOpener && requester.browserProfileChosen) {
            profile = defaultBrowserProfile(for: requester.workspaceID)
        }
        if BrowserProfiles.isRemoving(profile) { throw RPCError.invalidParams("profile \"\(profile ?? "")\" is being removed") }
        // An agent (`reuse`: MCP browser_open, `cmds browser open --reuse`) opening a page it already has open (also in
        // a split): that tab again; and it keeps at most `maxAgentTabs` tabs.
        let agent = reuse && recordOpener && requester.kind == .terminal
        if agent, let reused = try reuseAgentTab(of: requester, url: url, focus: focus, profile: profile) {
            pane(id: reused.id)?.browser?.noteAgentAction()
            return reused
        }
        guard tabs ?? AppSettings.shared.browserOpensTabs, let group = browserTabGroup(for: requester) else {
            let info = try split(paneID: requester.id, direction: .right, kind: .browser, url: url, focus: focus,
                                 recordOpener: recordOpener, profile: .some(profile))
            if recordOpener { pane(id: info.id)?.browser?.noteAgentAction() }
            if agent {
                Self.agentTabCounter += 1
                pane(id: info.id)?.agentTabOrder = Self.agentTabCounter
            }
            return info
        }
        var info = try split(paneID: group.id, direction: .right, kind: .browser, url: url, focus: focus, asTab: true,
                             profile: .some(profile))
        if recordOpener { pane(id: info.id)?.browser?.noteAgentAction() }
        // The opener is the terminal that asked, not the browser tab the page joined (also for `cmds browser open`
        // without --reuse: else its uploads and other opener-only actions were refused, #540).
        if recordOpener, requester.kind == .terminal, let pane = pane(id: info.id) {
            pane.openedBy = requester.id
            info.openedBy = requester.id
        }
        if agent, let pane = pane(id: info.id) {
            Self.agentTabCounter += 1
            pane.agentTabOrder = Self.agentTabCounter
            closeOldAgentTabs(openedBy: requester.id, keeping: pane.id)
        }
        return info
    }

    /// `http://localhost:PORT` in a browser split of the workspace's focused pane, showing the workspace (a click on a
    /// port in the sidebar, the command palette; #171).
    func openPort(_ port: Int, workspaceID: String) {
        guard let workspace = workspace(id: workspaceID) else { return }
        try? selectWorkspace(id: workspaceID)
        _ = try? openBrowser(paneID: workspace.focusedPaneID, url: ListeningPort.url(port))
    }

    func browser(paneID: String) throws -> BrowserPane {
        let pane = try resolvePane(paneID)
        guard let browser = pane.browser else { throw RPCError.invalidParams("pane \(pane.id) is not a browser") }
        // Only API calls (agents, `cmds browser`) come here: no passkey requests for a while (#162).
        browser.noteAgentAction()
        // A background tab restored with the session (or suspended): its page is needed now.
        browser.lastUsed = Date()
        browser.loadIfPending()
        return browser
    }

    /// `browser(paneID:)` for a command that needs the page itself: a background tab restored with the session is
    /// loaded first and waited for.
    func readyBrowser(paneID: String) async throws -> BrowserPane {
        let browser = try browser(paneID: paneID)
        await browser.waitForPendingLoad()
        // A navigation that has started (maybe by the agent's last click) would replace the document under the script:
        // wait for it to commit a while (#743).
        await browser.waitForPendingNavigation(upTo: Self.browserLoadWait)
        await browser.keepRenderingForAgent()
        return browser
    }

    /// How long a command on a browser pane waits for a navigation to replace the page.
    static let browserLoadWait: TimeInterval = 10
    /// How long `browser.navigate` waits for the page it loads.
    static let browserNavigateWait: TimeInterval = 20

    /// Loads `url` and waits until the page has loaded or failed (at most `browserNavigateWait`), so a script run next
    /// sees it (#743). `problem`: why it has not loaded (still loading, the failure shown); nil for a link opened in its
    /// own app (`mailto:`), which does not wait.
    func browserNavigate(paneID: String, url: String) async throws -> (problem: String?, url: String?, title: String) {
        let browser = try browser(paneID: paneID)
        let failed = browser.loadFailure
        guard try browser.navigate(to: url) else { return (nil, url, "") }
        // The notice of an earlier failure goes once this load starts (`pageDidStartLoading`); a moment later than this,
        // so it would read as this load's failure.
        if failed != nil { browser.clearLoadFailure() }
        // The page loads and draws although the pane is not on screen.
        Task { await browser.keepRenderingForAgent() }
        let problem = await browser.waitForNavigation(upTo: Self.browserNavigateWait)
        return (problem, browser.currentURL?.absoluteString, browser.pageTitle)
    }

    /// `error`: why the page shown did not load, in English (#338).
    func browserLocation(paneID: String) throws -> (url: String?, title: String, error: String?, warning: String?) {
        let browser = try browser(paneID: paneID)
        return (browser.currentURL?.absoluteString, browser.pageTitle, browser.loadFailure?.reason, browser.sharedSignInWarning)
    }

    func browserEvaluate(paneID: String, script: String, timeout: TimeInterval = BrowserEval.defaultTimeout)
        async throws -> JSONValue {
        let browser = try await readyBrowser(paneID: paneID)
        return try await browser.whileAgentWorks { try await browser.evaluateJavaScript(script, timeout: timeout) }
    }

    func browserSnapshot(paneID: String, request: BrowserSnapshotRequest = BrowserSnapshotRequest()) async throws
        -> [BrowserSnapshotImage] {
        try await readyBrowser(paneID: paneID).snapshot(request)
    }

    /// `browser.snapshot_tree` / `click` / `fill` / `wait_for` (#167).
    func browserPageAction(paneID: String, _ action: BrowserPageAction) async throws -> JSONValue {
        let browser = try await readyBrowser(paneID: paneID)
        let result = try await browser.whileAgentWorks { try await performPageAction(browser, action) }
        // An agent acting on a page signed in through the shared data is told (`SharedSignIn`).
        if let warning = browser.sharedSignInWarning, case .object(var object) = result {
            object["warning"] = .string(warning)
            return .object(object)
        }
        return result
    }

    private func performPageAction(_ browser: BrowserPane, _ action: BrowserPageAction) async throws -> JSONValue {
        switch action {
        case .tree(let selector, let maxNodes): return try await browser.pageTree(selector: selector, maxNodes: maxNodes)
        case .click(let target): return try await browser.click(target)
        case .fill(let target, let value): return try await browser.fill(target, value: value)
        case .upload(let target, let files, let via): return try await browser.upload(target, files: files, via: via)
        case .waitFor(let selector, let text, let timeout):
            return try await browser.waitFor(selector: selector, text: text, timeout: timeout)
        }
    }

    /// `browser.set_responsive`: the responsive view on, off or changed (none: just reports).
    func browserSetResponsive(paneID: String, change: BrowserResponsiveChange) throws -> JSONValue {
        try browser(paneID: paneID).applyResponsive(change)
    }

    /// `browser.set_viewport`: applies `change` (none: just reports) and returns the settings with the current `scale`.
    func browserSetViewport(paneID: String, change: BrowserViewportChange) throws -> JSONValue {
        let browser = try browser(paneID: paneID)
        let emulation = try browser.apply(change)
        guard case .object(var result) = emulation.json else { return emulation.json }
        browser.layoutSubtreeIfNeeded()
        result["scale"] = .number((browser.deviceScale * 1000).rounded() / 1000)
        return .object(result)
    }

    /// `browser.watch` (#252): reload on file changes on, off or changed (none: just reports).
    func browserWatch(paneID: String, change: BrowserWatchChange) throws -> JSONValue {
        let pane = try resolvePane(paneID)
        guard let browser = pane.browser else { throw RPCError.invalidParams("pane \(pane.id) is not a browser") }
        return try browser.applyWatch(change, defaultFolder: defaultWatchFolder(for: pane))
    }

    /// The folder a browser pane watches when none is given: its workspace's folder on this Mac, else the folder of the
    /// `file://` page it shows.
    func defaultWatchFolder(for pane: Pane) -> String? {
        if let folder = workspace(id: pane.workspaceID)?.localWorkingDirectory, !folder.isEmpty { return folder }
        return BrowserWatch.pageFolder(pane.browser?.currentURL)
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
        if let preview = source.preview {
            preview.open(path: target.path, format: target.format)
            if focus { try focusPane(id: source.id) }
            return try paneInfo(id: source.id)
        }
        return try split(paneID: source.id, direction: direction, kind: .preview, focus: focus, file: target,
                         recordOpener: recordOpener)
    }

    /// ⌘-click on a file path in a terminal (or Space in a files pane): shows it in the workspace's preview pane if it
    /// has one, else in a new preview split to the right. The pane keeps the keyboard.
    func openFileFromTerminal(_ pane: Pane, path: String) {
        guard let workspace = workspace(id: pane.workspaceID) else { return }
        // A preview on screen, else one in the background of another place (brought to the front); never a tab of
        // the terminal's own group, which would hide the terminal.
        let ownGroup = workspace.root?.leaf(for: pane.id)?.tabs ?? [pane.id]
        let existing = workspace.visiblePanes.first { $0.kind == .preview }
            ?? workspace.orderedPanes.first { $0.kind == .preview && !ownGroup.contains($0.id) }
        do {
            try openFile(paneID: existing?.id ?? pane.id, path: path, focus: false)
            if let existing, workspace.root?.leaf(for: existing.id)?.selectTab(existing.id) == true {
                emit(.workspace(id: workspace.id))
            }
        } catch {
            NSSound.beep()
        }
    }

    /// The file shown in a preview pane (for the phone's `requestFile`; never a path from the request).
    func previewFile(paneID: String) throws -> String {
        let pane = try resolvePane(paneID)
        guard let preview = pane.preview else { throw RPCError.invalidParams("pane \(pane.id) is not a preview pane") }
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

    // MARK: - Files

    /// `files.open`: lists a local folder in a files pane split off `paneID` (default: focused pane). When `paneID` is
    /// a files pane, it shows the folder instead. A file's folder is listed with the file selected. `path` must be
    /// absolute (the CLI resolves relative paths against its cwd). With `host`, a folder on that SSH host: `path` may
    /// also be `~/…`, relative to the remote home or empty (home); it is checked by the listing, which shows errors in
    /// the pane.
    @discardableResult
    func openFolder(paneID: String? = nil, path raw: String, host rawHost: String? = nil,
                    direction: SplitDirection = .right, focus: Bool = true, tree: Bool = false,
                    recordOpener: Bool = false) throws -> PaneInfo {
        if let rawHost {
            let info = try openRemoteFolder(paneID: paneID, host: rawHost, path: raw, direction: direction, focus: focus,
                                            recordOpener: recordOpener)
            if tree { showFolderTree(paneID: info.id) }
            return info
        }
        let info = try openLocalFolder(paneID: paneID, path: raw, direction: direction, focus: focus,
                                       recordOpener: recordOpener)
        if tree { showFolderTree(paneID: info.id) }
        return info
    }

    /// File › Open Folder Tree (⌃⌘E) and the folder tree button at the bottom of the sidebar: the focused pane's folder
    /// (else the workspace's, else home) as a tree in a files pane split to the right. A files pane of the workspace that
    /// already shows its tree is focused instead of opening another; a focused files pane shows its own tree.
    @discardableResult
    func openFolderTreePane() throws -> PaneInfo {
        if focusedPane == nil { createWorkspace() }
        guard let workspace = selectedWorkspace, let source = workspace.focusedPane else {
            throw RPCError.notFound("no workspace")
        }
        if let existing = workspace.orderedPanes.first(where: { $0.files?.showsFolderTree == true }) {
            try focusPane(id: existing.id)
            return try paneInfo(id: existing.id)
        }
        if source.files != nil {
            showFolderTree(paneID: source.id)
            try focusPane(id: source.id)
            return try paneInfo(id: source.id)
        }
        if let ssh = source.ssh {
            return try openFolder(paneID: source.id, path: source.workingDirectory ?? ssh.launch.remoteCwd ?? "",
                                  host: ssh.launch.host, tree: true)
        }
        let folder = [source.workingDirectory, workspace.localWorkingDirectory]
            .compactMap { $0 }.first { $0.hasPrefix("/") && FilesPane.isFolder($0) } ?? NSHomeDirectory()
        return try openFolder(paneID: source.id, path: folder, tree: true)
    }

    /// `tree` of `files.open` (#490): the files pane shows its folder tree, from the folder it lists unless the tree
    /// it already shows holds that folder.
    private func showFolderTree(paneID: String) {
        guard let files = pane(id: paneID)?.files, !files.showsFolderTree else { return }
        files.setFolderTree(files.folder)
    }

    private func openLocalFolder(paneID: String?, path raw: String, direction: SplitDirection, focus: Bool,
                                 recordOpener: Bool) throws -> PaneInfo {
        guard raw.hasPrefix("/") else { throw RPCError.invalidParams("path must be absolute: \(raw)") }
        let path = (raw as NSString).standardizingPath
        guard FileManager.default.fileExists(atPath: path) else { throw RPCError.notFound("no such file or folder: \(path)") }
        var folder = path
        var select: [String]?
        if !FilesPane.isFolder(path) {
            folder = (path as NSString).deletingLastPathComponent
            select = [(path as NSString).lastPathComponent]
        }
        let source = try resolvePane(paneID)
        if let files = source.files, !files.isRemote {
            files.navigate(to: folder, select: select)
            if focus { try focusPane(id: source.id) }
            return try paneInfo(id: source.id)
        }
        let info = try split(paneID: source.id, direction: direction, kind: .files, cwd: folder, focus: focus,
                             recordOpener: recordOpener)
        if let select { pane(id: info.id)?.files?.navigate(to: folder, select: select) }
        return info
    }

    private func openRemoteFolder(paneID: String?, host rawHost: String, path raw: String, direction: SplitDirection,
                                  focus: Bool, recordOpener: Bool) throws -> PaneInfo {
        let host: String
        let path: String
        do {
            host = try RemoteFilesHost.validate(rawHost)
            path = try RemotePath.checked(raw)
        } catch let error as SSHLaunch.InvalidInput {
            throw RPCError.invalidParams(error.description)
        } catch let error as S3Endpoint.Invalid {
            throw RPCError.invalidParams(error.description)
        } catch let error as RemotePath.Invalid {
            throw RPCError.invalidParams(error.description)
        }
        let source = try resolvePane(paneID)
        if let files = source.files, files.host == host {
            files.waitingForConnect = false
            files.navigate(to: path.isEmpty ? "~" : path)
            if focus { try focusPane(id: source.id) }
            return try paneInfo(id: source.id)
        }
        return try split(paneID: source.id, direction: direction, kind: .files, cwd: path, focus: focus, filesHost: host,
                         recordOpener: recordOpener)
    }

    /// The files pane that Copy / Move to Other Pane of `pane` goes to: of the workspace's other files panes, the one
    /// focused most recently.
    func otherFilesPane(for pane: Pane) -> Pane? {
        guard let workspace = workspace(id: pane.workspaceID) else { return nil }
        return workspace.orderedPanes.filter { $0.files != nil && $0.id != pane.id }.max { $0.focusedAt < $1.focusedAt }
    }

    /// The terminal that files panes with Follow Terminal follow: the workspace's local terminal pane focused most
    /// recently (else the first one).
    func followedTerminal(in workspace: Workspace) -> Pane? {
        workspace.orderedPanes.filter { $0.kind == .terminal && $0.ssh == nil }.max { $0.focusedAt < $1.focusedAt }
    }

    /// `terminal` changed directory or took focus: files panes following it go there.
    private func followTerminal(_ terminal: Pane, in workspace: Workspace) {
        guard terminal.kind == .terminal, terminal.ssh == nil, let directory = terminal.workingDirectory,
              followedTerminal(in: workspace) === terminal else { return }
        for pane in workspace.orderedPanes { pane.files?.follow(directory) }
    }

    /// Follow Terminal was switched on in a files pane: go to the followed terminal's directory now.
    func followTerminal(filesPane pane: Pane) {
        guard let workspace = workspace(id: pane.workspaceID),
              let directory = followedTerminal(in: workspace)?.workingDirectory else { return }
        pane.files?.follow(directory)
    }

    // MARK: - UI commands

    func selectWorkspace(at index: Int) {
        guard workspaces.indices.contains(index) else { return }
        try? selectWorkspace(id: workspaces[index].id)
    }

    func selectAdjacentWorkspace(offset: Int) {
        guard !workspaces.isEmpty else { return }
        let current = workspaces.firstIndex { $0.id == selectedWorkspaceID } ?? 0
        let count = workspaces.count
        selectWorkspace(at: ((current + offset) % count + count) % count)
    }

    /// Focuses the pane whose attention was raised most recently.
    func jumpToLatestAttention() {
        let latest = workspaces.flatMap { $0.panes.values }
            .filter(\.attention)
            .max { ($0.attentionDate ?? .distantPast) < ($1.attentionDate ?? .distantPast) }
        if let latest { try? focusPane(id: latest.id) }
    }

    var attentionCount: Int { workspaces.reduce(0) { $0 + $1.panes.values.filter(\.attention).count } }

    /// Called when the window becomes key / the app becomes active: the visible focused pane is "seen".
    func windowDidBecomeKey() {
        if let pane = focusedPane, pane.attention {
            clearAttention(pane)
            emit(.workspace(id: pane.workspaceID))
        }
    }

    // MARK: - Pane callbacks

    func paneDidBecomeFocused(_ pane: Pane) {
        guard let workspace = workspace(id: pane.workspaceID), !pane.isClosing else { return }
        guard workspace.focusedPaneID != pane.id || pane.attention || workspace.id != selectedWorkspaceID else { return }
        let changedWorkspace = workspace.id != selectedWorkspaceID
        setSelectedWorkspace(workspace.id)
        applyFocus(pane, in: workspace)
        clearAttention(pane)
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

    // MARK: - SSH panes

    /// `remote.location`: cwd and git branch reported by the remote shell (`cmds-remote.sh prompt`).
    func setRemoteLocation(paneID: String?, cwd: String?, branch: String?) throws {
        let pane = try resolvePane(paneID)
        guard let ssh = pane.ssh else { throw RPCError.invalidParams("pane \(pane.id) is not an SSH pane") }
        pane.lastPromptReportAt = Date() // the remote shell is at its prompt (resume readiness)
        let cwd = cwd.flatMap { $0.isEmpty || $0.count > Self.maxRemoteCwdLength ? nil : $0 }
        let branch = branch.flatMap { $0.isEmpty || $0.count > Self.maxRemoteBranchLength ? nil : $0 }
        guard cwd != nil && cwd != pane.workingDirectory || branch != ssh.remoteBranch else { return }
        if let cwd { pane.workingDirectory = cwd }
        ssh.remoteBranch = branch
        paneDidChangeWorkingDirectory(pane)
    }

    /// Longer reports from a remote shell are ignored (`setRemoteLocation`).
    private static let maxRemoteCwdLength = 4096
    private static let maxRemoteBranchLength = 256

    /// Starts (or restarts) the `ssh` of an SSH pane: a new terminal surface running the same command with a fresh
    /// remote socket. The pane's restricted API socket is created on first use.
    func connectSSH(paneID: String?) throws {
        try connectSSH(pane: try resolvePane(paneID), emitChange: true)
    }

    private func connectSSH(pane: Pane, emitChange: Bool) throws {
        guard let ssh = pane.ssh else { throw RPCError.invalidParams("pane \(pane.id) is not an SSH pane") }
        guard !ssh.connected else { return }
        if !ssh.startAPI(controller: self, scope: RemoteScope(paneID: pane.id, workspaceID: pane.workspaceID)) {
            // Still connect: the terminal works, only `cmds-remote.sh` will report that it is unavailable.
            NSLog("cmds: could not create the API socket of SSH pane \(pane.id)")
        }
        let config = ssh.makeLaunchConfig(paneID: pane.id, workspaceID: pane.workspaceID,
                                          environment: terminalEnvironment(paneID: pane.id, workspaceID: pane.workspaceID))
        pane.attach(terminal: TerminalEngineProvider.shared.makeSurface(config: config))
        ssh.didConnect()
        pane.setSSHOverlay(nil)
        guard emitChange else { return }
        emit(.pane(workspaceID: pane.workspaceID, paneID: pane.id))
        emit(.workspace(id: pane.workspaceID))
        if let workspace = workspace(id: pane.workspaceID), workspace.focusedPaneID == pane.id,
           workspace.id == selectedWorkspaceID {
            pane.focus()
        }
    }

    /// The pane's `ssh` exited: keep the pane and its last screen, show the Reconnect overlay, drop agent usage
    /// reported over that connection.
    func sshDidDisconnect(_ pane: Pane) {
        guard let ssh = pane.ssh, ssh.connected else { return }
        ssh.didDisconnect()
        if pane.agentUsage != nil {
            // The agent on the server went with the connection: offer to resume it after reconnecting.
            offerResumeAfterDisconnect(pane)
            pane.agentUsage = nil
            pane.agentSource = nil
            scheduleAgentRefresh()
        }
        pane.setSSHOverlay(.disconnected)
        if let workspace = workspace(id: pane.workspaceID), workspace.focusedPaneID == pane.id,
           workspace.id == selectedWorkspaceID {
            pane.focus()
        }
        emit(.pane(workspaceID: pane.workspaceID, paneID: pane.id))
        emit(.workspace(id: pane.workspaceID))
    }

    /// Focused pane is an SSH pane whose `ssh` is not running (⌘R reconnects).
    var focusedDisconnectedSSHPane: Pane? {
        guard let pane = focusedPane, let ssh = pane.ssh, !ssh.connected else { return nil }
        return pane
    }

    /// Workspace cwd/branch from the pane: local panes ask git here, SSH panes use what their remote shell reported.
    func updateLocation(of workspace: Workspace, from pane: Pane) {
        workspace.workingDirectory = pane.workingDirectory
        if let ssh = pane.ssh {
            workspace.gitBranch = ssh.remoteBranch
        } else {
            workspace.gitBranch = pane.workingDirectory.flatMap(GitInfo.branch(at:))
        }
    }

    /// A divider was dragged; ratios are already stored in the split tree.
    func layoutDidChange(workspaceID: String) {
        emit(.workspace(id: workspaceID))
    }

    func surfaceDidClose(_ pane: Pane) {
        try? closePane(id: pane.id)
    }

    /// `category`: the macOS notification's category (its actions, e.g. `accountNotificationCategory`).
    func raiseAttention(pane: Pane, title: String?, body: String, category: String? = nil,
                        level: NotificationLevel = .info) {
        guard let workspace = workspace(id: pane.workspaceID) else { return }
        let text = [title, body].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: ": ")
        workspace.notificationText = text.isEmpty ? nil : text
        workspace.notificationPaneID = text.isEmpty ? nil : pane.id
        workspace.notificationDate = Date()
        workspace.notificationLevel = level
        emit(.notification(workspaceID: workspace.id, paneID: pane.id, title: title, body: body))
        if !isVisiblyFocused(pane) {
            pane.setAttention(true, level: level)
            updateDockBadge()
            if !NSApp.isActive {
                postUserNotification(pane: pane, workspace: workspace, title: title, body: body, category: category)
            }
            emit(.pane(workspaceID: workspace.id, paneID: pane.id))
        }
        emit(.workspace(id: workspace.id))
    }

    /// Applies results of the background metadata scan (git branch, listening ports).
    func applyMetadata(_ metadata: [String: WorkspaceMetadata]) {
        for workspace in workspaces {
            guard let update = metadata[workspace.id] else { continue }
            if workspace.isRemote {
                // cwd and branch are remote (reported by the server); only local ports (e.g. `ssh -L`) apply.
                if update.ports != workspace.ports {
                    workspace.ports = update.ports
                    emit(.workspace(id: workspace.id))
                }
                continue
            }
            if update.workingDirectory != workspace.workingDirectory { continue } // cwd moved meanwhile
            if update.gitBranch != workspace.gitBranch || update.ports != workspace.ports
                || update.gitSummary != workspace.gitSummary || update.gitOverlaps != workspace.gitOverlaps {
                workspace.gitBranch = update.gitBranch
                workspace.ports = update.ports
                workspace.gitSummary = update.gitSummary
                workspace.gitOverlaps = update.gitOverlaps
                emit(.workspace(id: workspace.id))
            }
        }
        pullRequests.update(workspaces)
        // The other workspaces' titles for the overlap tooltips (titles change without a scan).
        for workspace in workspaces where !workspace.gitOverlaps.isEmpty || !workspace.gitOverlapTitles.isEmpty {
            let titles = Dictionary(workspace.gitOverlaps.flatMap(\.workspaces).compactMap { id in
                self.workspace(id: id).map { (id, DefaultTitle.localized($0.title)) }
            }, uniquingKeysWith: { first, _ in first })
            if titles != workspace.gitOverlapTitles {
                workspace.gitOverlapTitles = titles
                emit(.workspace(id: workspace.id))
            }
        }
    }

    /// Applies a resource-usage sample (from the same background scan). Workspaces missing from `usage`
    /// had no live process. `system` is nil until the sampler has two readings. `processes`: every process started
    /// from our terminals (#193).
    func applyResourceUsage(_ usage: [String: ResourceUsage], system: SystemSample?, processes: [ScannedProcess] = []) {
        for workspace in workspaces { workspace.applyUsage(usage[workspace.id]) }
        scannedProcesses = processes
        if let system {
            systemSample = system
            systemStats = system.stats
            checkMemoryPressure(system)
        }
        usageSubject.send()
    }

    // MARK: - Session

    func sessionState() -> SessionState {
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
        let states = workspaces.compactMap { workspace -> SessionState.WorkspaceState? in
            guard let root = workspace.root else { return nil }
            let agentSessions = root.paneIDs.enumerated().compactMap { index, id -> SessionState.PaneAgentSession? in
                guard let pane = workspace.panes[id], let session = savedAgentSession(pane) else { return nil }
                // Working now, or restored as cut off and not told to continue yet.
                let interrupted = pane.agentActivity == .busy || pane.resumeInterrupted
                // Always written (absent: saved by an older cmds, which the transcript then tells).
                return SessionState.PaneAgentSession(paneIndex: index, session: session, interrupted: interrupted,
                                                     switchResuming: pane.accountSwitch?.saved,
                                                     lineage: pane.sessionLineage.isEmpty ? nil : pane.sessionLineage)
            }
            let paneAccounts = root.paneIDs.enumerated().compactMap { index, id -> SessionState.PaneAccount? in
                guard let pane = workspace.panes[id], pane.ssh == nil, let account = pane.claudeAccount else { return nil }
                return SessionState.PaneAccount(paneIndex: index, account: account)
            }
            let paneProfiles = root.paneIDs.enumerated().compactMap { index, id -> SessionState.PaneProfile? in
                guard let pane = workspace.panes[id], pane.ssh == nil, let profile = pane.profileForOpenedPages else { return nil }
                return SessionState.PaneProfile(paneIndex: index, profile: profile)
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
                environment: workspace.environment.isEmpty ? nil : workspace.environment.lines,
                browserProfile: workspace.browserProfile, separateSignIns: workspace.separateSignIns,
                chosenBrowserProfile: workspace.chosenBrowserProfile.map { $0 ?? "" }, group: workspace.group,
                chatPanes: chatPanes.isEmpty ? nil : chatPanes)
        }
        var state = SessionState(workspaces: states, selectedIndex: workspaces.firstIndex { $0.id == selectedWorkspaceID })
        let groups = Set(workspaces.compactMap(\.group))
        let collapsed = collapsedGroups.filter(groups.contains).sorted()
        state.collapsedGroups = collapsed.isEmpty ? nil : collapsed
        saveTiling(into: &state, savedWorkspaces: workspaces.filter { $0.root != nil })
        return state
    }

    /// Recreates workspaces from a saved session (cwd + layout; running programs are not restored).
    func restore(_ state: SessionState) {
        let restored = restoreWorkspaces(state, resumeMode: AgentResumeSettings.mode)
        collapsedGroups = Set(state.collapsedGroups ?? [])
        normalizeGroups()
        selectedWorkspaceID = restored[safe: state.selectedIndex ?? 0]?.id ?? workspaces.first?.id
        if let group = selectedWorkspace?.group { collapsedGroups.remove(group) }
        restoreTiling(state, workspaces: restored)
        emit(.workspaces)
        focusSelectedPaneView()
    }

    /// Appends the workspaces of `state` (after any existing ones) and applies their agent sessions with `resumeMode`.
    /// Does not select, emit or focus; returns the new workspaces in order. Also used by `state.import`.
    func restoreWorkspaces(_ state: SessionState, resumeMode: AgentResumeMode) -> [Workspace] {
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
        // Panes that will be background tabs: browsers among them load their page only when first shown.
        var background: Set<Int> = []
        func build(_ node: SessionState.Node, in workspace: Workspace) -> SplitNode {
            if case .split = node {} else { leafIndex += 1 }
            switch node {
            case .terminal(let cwd):
                let account = accounts[leafIndex - 1]
                return SplitNode(paneID: makePane(kind: .terminal, in: workspace, cwd: existing(cwd), command: nil, url: nil,
                                                  account: account, profile: profiles[leafIndex - 1]).id)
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
            workspace.browserProfile = saved.browserProfile
            // Saved before workspaces had their own sign-ins (or imported from then): they keep the shared data.
            workspace.separateSignIns = saved.separateSignIns ?? false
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
            restoreAgentSessions(saved.agentSessions, in: workspace, mode: resumeMode)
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
    }

    // MARK: - Internals

    private var isWindowKey: Bool { NSApp.isActive && window?.isKeyWindow == true }

    /// A command ended in `pane` (shell integration): a long one in a pane you are not looking at lights its ring and
    /// notifies, as a program's own notification would (`LongCommand`).
    func paneCommandFinished(_ pane: Pane, exitCode: Int?, duration: TimeInterval) {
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
                       level: failed ? .error : (exitCode == nil ? .info : .success))
    }

    private func isVisiblyFocused(_ pane: Pane) -> Bool {
        isWindowKey && pane.workspaceID == selectedWorkspaceID && focusedPane === pane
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
                          emulation: BrowserEmulation? = nil, deferLoad: Bool = false, profile: String? = nil) -> Pane {
        let id = makePaneID()
        let pane: Pane
        switch kind {
        case .terminal:
            // The workspace's own variables first (#174 G23): cmds' own (`CMDS_*`, PATH) are set over them.
            var environment = workspaceVariables(workspace).merging(terminalEnvironment(paneID: id, workspaceID: workspace.id)) { $1 }
            // An account on the default directory is plain `claude` (`ClaudeAccounts.isDefaultConfigDir`, #360).
            if let account, !ClaudeAccounts.isDefaultConfigDir(account.configDir) {
                environment[ClaudeAccounts.configDirVariable] = ClaudeAccounts.expandedPath(account.configDir)
            }
            let config = TerminalLaunchConfig(workingDirectory: cwd, command: command, environment: environment)
            pane = Pane(id: id, workspaceID: workspace.id, terminal: TerminalEngineProvider.shared.makeSurface(config: config))
            pane.claudeAccount = account?.name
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
        }
        pane.controller = self
        workspace.panes[id] = pane
        return pane
    }

    private func terminalEnvironment(paneID: String, workspaceID: String) -> [String: String] {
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
        if isWindowKey, workspace.id == selectedWorkspaceID { clearAttention(pane) }
    }

    func clearAttention(_ pane: Pane) {
        guard pane.attention else { return }
        pane.setAttention(false)
        updateDockBadge()
        emit(.pane(workspaceID: pane.workspaceID, paneID: pane.id))
    }

    /// Makes the selected workspace's focused pane first responder (after the UI has rebuilt).
    func focusSelectedPaneView() {
        focusedPane?.focus()
    }

    private func updateDockBadge() {
        let count = attentionCount
        NSApp.dockTile.badgeLabel = count > 0 ? String(count) : nil
    }

    private func postUserNotification(pane: Pane, workspace: Workspace, title: String?, body: String, category: String?) {
        let content = UNMutableNotificationContent()
        content.title = title ?? workspace.displayTitle
        content.subtitle = title == nil ? "" : workspace.displayTitle
        content.body = body
        content.sound = .default
        content.userInfo = ["paneID": pane.id]
        if let category { content.categoryIdentifier = category }
        #if DEBUG
        // Tests (`debug.schedule_clock` with `capture`): kept, not shown, so nothing appears on screen.
        if debugCapturesNotifications {
            debugNotifications.append(["title": .string(content.title), "body": .string(body), "pane": .string(pane.id)])
            return
        }
        #endif
        let request = UNNotificationRequest(identifier: "cmds.\(pane.id).\(UUID().uuidString)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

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

    /// Validates a path from the API: absolute, an existing file (not a folder).
    static func checked(path raw: String, format: PreviewFormat?) throws -> PreviewTarget {
        guard raw.hasPrefix("/") else { throw RPCError.invalidParams("path must be absolute: \(raw)") }
        let path = (raw as NSString).standardizingPath
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
            throw RPCError.notFound("no such file: \(path)")
        }
        guard !isDirectory.boolValue else { throw RPCError.invalidParams("\(path) is a folder, not a file") }
        return PreviewTarget(path: path, format: format)
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
