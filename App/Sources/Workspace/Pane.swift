import AppKit
import CmdsCore

/// One pane of a workspace: a terminal surface, a browser, a file preview or a files list, hosted in a
/// `PaneContainerView`.
@MainActor
final class Pane {
    let id: String
    /// Changes only when the pane is moved to another workspace (AppController+PaneMove, #218). Programs in the pane
    /// keep the `CMDS_WORKSPACE_ID` they started with.
    var workspaceID: String
    let kind: PaneKind
    /// nil for browsers, and for an SSH pane restored from the session until the user connects it.
    private(set) var terminal: TerminalSurface?
    let browser: BrowserPane?
    /// Set for preview panes (a local file).
    let preview: PreviewPane?
    /// Set for files panes (a folder on this Mac or an SSH host); `workingDirectory` is the folder.
    let files: FilesPane?
    let mail: MailPane?
    /// Set for SSH panes (docs/internals/ssh.md); `workingDirectory` is then a path on the remote host.
    let ssh: SSHSession?
    let container: PaneContainerView
    /// The project's files when the last prompt was sent here (#1366).
    let lastPromptFiles = LastPromptFiles()

    var title: String
    /// The folder of a mail pane as last saved.
    private var savedMail: String?
    var workingDirectory: String?
    /// When an agent opened this browser tab (`AppController.closeOldAgentTabs` closes the oldest); nil: restored or
    /// not an agent's.
    var agentTabOrder: Int?
    private(set) var attention = false
    private(set) var attentionDate: Date?
    private(set) var attentionKind: AttentionKind?
    /// A failure that came while a question was marked, which stays in front (#1358).
    var failureBehindQuestion: (level: NotificationLevel, date: Date)?
    /// Set while the app tears the pane down, so surface close callbacks are ignored.
    var isClosing = false
    /// SSH panes (#919): whether the host answers the keys typed, the task that looks, a Dismiss of its bar, and a
    /// Reconnect that waits for the old `ssh` to exit.
    var sshAnswer = SSHAnswerWatch()
    var sshAnswerTask: Task<Void, Never>?
    var sshNoAnswerDismissed = false
    var reconnectAfterSSHExit = false
    /// Usage of the coding agent running here (Claude Code via `agent.report`, Codex from its session file).
    var agentUsage: AgentUsage?
    var agentSource: AgentSource?
    /// The session file of the Codex running here (`CodexWatchResult.paths`), nil when none runs: what its chat view
    /// shows (#593). Not saved.
    var codexRolloutPath: String?
    /// That file may be another Codex's in the same folder (`CodexSessionDoubt`): the chat does not show it.
    var codexSessionInDoubt = false
    /// That file has no turn since this Codex began (`CodexSessionDoubt.isOlder`): the chat is empty until the first message, as in a new session.
    var codexSessionIsOlder = false
    /// The pane was shown as a chat when cmds last saved (`SessionState.WorkspaceState.chatPanes`): the id of the
    /// agent session remembered with it, whose chat comes back once that session runs here again
    /// (`AppController.restoreChatIfWanted`). Cleared when shown, by Show CLI, or when another session runs here.
    var chatWanted: String?
    /// The chat's reading position when its CLI was shown (#695), for the same session's next chat view.
    var chatPosition: (key: String, position: ChatTranscriptView.Position)?
    /// The message box's text when its CLI was shown, for the next chat view here (#1028).
    var chatDraft: String?
    /// When the agent's turn began, for the chat view's working badge (#1028); kept across chat views. Not saved.
    let chatTurnClock = ChatTurnClock()
    /// Every chat view of the agent here, its own and the console's (#1118): a send or a pick from one updates the
    /// others at once. Weak.
    let chatViews = NSHashTable<ChatTranscriptView>.weakObjects()
    /// A message is pasted into the agent's prompt and its Return is still to come (`AppController.chatSend`): another
    /// waits, so two never land in one prompt.
    var chatSendInFlight = false
    /// The screens periodic checks read (#1158): the chat view's tick (styled rows) and the limit scan (text), taken
    /// again while nothing says the screen changed (`ScreenReadCache`); cleared by the agent's hooks.
    let chatScreenCache = ScreenReadCache<[StyledRow]?> { old, new in
        old?.count == new?.count && zip(old ?? [], new ?? []).allSatisfy { $0.text == $1.text && $0.runs == $1.runs }
    }
    let limitScreenCache = ScreenReadCache<String>(same: ==)
    /// The limit scan's rows of the last screen it read, cleaned and matched (#1179).
    let limitLineMemo = ClaudeLimitLineMemo()
    /// Hook events, title glyphs and reports of the agent here; `agentActivity` is derived from them
    /// (`AppController.updateAgentActivity`).
    var agentSignals = AgentSignals()
    var agentActivity: AgentActivity = .none
    /// The busy agent only repeats a request that fails (`AgentTurnError.retrying`), read by the usage-limit scan (#1481).
    var agentRetrying = false
    /// An agent was seen here in this run.
    var agentEverSeen = false
    /// Claude Code subagents of the agent here, by start (AppController+Subagents). Not saved.
    var subagents: [SubagentTrack] = []
    /// The agent's task: its terminal title without the status glyph (Claude Code: `✳ <topic>`).
    private(set) var agentTopic: String?

