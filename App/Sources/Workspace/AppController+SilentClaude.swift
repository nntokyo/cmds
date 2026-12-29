import AppKit
import CmdsCore

/// A Claude Code that runs in a pane but does not report to cmds (#360): its config folder's `settings.json` has no
/// `cmds hook claude-status` status line, typically a `~/.claude` made again (signing in afresh) under a plain
/// `claude`. cmds then knows no session, limit or account for the pane, and a session it remembered there from before
/// is not the one running. Seen from the process itself (`PaneProcessProbe.claudeProcess`: started over
/// `silentAfter` ago, no status line report since), this:
/// - drops the pane's remembered session when the process started after it was last seen (not for a resume that cmds typed and that waits at a question), and takes the pane's account
///   from the process's `CLAUDE_CONFIG_DIR`;
/// - says why in the account switch (`AccountSwitchProblem.notReporting`) instead of switching a stale session;
/// - offers to set the folder up (status line and hooks, `ClaudeAccountSetup`; added as an account when it is none),
///   once per folder and run, when the user has Claude accounts. Claude Code reads the new settings as it runs.
extension AppController {
    /// Claude Code reports at its first screen; one silent for this long does not report.
    static let silentClaudeAfter: TimeInterval = 45
    private static var silentClaudeCheckedAt: Date = .distantPast
    private static var silentClaudeOffered: Set<String> = []
    private static var silentClaudeAlertShown = false

    struct SilentClaude {
        var process: PaneProcessProbe.ClaudeProcess
        /// The folder it uses, expanded (`~/.claude` without `CLAUDE_CONFIG_DIR`).
        var configDir: String
    }

    /// The pane's Claude Code when it runs and does not report. `foregroundOnly`: look at the foreground process only
    /// (the periodic check; a plain `claude` leads its process group).
    func silentClaude(in pane: Pane, foregroundOnly: Bool = false, now: Date = Date()) -> SilentClaude? {
        guard pane.kind == .terminal, pane.ssh == nil, !pane.isClosing, pane.localModel == nil,
              pane.agentUsage?.agent != .claude,
              let group = pane.terminal?.foregroundProcessGroupID,
              let process = PaneProcessProbe.claudeProcess(onTerminalOf: group, foregroundOnly: foregroundOnly),
              now.timeIntervalSince(process.startedAt) >= Self.silentClaudeAfter else { return nil }
        let dir = ClaudeAccounts.expandedPath(process.configDir ?? ClaudeAccounts.defaultConfigDir)
        return SilentClaude(process: process, configDir: dir)
    }

    /// From each agent scan, at most every 30 seconds.
    func checkSilentClaudes(now: Date = Date()) {
        guard now.timeIntervalSince(Self.silentClaudeCheckedAt) >= 30 else { return }
        Self.silentClaudeCheckedAt = now
        var offer: (pane: Pane, silent: SilentClaude, kind: ClaudeAccountSetup.Offer)?
        for pane in workspaces.flatMap(\.orderedPanes) {
            guard let silent = silentClaude(in: pane, foregroundOnly: true, now: now) else { continue }
            forgetStaleSession(pane, silent, now: now)
            if offer == nil, !Self.silentClaudeOffered.contains(silent.configDir), let kind = setUpOffer(silent.configDir) {
                offer = (pane, silent, kind)
            }
        }
        guard let offer else { return }
        switch offer.kind {
        case .setUp: offerSilentClaudeSetUp(offer.pane, offer.silent)
        case .ownStatusLine(let script): explainOwnStatusLine(offer.pane, offer.silent, script: script)
        }
    }

    /// Notes that Claude Code shows a question of its start: about the folder's trust (#1345) or the session's account (#790).
    @discardableResult
    func noteStartQuestion(_ pane: Pane, now: Date) -> Bool {
        guard let screen = pane.terminal?.visibleText(),
              // Whichever option is selected: `ClaudeFolderTrust.question` is there for answering, and knows it only with "Yes" selected.
              ScheduleRunTiming.showsChoice(screen: screen) || ClaudeSessionOwner.accountQuestionShown(screen: screen) else { return false }
        pane.startQuestionAt = now
        return true
    }

    /// The session remembered for the pane is from before this Claude Code started: not the one running.
    private func forgetStaleSession(_ pane: Pane, _ silent: SilentClaude, now: Date) {
        noteStartQuestion(pane, now: now)
        let account = ClaudeAccounts.account(forConfigDir: silent.process.configDir, in: claudeAccounts.accounts)?.name
        if pane.claudeAccount != account, pane.accountSwitch?.isBusy != true {
            pane.claudeAccount = account
            emit(.pane(workspaceID: pane.workspaceID, paneID: pane.id))
            scheduleSave()
        }
        guard let session = pane.agentSession, session.agent == .claude, pane.resumeOffer == nil,
              session.lastSeen < silent.process.startedAt,
              // The resume that cmds typed, waiting at a question before its first report (#1345).
              !ResumeWatch.asks(for: session.sessionID, resumed: pane.resumedSessionID.flatMap { id in pane.resumedAt.map { (id, $0) } },
                                processStarted: silent.process.startedAt, askedAt: pane.startQuestionAt, now: now) else { return }
        forgetAgentSession(pane)
    }

    /// Set Up when the folder's settings lack cmds' status line; an explanation when the status line is the person's
    /// own and does not report (#919: such folders used to be passed over without a word).
    /// Only for people who use Claude accounts in cmds (a plain terminal user is never asked), and not for a folder
    /// whose explanation they turned off.
    private func setUpOffer(_ configDir: String) -> ClaudeAccountSetup.Offer? {
        guard !claudeAccounts.accounts.isEmpty else { return nil }
        let offer = ClaudeAccountSetup.offer(for: ClaudeAccountSetup.state(of: ClaudeAccount(name: "_", configDir: configDir)))
        if case .ownStatusLine = offer, Self.ownStatusLineSilenced.contains(configDir) { return nil }
        return offer
    }