    // Resuming agent sessions (AppController+AgentSessions.swift, docs/guide/ai-agents.md "Resuming sessions").
    /// The resumable agent session that ran here last (Claude Code / Codex / Antigravity with a session id). Saved in the session.
    var agentSession: AgentSession?
    /// The agent process `agentSession.flags` were read from (#919): another one (a restart of the agent, a resume
    /// typed by hand) is read again, so options left out since are not brought back.
    var agentFlagsProcess: (pid: pid_t, startedAt: Date)?
    /// Its options are being read (`readLaunchFlags`): once at a time.
    var isReadingAgentFlags = false
    /// A session from the previous run (or from before an SSH disconnect) offered for resuming.
    var resumeOffer: AgentSession?
    /// Resume was requested (button, `agent.resume`, mode Always): typed once the shell prompt is ready.
    var resumeRequestedAt: Date?
    /// cmds asked for it itself as it started (Resume Always): two at a time (`ResumeTurns`, #1357).
    var resumeAtLaunch = false
    /// A resume typed here whose agent has not reported yet (#1345).
    var resumeWatch: ResumeWatch?
    /// The mark that watch set, by its time: only this one is the watch's to clear.
    var resumeWatchMark: Date?
    /// When Claude Code was last seen at a question of its start, before its first report.
    var startQuestionAt: Date?
    /// The command the resume bar shows, worked out once per offer: a session of the home folder is looked up in its transcript.
    var shownResume: (session: String, cwd: String?, command: String)?
    /// Session typed into this pane in this run (never typed twice).
    var resumedSessionID: String? { didSet { resumedAt = resumedSessionID == nil ? nil : Date() } }
    /// When cmds typed that resume: until the agent works, a limit line on screen is its transcript's (#1216).
    private(set) var resumedAt: Date?
    /// Readiness check: the screen text and since when it has not changed.
    var resumeScreen = ScreenStability()
    /// When the pane's terminal was created (the shell needs a moment to print its prompt).
    var terminalStartedAt = Date()
    /// When text was last sent here from outside (`pane.send_text`), #1305.
    var textSentAt = Date.distantPast
    /// When cmds last started a new shell here because the old one was cut off under an agent (#942).
    var shellRestartedAt: Date?
    /// How often in a row that happened (#1217).
    var shellRestarts = ShellRestartCount()
    /// The pane was started with a command (`cmds new --command claude`, an assistant action), not a shell: its
    /// program ending is the pane ending, never restarted (#942).
    var startedWithCommand = false
    /// The session `forgetAgentSession` last dropped and when: brought back when the shell turns out to have been
    /// cut off under it (#942). Not saved.
    var forgottenSession: (session: AgentSession, at: Date)?
    /// Last `remote.location` from the remote shell's prompt hook (SSH panes).
    var lastPromptReportAt: Date?
    /// The lastSeen of `agentSession` as last saved, to save again only now and then.
    var agentSessionSavedAt: Date?

    /// An agent started here on a local model (File › New Agent on Local Model…, #1121): its reports carry no cost and
    /// no account limits, and the pane shows the model and "local". Kept until that agent ends (the launch's command
    /// finishes with no agent left on the terminal, the terminal shows its own shell with no agent, the shell exits or
    /// is restarted, or the typing failed); not saved: a restart ends the agent. Its sessions are never remembered for
    /// resuming (`AppController.localModelSessionIDs`): a resume would not go through Ollama.
    /// `since`: when the launch was typed (nil while it waits in the pane queue).
    var localModel: (launch: LocalModelLaunch, since: Date?)?

    // Claude accounts (AppController+Accounts.swift, docs/guide/ai-agents.md "Several Claude accounts").
    /// The account Claude Code runs under here: given when the pane was created (its shell has the account's
    /// `CLAUDE_CONFIG_DIR`), set by a switch, or learned from the status line. Saved in the session.
    var claudeAccount: String?
    /// Terminal panes: the login profile (`BrowserProfile`) of browser pages opened from here (`browser.open`, the MCP
    /// server's browser_open); nil for the shared default data. Saved in the session.
    var browserProfile: String?
    /// `browserProfile` was set on purpose (`browser.profile`, also to the shared data): pages opened from this terminal
    /// then never get the workspace's profile instead.
    var browserProfileChosen = false
    /// The profile a browser opened from this pane starts with: a browser's own, a terminal's `browserProfile`.
    var profileForOpenedPages: String? { browser?.profile ?? (kind == .terminal ? browserProfile : nil) }
    /// Limit lines already handled in this pane, per account: Claude Code keeps showing them, also after the reset
    /// (#1216).
    var seenLimitLines = SeenLimitLines()
    /// When this pane last hit an account limit (a new limit line, #858): team order checks tell a turn it stopped.
    var limitHitAt: Date?
    /// After a switch: limit lines that are not the new account's: the previous account's, and every one the resumed
    /// session shows again from its transcript (also older limits of the conversation). Ignored while on screen.
    var carriedLimitLines: Set<String> = []
    /// The last status-line report of the pane's own Claude Code, and who it came from. Another's (one begun in the background) says
    /// nothing about the messages on this screen (#1434).
    var ownClaudeReport: (speaker: ClaudeAccountLimit.Speaker, usage: AgentUsage)?
    /// When a switch finished, until Claude Code works on a prompt under the new account (a hook, the spinner or an API
    /// call after it): every limit line on screen is carried (the resumed session replays its transcript, which can
    /// hold the previous account's limit messages). Nil otherwise.
    var holdsLimitLinesSince: Date?
    /// An account switch offered or in progress.
    var accountSwitch: AccountSwitch?
    /// The last usage report came from a process on this pane's terminal (#865): only then may its context figure
    /// lead to an automatic compaction. Codex's figure, read by cmds from its session file, counts as its own.
    var agentReportIsOwn = false
    /// When the person last acted in this pane's chat on the phone, as noted for the terminal (`lastKeyDownAt`, #1282).
    var phoneChatActedAt: Date?
    /// When the phone last picked an option of a question here.
    var phonePickedAt: Date?
    /// The account its Claude Code's reported config directory names, kept between reports (#1165).
    var accountLookup = ClaudeAccountLookup()
    /// Automatic compaction's state for this pane (`ContextWatchRunner`).
    var contextCrossing = ContextWatch.Crossing()
    /// The ids of the conversation cmds resumed here, oldest first: the resumed session and the copies Claude Code
    /// made of it (`SessionLineage`, #858). Saved; cleared when the agent exits, the offer is dismissed or a new
    /// session that is no copy appears.
    var sessionLineage: [String] = []
    /// A new id the pane reported whose transcript is being checked for being a copy of the lineage.
    var lineageCheck: String?
    /// The first session the pane reports after cmds typed a resume is checked whatever the time; later ones until
    /// this time (10 minutes after the resume, or after the account question was last seen).
    var lineageAwaitsReport = false
    var lineageWatchUntil: Date?

    /// The tag a schedule names this pane by (`PaneTarget.tag`, `ContinueSession.paneTag`; local terminal panes only).
    /// Given when a schedule first names the pane; saved in the session, so it survives a relaunch (pane ids do not).
    var scheduleTag: String?
    /// The session restored here was cut off while working; until it is told to continue (or the agent ran again),
    /// later saves keep saying so. `continueAfterResume`: tell it once resumed (Resume Always).
    var resumeInterrupted = false
    /// Restarts in a row after which the agent was told to go on, saved with the session.
    var restartNotes = RestartNotes()
    var continueAfterResume = false
    /// What it is told then (`ResumeNote`), and the name of that run in the schedule history.
    var continueNote: String?
    var continueTitle: String?

    /// The terminal pane an API request (`browser.open`, `pane.open_file`, …) opened this browser, preview or files
    /// pane from: the agent there may close it (`pane.close` with `openedBy`, `cmds mcp` close_pane; #165). Saved in
    /// the session.
    var openedBy: String?