    /// Folders whose own-status-line explanation the person turned off ("Do not ask again for this folder").
    private static let ownStatusLineSilencedKey = "ownStatusLineSilencedFolders"
    private static var ownStatusLineSilenced: Set<String> {
        get { Set(AppSettings.shared.defaults.stringArray(forKey: ownStatusLineSilencedKey) ?? []) }
        set { AppSettings.shared.defaults.set(newValue.sorted(), forKey: ownStatusLineSilencedKey) }
    }

    /// Once per folder and run: cmds does not edit a status line of the person's own, so it says what to add, copies
    /// the line, and shows the settings file.
    private func explainOwnStatusLine(_ pane: Pane, _ silent: SilentClaude, script: String) {
        guard CmdsEnv.supportDirectoryOverride() == nil, !Self.silentClaudeAlertShown else { return }
        Self.silentClaudeOffered.insert(silent.configDir)
        let folder = (silent.configDir as NSString).abbreviatingWithTildeInPath
        let scriptPath = ClaudeAccounts.expandedPath(script)
        let place = workspace(id: pane.workspaceID).map { $0.displayTitle } ?? pane.id
        let alert = Self.ownStatusLineAlert(place: place, folder: folder, script: script)
        Self.silentClaudeAlertShown = true
        let configDir = silent.configDir
        let handle: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            Self.silentClaudeAlertShown = false
            if alert.suppressionButton?.state == .on { Self.ownStatusLineSilenced.insert(configDir) }
            switch response {
            case .alertFirstButtonReturn:
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(ClaudeAccountSetup.ownStatusLineAddition, forType: .string)
            case .alertSecondButtonReturn:
                // The script beside the Claude pane, without taking the keyboard; Finder when that cannot be done.
                if (try? self?.openFile(paneID: pane.id, path: scriptPath, focus: false, recordOpener: false)) == nil {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: scriptPath)])
                }
            default:
                break
            }
        }
        if let window, window.isVisible {
            alert.beginSheetModal(for: window, completionHandler: handle)
        } else {
            handle(alert.runModal())
        }
    }

    static func ownStatusLineAlert(place: String, folder: String, script: String) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = String(localized: "Claude Code in “\(place)” has a status line of its own", comment: "#919: the place")
        alert.informativeText = String(localized: """
            The status line of \(folder) runs \(script), which does not pass the session to cmds, so cmds sees no \
            session, usage or limit there and cannot move the session to another account. cmds does not change your \
            script: add this line to it, after it reads its input (input=$(cat)), then start Claude Code again.
            """, comment: "#919: the folder, the script")
        let line = NSTextField(wrappingLabelWithString: ClaudeAccountSetup.ownStatusLineAddition)
        line.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        line.isSelectable = true
        line.setAccessibilityLabel(String(localized: "Line to add to the status-line script", comment: "#919"))
        let width: CGFloat = 380
        let height = line.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 1000)).height ?? 48
        line.frame = NSRect(x: 0, y: 0, width: width, height: ceil(height) + 4)
        alert.accessoryView = line
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = String(localized: "Do not ask again for this folder", comment: "#919")
        alert.addButton(withTitle: String(localized: "Copy Line", comment: "#919: copies the status-line addition"))
        alert.addButton(withTitle: String(localized: "Show Script", comment: "#919: shows the status-line script"))
        alert.addButton(withTitle: String(localized: "Not Now"))
        return alert
    }

    private func offerSilentClaudeSetUp(_ pane: Pane, _ silent: SilentClaude) {
        guard !claudeAccounts.accounts.isEmpty, CmdsEnv.supportDirectoryOverride() == nil, !Self.silentClaudeAlertShown else { return }
        Self.silentClaudeOffered.insert(silent.configDir)
        let folder = (silent.configDir as NSString).abbreviatingWithTildeInPath
        let existing = ClaudeAccounts.account(forConfigDir: silent.configDir, in: claudeAccounts.accounts)
        let name = existing?.name ?? ClaudeAccounts.suggestedName(forConfigDir: silent.configDir,
                                                                  taken: claudeAccounts.accounts.map(\.name))
        let place = workspace(id: pane.workspaceID).map { $0.displayTitle } ?? pane.id
        let alert = NSAlert()
        alert.messageText = String(localized: "Claude Code in “\(place)” does not report to cmds")
        var text = String(localized: """
            It uses \(folder), whose settings.json has no cmds status line (the folder was probably made again). \
            Without it cmds sees no session, limit or account there and cannot move the session to another account. \
            Set it up? The status line and hooks are added to settings.json (a copy is kept); Claude Code picks them up \
            as it runs.
            """)
        if existing == nil {
            text += " " + String(localized: "The folder is also added to your Claude accounts as “\(name)”.")
        }
        alert.informativeText = text
        alert.addButton(withTitle: String(localized: "Set Up for cmds"))
        alert.addButton(withTitle: String(localized: "Not Now"))
        Self.silentClaudeAlertShown = true
        let handle: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            Self.silentClaudeAlertShown = false
            guard response == .alertFirstButtonReturn, let self else { return }
            do {
                if existing == nil { try self.addAccount(name: name, configDir: folder) }
                try self.setUpAccount(name: name)
            } catch {
                let failed = NSAlert()
                failed.messageText = String(localized: "\(folder) could not be set up")
                failed.informativeText = (error as? RPCError)?.message ?? "\(error)"
                failed.runModal()
            }
        }
        if let window, window.isVisible {
            alert.beginSheetModal(for: window, completionHandler: handle)
        } else {
            handle(alert.runModal())
        }
    }
}