    /// The program's progress report (OSC 9;4) and when it came; cleared when the program removes it or after
    /// `TerminalProgress.staleAfter` without an update.
    private(set) var progress: TerminalProgress?
    private(set) var progressAt: Date?
    private var progressExpiry: DispatchWorkItem?
    /// Its run of the workspace's check command (#1369); nil in every other pane.
    var check: CheckRun?
    /// When `check` changed, and the queue's item that types it: another command there is not the check, whatever it says it is from.
    var checkDate = Date.distantPast
    var checkItemID: String?
    /// The last command that finished (shell integration, OSC 133;D) and those waiting for the next one.
    private(set) var lastCommand: FinishedCommand?
    private var commandWaiters: [(FinishedCommand?) -> Void] = []

    /// Last time the pane took focus (the "other" files pane is the one used most recently).
    var focusedAt = Date.distantPast

    weak var controller: AppController? {
        didSet {
            container.dragHandle.title = { [weak self] in self.map { $0.agentTopic ?? DefaultTitle.localized($0.title) } ?? "" }
            container.dragHandle.onDraggedOutOfWindow = { [weak self] in
                guard let self else { return }
                self.controller?.movePaneToNewWorkspaceFromUI(paneID: self.id)
            }
        }
    }

    /// The find bar (⌘F) of a terminal pane.
    private(set) lazy var find = TerminalFind(pane: self)

    init(id: String, workspaceID: String, terminal: TerminalSurface, ssh: SSHSession? = nil) {
        self.id = id
        self.workspaceID = workspaceID
        kind = .terminal
        self.terminal = terminal
        browser = nil
        preview = nil
        files = nil
        mail = nil
        self.ssh = ssh
        title = ssh.map { $0.launch.label } ?? (terminal.title.isEmpty ? "Terminal" : terminal.title)
        workingDirectory = ssh == nil ? terminal.workingDirectory : ssh?.launch.remoteCwd
        container = PaneContainerView(paneID: id, content: terminal.view)
        terminal.delegate = self
    }

    /// An SSH pane without a terminal yet (restored from the session; connects when the user asks).
    init(id: String, workspaceID: String, ssh: SSHSession) {
        self.id = id
        self.workspaceID = workspaceID
        kind = .terminal
        terminal = nil
        browser = nil
        preview = nil
        files = nil
        mail = nil
        self.ssh = ssh
        title = ssh.launch.label
        workingDirectory = ssh.launch.remoteCwd
        let placeholder = NSView()
        LayerColors.set(placeholder, background: .textBackgroundColor)
        container = PaneContainerView(paneID: id, content: placeholder)
    }

    /// Replaces the terminal surface (SSH reconnect); the old one is closed without close callbacks.
    func attach(terminal newTerminal: TerminalSurface) {
        find.reset()
        if let old = terminal {
            old.delegate = nil
            old.close()
        }
        terminal = newTerminal
        terminalStartedAt = Date()
        resumeScreen.reset()
        newTerminal.delegate = self
        container.setContent(newTerminal.view)
    }

    /// Shows or hides the SSH overlay (Disconnected / Not connected).
    func setSSHOverlay(_ state: SSHOverlayView.State?) {
        guard let state, let ssh else {
            container.setOverlay(nil)
            return
        }
        let overlay = SSHOverlayView(host: ssh.launch.host, state: state)
        overlay.onReconnect = { [weak self] in
            guard let self else { return }
            try? self.controller?.connectSSH(paneID: self.id)
        }
        overlay.onClose = { [weak self] in
            guard let self else { return }
            try? self.controller?.closePane(id: self.id)
        }
        overlay.onFocus = { [weak self] in
            guard let self else { return }
            self.controller?.paneDidBecomeFocused(self)
        }
        container.setOverlay(overlay)
    }

    /// SSH panes, and files panes on an SSH host (`workingDirectory` is then a path there).
    var remoteInfo: RemoteInfo? {
        if let files, let host = files.host {
            return RemoteInfo(host: host, connected: !files.waitingForConnect && files.connectionError == nil)
        }
        return ssh.map { RemoteInfo(host: $0.launch.host, connected: $0.connected, branch: $0.remoteBranch) }
    }

    init(id: String, workspaceID: String, browser: BrowserPane) {
        self.id = id
        self.workspaceID = workspaceID
        kind = .browser
        terminal = nil
        ssh = nil
        preview = nil
        files = nil
        mail = nil
        self.browser = browser
        browser.paneID = id
        title = "Browser"
        container = PaneContainerView(paneID: id, content: browser)
        // `[unowned browser]` here and below: the pane keeps its view, and a strong capture made the view keep
        // itself, so a closed pane's web view and WebContent process lived until quit (#338).
        browser.onStateChange = { [weak self, unowned browser] in
            guard let self else { return }
            self.title = browser.pageTitle.isEmpty ? (browser.currentURL?.host ?? "Browser") : browser.pageTitle
            self.controller?.paneDidChange(self)
        }
        browser.onFocus = { [weak self] in
            guard let self else { return }
            self.controller?.paneDidBecomeFocused(self)
        }
        browser.onEmulationChange = { [weak self] in self?.controller?.scheduleSave() }
        browser.defaultWatchFolder = { [weak self] in
            guard let self else { return nil }
            return self.controller?.defaultWatchFolder(for: self)
        }
        // A `_blank` link: a new tab of this pane (Settings › Browser › Open new pages in tabs), else a browser split
        // beside it; focused only when this pane has the focus (an agent's click in a background pane does not take
        // the keyboard, #235).
        browser.onOpenInNewPane = { [weak self] url in
            guard let self, let controller = self.controller else { return nil }
            let focus = controller.focusedPane === self
            let opened = try? controller.openBrowser(paneID: self.id, url: url.absoluteString, focus: focus)
            return opened.flatMap { controller.pane(id: $0.id)?.browser }
        }
        browser.onUserNavigated = { [weak self] in
            guard let self, self.openedBy != nil else { return }
            self.openedBy = nil
            self.controller?.scheduleSave()
        }
        browser.onFaviconChange = { [weak self] in
            guard let self else { return }
            self.controller?.paneDidChange(self)
        }
        browser.onDeveloperAction = { [weak self] action in
            guard let self else { return }
            self.controller?.runDeveloperAction(action, paneID: self.id)
        }
        browser.onOpenInNewTab = { [weak self] url in
            guard let self, let controller = self.controller else { return }
            _ = try? controller.newTab(paneID: self.id, kind: .browser, url: url.absoluteString, focus: false)
        }
        browser.onPointAtElement = { [weak self] report in
            guard let self, let controller = self.controller else {
                return .copied(reason: String(localized: "no terminal"))
            }
            return controller.deliverElementPoint(report, fromBrowser: self.id)
        }
        browser.pointTargetName = { [weak self] in
            guard let self, let controller = self.controller else { return nil }
            return controller.pointTarget(forBrowser: self.id).map(controller.pointTargetName)
        }
    }

    init(id: String, workspaceID: String, preview: PreviewPane) {
        self.id = id
        self.workspaceID = workspaceID
        kind = .preview
        terminal = nil
        ssh = nil
        browser = nil
        files = nil
        mail = nil
        self.preview = preview
        title = preview.displayName
        container = PaneContainerView(paneID: id, content: preview)
        preview.onStateChange = { [weak self, unowned preview] in
            guard let self else { return }
            self.title = preview.displayName
            self.controller?.paneDidChange(self)
        }
        preview.onFocus = { [weak self] in
            guard let self else { return }
            self.controller?.paneDidBecomeFocused(self)
        }
        preview.onMapAction = { [weak self] action, path in self?.controller?.confirmMapAction(action, file: path) }
        preview.onMapOrder = { [weak self] id in self?.controller?.showMapOrder(id) }
    }

    init(id: String, workspaceID: String, mail: MailPane) {
        self.id = id
        self.workspaceID = workspaceID
        kind = .mail
        terminal = nil
        ssh = nil
        browser = nil
        preview = nil
        files = nil
        self.mail = mail
        title = mail.model.title
        container = PaneContainerView(paneID: id, content: mail)
        mail.onStateChange = { [weak self, unowned mail] in
            guard let self, self.title != mail.model.title || self.savedMail != mail.model.saved?.folder else { return }
            self.title = mail.model.title
            self.savedMail = mail.model.saved?.folder
            self.controller?.paneDidChange(self)
        }
        mail.onFocus = { [weak self] in
            guard let self else { return }
            self.controller?.paneDidBecomeFocused(self)
        }
        mail.model.onArrival = { [weak self] count in
            guard let self else { return }
            self.controller?.mailArrived(self, count: count)
        }
        mail.model.agents = { [weak self] in self.flatMap { $0.controller?.mailTargets(for: $0) } ?? [] }
        mail.model.onHandOver = { [weak self] handed, target in self.flatMap { $0.controller?.handOverMail(handed, to: target, from: $0) } }
        mail.model.onOpenPage = { [weak self] url in
            guard let self else { return }
            _ = try? self.controller?.openBrowser(paneID: self.id, url: url.absoluteString)
        }
    }

    init(id: String, workspaceID: String, files: FilesPane) {
        self.id = id
        self.workspaceID = workspaceID
        kind = .files
        terminal = nil
        ssh = nil
        browser = nil
        preview = nil
        mail = nil
        self.files = files
        title = files.title
        workingDirectory = files.folder
        container = PaneContainerView(paneID: id, content: files)
        files.onStateChange = { [weak self, unowned files] in
            guard let self else { return }
            self.title = files.title
            self.workingDirectory = files.folder
            self.controller?.paneDidChange(self)
        }
        files.onFocus = { [weak self] in
            guard let self else { return }
            self.controller?.paneDidBecomeFocused(self)
        }
        files.onFollowEnabled = { [weak self] in
            guard let self else { return }
            self.controller?.followTerminal(filesPane: self)
        }
        files.otherPane = { [weak self] in
            guard let self else { return nil }
            return self.controller?.otherFilesPane(for: self)?.files
        }
        files.onPreview = { [weak self] path in
            guard let self else { return }
            self.controller?.openFileFromTerminal(self, path: path)
        }
        files.onOpenTerminal = { [weak self] folder in
            guard let self else { return }
            _ = try? self.controller?.split(paneID: self.id, direction: .down, kind: .terminal, cwd: folder)
        }
        files.onOpenSSHTerminal = { [weak self] host, folder in
            guard let self, let launch = try? SSHLaunch(host: host, remoteCwd: folder) else { return NSSound.beep() }
            _ = try? self.controller?.split(paneID: self.id, direction: .down, kind: .terminal, ssh: launch)
        }
    }

    var url: String? { browser?.currentURL?.absoluteString }

    func focus() {
        if let overlay = container.overlay, let window = overlay.window {
            window.makeFirstResponder(overlay)
        } else if let terminal {
            terminal.focus()
        } else if let preview {
            preview.focus()
        } else if let files {
            files.focus()
        } else if let mail {
            mail.focus()
        } else {
            browser?.focus()
        }
    }

    func setAttention(_ lit: Bool, kind: AttentionKind = .notice, level: NotificationLevel = .info, at date: Date = Date()) {
        if lit, attention, !AttentionKind.replaces(attentionKind, with: kind) {
            if kind == .failure { failureBehindQuestion = (level, date) }
            return
        }
        if !lit { failureBehindQuestion = nil }
        attention = lit
        attentionKind = lit ? kind : nil
        attentionDate = lit ? date : nil
        container.mark = attentionKind.flatMap { StateMark.of(calls: [$0], activity: nil) }
        container.attention = lit
    }

    func info(focused: Bool) -> PaneInfo {
        let group = controller?.workspace(id: workspaceID)?.root?.leaf(for: id).flatMap { $0.isTabGroup ? $0 : nil }
        var info = PaneInfo(id: id, kind: kind, title: title, focused: focused, attention: attention,
                        workingDirectory: workingDirectory, url: url, agent: agentUsage, remote: remoteInfo,
                        file: preview?.path, account: localModel == nil ? claudeAccount : nil, openedBy: openedBy,
                        tabs: group?.tabs, background: group.map { $0.paneID != id ? true : nil } ?? nil,
                        suspended: browser?.isSuspended == true ? true : nil, profile: profileForOpenedPages,
                        progress: progress, lastCommand: lastCommand, tag: scheduleTag,
                        chat: chatSource.map { $0.agent.rawValue })
        info.localModel = localModel?.launch.model
        info.attentionKind = attentionKind
        return info
    }

    /// Releases the underlying surface without triggering `terminalSurfaceDidClose` handling.
    func tearDown() {
        isClosing = true
        let waiting = commandWaiters
        commandWaiters = []
        for waiter in waiting { waiter(nil) }  // the pane is gone: no command will finish
        if kind == .terminal { find.reset() }
        container.removeFromSuperview()
        if let terminal {
            terminal.delegate = nil
            terminal.close()
        }
        browser?.tearDown()
        preview?.tearDown()
        files?.tearDown()
        mail?.tearDown()
        ssh?.stopAPI()
    }
}

extension Pane: TerminalSurfaceDelegate {
    func terminalSurface(_ surface: TerminalSurface, didChangeTitle title: String) {
        guard surface === terminal, !title.isEmpty, title != self.title else { return }
        let parsed = AgentTitle.parse(title)
        let previous = AgentTitle.parse(self.title)
        self.title = title
        let now = Date()
        if let glyph = parsed.glyph {
            if previous.glyph != nil, previous.topic == parsed.topic {
                // Only the glyph changed: the spinner animates. No pane change (that would rebuild the sidebar for
                // every frame); the activity is re-derived instead.
                agentSignals.noteSpinnerFrame(glyph, at: now)
                controller?.updateAgentActivity(self, now: now)
                return
            }
            agentSignals.titleGlyph = glyph
            agentSignals.titleChangedAt = now
        } else if agentSignals.titleGlyph != nil {
            // The agent's title is gone: the shell took the terminal back, the agent exited.
            agentSignals.titleGlyph = nil
            agentSignals.titleChangedAt = nil
            if agentUsage == nil { agentSignals.endedAt = now }
        }
        agentTopic = parsed.topic
        controller?.updateAgentActivity(self, now: now, emitChange: false)
        controller?.paneDidChange(self)
    }

    /// A spinner frame taken during libghostty's tick (#1173): what `didChangeTitle` does with it, when that is only
    /// noting the frame. The agent is busy and stays so (`AgentSignals.isSpinning`), so `updateAgentActivity` would
    /// change nothing, unless a notice of this pane is up (which it may clear): that frame, any other title and a
    /// spinner of a pane not busy yet go the usual way.
    func terminalSurface(_ surface: TerminalSurface, tookSpinnerFrame title: String) -> Bool {
        guard surface === terminal, !title.isEmpty, title != self.title, agentActivity == .busy, !attention,
              let glyph = AgentTitle.spinnerFrame(from: self.title, to: title) else { return false }
        let now = Date()
        var signals = agentSignals
        signals.noteSpinnerFrame(glyph, at: now)
        guard signals.isSpinning(at: now), controller?.workspace(id: workspaceID)?.notificationPaneID != id else {
            return false
        }
        agentSignals = signals
        self.title = title
        return true
    }

    /// A new shell replaced one cut off under its agent (#942): the agent's title and topic went with the old one.
    func resetAgentTitle() {
        title = "Terminal"
        agentTopic = nil
    }

    /// A key binding of the user's terminal config (`start_search`, `search_selection`) opens the find bar.
    func terminalSurface(_ surface: TerminalSurface, didRequestSearch needle: String?) {
        guard surface === terminal else { return }
        find.open(needle: needle)
    }

    func terminalSurface(_ surface: TerminalSurface, searchDidUpdate total: Int?, selected: Int?) {
        guard surface === terminal else { return }
        find.engineDidUpdate(total: total, selected: selected)
    }

    func terminalSurfaceDidReceiveKeyInput(_ surface: TerminalSurface) {
        guard surface === terminal else { return }
        controller?.paneDidReceiveKeyInput(self)
    }

    func terminalSurface(_ surface: TerminalSurface, didChangeWorkingDirectory path: String) {
        guard surface === terminal, path != workingDirectory else { return }
        // OSC 7 from a remote shell must say `localhost` (libghostty drops other hosts); the path is remote.
        if ssh != nil, ssh?.remoteBranch != nil { ssh?.remoteBranch = nil }
        workingDirectory = path
        controller?.paneDidChangeWorkingDirectory(self)
    }

    func terminalSurface(_ surface: TerminalSurface, didReportProgress progress: TerminalProgress?) {
        guard surface === terminal else { return }
        setProgress(progress)
    }

    func setProgress(_ progress: TerminalProgress?) {
        progressExpiry?.cancel()
        progressExpiry = nil
        let changed = progress != self.progress
        self.progress = progress
        progressAt = progress == nil ? nil : Date()
        if progress != nil {
            let expiry = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.setProgress(nil) } }
            progressExpiry = expiry
            DispatchQueue.main.asyncAfter(deadline: .now() + TerminalProgress.staleAfter, execute: expiry)
        }
        if changed { controller?.paneDidChange(self) }
    }

    /// The shell ended by itself (`exit 3`): a wait gets its code instead of "pane closed", also one that starts after
    /// the pane is gone (`ClosedPanes.shellExit`, #835).
    func terminalSurface(_ surface: TerminalSurface, shellExitedWithCode exitCode: Int) {
        guard surface === terminal else { return }
        // Not `exitCode`: libghostty gives /usr/bin/login's, 0 even after `exit 3` (tested).
        let finished = FinishedCommand(seq: (lastCommand?.seq ?? 0) + 1, exitCode: nil, seconds: 0,
                                       finishedAt: Date(), shellExited: true)
        // A local model's agent (#1121) ended with its shell.
        if localModel != nil { controller?.endLocalModel(self) }
        lastCommand = finished
        controller?.checkPaneFinished(self)
        let waiting = commandWaiters
        commandWaiters = []
        for waiter in waiting { waiter(finished) }
    }

    func terminalSurface(_ surface: TerminalSurface, commandFinishedWithExitCode exitCode: Int?, duration: TimeInterval) {
        guard surface === terminal else { return }
        let finished = FinishedCommand(seq: (lastCommand?.seq ?? 0) + 1, exitCode: exitCode, seconds: duration,
                                       finishedAt: Date())
        lastCommand = finished
        let waiting = commandWaiters
        commandWaiters = []
        for waiter in waiting { waiter(finished) }
        controller?.paneCommandFinished(self, exitCode: exitCode, duration: duration)
        controller?.checkPaneFinished(self) // after it: its line in the sidebar goes before the notice of a long command
    }

    /// Waits for a command after `after` to finish (`pane.wait_command`); nil after `timeout` or when the pane closes.
    func waitForCommand(after: Int, timeout: TimeInterval) async -> FinishedCommand? {
        if let lastCommand, lastCommand.seq > after { return lastCommand }
        return await withCheckedContinuation { continuation in
            var resumed = false
            let finish: (FinishedCommand?) -> Void = { command in
                guard !resumed else { return }
                resumed = true
                continuation.resume(returning: command)
            }
            commandWaiters.append(finish)
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { finish(nil) }
        }
    }

    func terminalSurfaceDidRingBell(_ surface: TerminalSurface) {
        controller?.raiseAttention(pane: self, title: nil, body: String(localized: "Bell"))
    }

    func terminalSurface(_ surface: TerminalSurface, didPostNotification title: String, body: String) {
        controller?.raiseAttention(pane: self, title: title.isEmpty ? nil : title, body: body)
    }

    func terminalSurfaceDidBecomeFocused(_ surface: TerminalSurface) {
        controller?.paneDidBecomeFocused(self)
    }

    func terminalSurfaceDidClose(_ surface: TerminalSurface) {
        guard !isClosing, surface === terminal else { return }
        if ssh != nil {
            // An SSH pane stays (with its overlay) until the user closes it.
            controller?.sshDidDisconnect(self)
            return
        }
        if controller?.restartCutOffShell(self) == true { return }
        controller?.surfaceDidClose(self)
    }

    /// ⌘-click on a file path opens it in a preview pane; URLs, folders and missing files keep the default
    /// (open with the default app / Finder).
    func terminalSurface(_ surface: TerminalSurface, openLink link: String) -> Bool {
        // The server's own localhost (its dev server): through the user's port forward, never this Mac's (#174 G24).
        if surface === terminal, ssh != nil, PortForward.serverPort(of: link) != nil {
            controller?.openServerPage(link, from: self)
            return true
        }
        guard surface === terminal, let path = Self.localPath(fromLink: link, relativeTo: workingDirectory) else {
            return false
        }
        if ssh != nil {
            // A path printed on the server: there is no such file here (and opening a same-named local one would
            // show the wrong file).
            NSSound.beep()
            return true
        }
        guard let file = FileReference.existing(path) else { return false }
        controller?.openFileFromTerminal(self, path: file.path, line: file.line, column: file.column)
        return true
    }

    /// `file://…`, `/abs`, `~/…` or a relative path (against `cwd`), `path:line[:col]` included; nil for URLs with
    /// another scheme and for what `VTLinkPolicy` refuses (a `file:` URL of another host or with a relative path,
    /// control characters). Read as `VTLinkPolicy.target` reads it, so a scheme in any case (`FILE:`) is the scheme
    /// and `main.swift:12` is a path (#1110).
    static func localPath(fromLink link: String, relativeTo cwd: String?) -> String? {
        switch VTLinkPolicy.target(link) {
        case .url(let url):
            return url.isFileURL ? url.path : nil
        case .path(let path):
            let expanded = (path as NSString).expandingTildeInPath
            if expanded.hasPrefix("/") { return (expanded as NSString).standardizingPath }
            guard let cwd, cwd.hasPrefix("/") else { return nil }
            return ((cwd as NSString).appendingPathComponent(expanded) as NSString).standardizingPath
        case nil:
            return nil
        }
    }

    func terminalSurfaceChildDidExit(_ surface: TerminalSurface) {
        guard !isClosing, surface === terminal, ssh != nil else { return }
        controller?.sshDidDisconnect(self)
    }
}
