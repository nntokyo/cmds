import AppKit
import CmdsCore
import UserNotifications

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let controller = AppController.shared
    private(set) var windowController: MainWindowController!
    /// The sheet of `showPane(ofNotification:)`, while it shows.
    private weak var missingPaneNotice: NSWindow?
    private(set) var router: CommandRouter!
    private var metadataMonitor: MetadataMonitor!
    private var apiServer: APIServer?
    private var menuBarItem: MenuBarStatusItem?
    private var widgetPublisher: WidgetPublisher?

    private var mcpObserver: NSObjectProtocol?
    private var usageViewerObservers: [NSObjectProtocol] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Temporary videos left by renders cmds was stopped under (#586), off the main thread.
        DispatchQueue.global(qos: .utility).async {
            VideoRenderer.removeStaleTemporaryFiles()
            MailAttachments.removeLeftovers()
        }
        // Debug builds and isolated instances are never reopened by macOS at login ("Reopen windows when logging
        // back in", #247): it would start them without the environment they were started with.
        if CmdsEnv.isDevelopmentBuild || CmdsEnv.supportDirectoryOverride() != nil { NSApp.disableRelaunchOnLogin() }
        // Before the first pane: pages wait for the sign-ins kept over the restart (#1314).
        SessionCookies.shared.restoreAtLaunch()
        windowController = MainWindowController(controller: controller)
        router = CommandRouter(controller: controller, windowController: windowController)
        NSApp.mainMenu = MainMenu.build(router: router)
        MenuShortcuts.applySaved()  // the user's own shortcuts (`cmds shortcuts set`)
        windowController.installPaneButtons(router: router)
        // Copies of files agents gave pages' file dialogs in an earlier run (#540).
        BrowserUploadStaging.removeLeftovers()
        SessionCarryOn.removeLeftovers(in: AppController.carryOnFolder)

        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in
            Task { @MainActor in NotificationPermission.shared.refresh() }
        }
        // A Claude account hit its limit: one click continues the session with the next account (AppController+Accounts).
        let switchAccount = UNNotificationAction(identifier: AppController.accountSwitchAction,
                                                 title: String(localized: "Continue with Next Account"), options: [])
        // Every account is limited: continue the session when the limit resets (a schedule, App/Sources/Schedule).
        let continueLater = UNNotificationAction(identifier: AppController.continueAtResetAction,
                                                 title: String(localized: "Continue When It Resets"), options: [])
        // A schedule's run failed, was skipped or missed.
        let openSchedules = UNNotificationAction(identifier: ScheduleRunner.openSchedulesAction,
                                                 title: String(localized: "Open Schedules"), options: [.foreground])
        // A schedule starts in a minute: Skip leaves cmds in the background.
        let skipRun = UNNotificationAction(identifier: ScheduleRunner.skipAction, title: String(localized: "Skip"), options: [])
        // A schedule's time passed while the Mac slept or cmds was not running: run it now, cmds staying in the background.
        let runNow = UNNotificationAction(identifier: ScheduleRunner.runNowAction, title: String(localized: "Run Now"), options: [])
        // An agent proposed a schedule (#551): Review opens it in the editor; only the user's Save adds it.
        let reviewProposal = UNNotificationAction(identifier: ScheduleProposals.reviewAction, title: String(localized: "Review…"),
                                                  options: [.foreground])
        // An agent asks to run a schedule now (#551): Run Now runs it, cmds staying in the background.
        let runRequested = UNNotificationAction(identifier: ScheduleProposals.runRequestAction, title: String(localized: "Run Now"),
                                                options: [.authenticationRequired])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: ScheduleProposals.proposalCategory, actions: [reviewProposal], intentIdentifiers: []),
            UNNotificationCategory(identifier: ScheduleProposals.runRequestCategory, actions: [runRequested, openSchedules], intentIdentifiers: []),
            UNNotificationCategory(identifier: AppController.accountNotificationCategory, actions: [switchAccount], intentIdentifiers: []),
            UNNotificationCategory(identifier: AppController.accountLimitLaterCategory, actions: [continueLater], intentIdentifiers: []),
            UNNotificationCategory(identifier: ScheduleRunner.notificationCategory, actions: [openSchedules], intentIdentifiers: []),
            UNNotificationCategory(identifier: ScheduleRunner.noticeCategory, actions: [skipRun, openSchedules], intentIdentifiers: []),
            UNNotificationCategory(identifier: ScheduleRunner.missedCategory, actions: [runNow, openSchedules], intentIdentifiers: []),
        ])

        windowController.showWindow(nil)
        // Read before loading: a session file of an earlier run means cmds was used before (#1096 first run).
        let hadSession = FileManager.default.fileExists(atPath: SessionStore.fileURL.path)
        if let session = SessionStore.load(), !session.workspaces.isEmpty {
            controller.restore(session)
        } else {
            controller.createWorkspace()
            // A new user: what to start with (#1096), once the window is up.
            if FirstRunChooser.shouldShow(hadSession: hadSession) {
                AppSettings.shared.startShortSidebarRows()
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    FirstRunChooser.present(in: self.windowController.window, controller: self.controller)
                }
            }
        }
        // Background browser tabs unused for a while are unloaded (#375).
        controller.startTabSuspension()
        // Before the schedules start: those waiting for Codex's limit read it.
        controller.restoreAgentLimits()
        // agy's status line pointing at an old or missing cmds (#310): told once.
        AntigravitySetup.noticeIfNeeded()
        // After the restore: a catch-up run may need the session's pane.
        controller.scheduleRunner.start()
        controller.paneQueue.start()
        // The console's Starts (#1118) and launches on a local model (#1121), once the queue is read.
        controller.installPaneQueueStarts()
        _ = controller.teamBoard  // resumes the check times of `cmds team send` (#846)
        controller.powerNotice.start()
        controller.stallNotice.start()
        controller.contextWatch.start()
        controller.recovery.start()
        // Agents cut off by the quit (Resume Always): told to continue once resumed.
        controller.scheduleRunner.continueAfterRestart()
        // A hung main thread is sampled into <support dir>/hangs, and pings say it is busy.
        HangWatchdog.shared.start(supportDirectory: CmdsEnv.supportDirectoryURL())
        metadataMonitor = MetadataMonitor(controller: controller)
        watchForUsageViewers(metadataMonitor)
        metadataMonitor.start()
        apiServer = APIServer(controller: controller)
        apiServer?.start()
        SyncServer.shared.startIfEnabled()
        SyncBluetoothPeripheral.shared.activate()
        SyncRemoteAccess.shared.activate()
        // Devices a crash left running, and old screenshots (#861).
        DeviceService.shared.cleanUpAfterCrash()
        DispatchQueue.global(qos: .utility).async { DeviceService.removeOldScreenshots() }
        KeepAwakeManager.shared.start()
        Updater.shared.start()
        menuBarItem = MenuBarStatusItem(controller: controller) { [weak self] id, pane in self?.showWorkspace(id: id, pane: pane) }
        menuBarItem?.start()
        // The voice assistant (#243): macOS 26 and later; turns itself on when the user had it on.
        #if DEBUG
        PaidFeatures.developmentBuild = true
        #endif
        if #available(macOS 26.0, *) { AssistantController.start(controller: controller) }
        widgetPublisher = WidgetPublisher(controller: controller)
        widgetPublisher?.start()
        TransferCenter.removeLeftoverParts()
        // Claude in Chrome's host script gone with a config folder made again (ClaudeChromeHost): offered once.
        // Not in an isolated test instance (CMDS_SUPPORT_DIR): a modal alert would stop it, and its agents' configs are
        // the user's.
        if CmdsEnv.supportDirectoryOverride() == nil {
            // cmds' MCP server for Claude Code (every account) and Codex, once per config (MCPAutoRegistration).
            MCPAutoRegistration.run(accounts: controller.claudeAccounts.accounts)
            mcpObserver = NotificationCenter.default.addObserver(forName: AppController.accountsDidChange, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { MCPAutoRegistration.run(accounts: AppController.shared.claudeAccounts.accounts) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [controller] in controller.offerChromeHostRepair() }
        }
        // An isolated test instance (CMDS_SUPPORT_DIR) must not take keyboard focus from the app in use.
        if CmdsEnv.supportDirectoryOverride() == nil { NSApp.activate() }
    }

    /// cmds is ending. AppKit then closes every window, also those never shown: their `windowWillClose` must not change what
    /// SwiftUI draws any more. That once held the end of cmds for 90 s on a busy Mac (#1155).
    private(set) static var isTerminating = false

    func applicationWillTerminate(_ notification: Notification) {
        Self.isTerminating = true
        SessionCookies.shared.mark(.terminates)
        defer { SessionCookies.shared.mark(.terminated) }
        // Once more: the sign-ins may have taken seconds, and a mail could be written meanwhile.
        MailComposer.saveAll()
        // A console Start not typed yet is not kept for the next launch (an older cmds would type it there later).
        controller.paneQueue.cancelWaiting(from: ConsoleWorkspaces.startSource)
        // Nor a launch on a local model (#1121): an agent must not start later by itself.
        controller.paneQueue.cancelWaiting(from: AppController.localModelLaunchSource)
        controller.paneQueue.cancelWaiting(from: CheckRun.queueSource)
        HangWatchdog.shared.stop()
        metadataMonitor?.stop()
        apiServer?.stop()
        controller.scheduleRunner.stop()
        // No wakes left for runs that only a running cmds starts (#498).
        WakeHelper.shared.clearNow()
        // Before the queue stops: copies whose uploads would be cut off are kept.
        RemoteEdits.shared.shutdown()
        VideoJobs.shared.stopAllForQuit()
        TransferCenter.shared.shutdown()
        SyncRemoteAccess.shared.shutdown()
        // The simulators and emulators cmds started, only those (#861).
        SessionCookies.shared.mark(.devicesStop)
        DeviceService.shared.shutdownForQuit()
        SessionCookies.shared.mark(.devicesStopped)
        SyncServer.shared.stop()
        controller.endAllAgentTurns()
        controller.saveSessionBeforeQuit()
        AppSettings.shared.removeEmptyIsolatedSuite()
        CLIInstaller.shared.stop()
        // Last: may show macOS's administrator dialog to restore lid-close sleep, unless it was shown before (#1463).
        let asks = KeepAwakeManager.shared.asksAtQuit
        KeepAwakeManager.shared.stop()
        // At a logout or shutdown pages went on at that dialog, after the copy of their sign-ins was made.
        guard asks else { return }
        SessionCookies.shared.copyAgainAfterDialog()
        // What changed while that waited.
        controller.endAllAgentTurns()
        controller.saveSessionBeforeQuit()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        controller.windowDidBecomeKey()
        NotificationPermission.shared.refresh()
    }

    /// Closing the window must not end the terminals (and the agents in them): cmds keeps running; the Dock icon
    /// or ⌘N brings the window back.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Set by `app.quit` (scripted updates that move sessions with export/import) to skip the confirmation.
    static var quitWithoutConfirmation = false

    private var isRestoringSleep = false
    /// The quit is decided, and its last steps run: nothing asks or ends cmds a second time.
    var isFinishingQuit: Bool { isRestoringSleep || Self.isTerminating || SessionCookies.shared.isAwaitingCopy }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // In the run loop of `copyAgainAfterDialog` nobody would reply later. AppKit calls `terminate` next, which is ignored then, and the first quit goes on.
        if Self.isTerminating { return .terminateNow }
        // A second quit by Apple event comes here without `terminate`: nothing is asked once more.
        if isFinishingQuit { return .terminateLater }
        if SessionCookies.shared.isCopyOver { return .terminateNow }
        let answer = quitAnswer()
        // The waits below can be cut short (Force Quit, a logout): first the turns whose write was held back (#1279).
        if answer == .terminateNow {
            controller.saveAgentTurnsIfNeeded(force: true)
            MailComposer.saveAll()
        }
        // macOS' administrator dialog that restores lid-close sleep waits for the person, and pages go on meanwhile: before the copy below, which
        // would be old by then (#1463). The session first, as the dialog can stand for long, and no schedule starts between it and the end: from
        // here on nothing refuses the quit. Without a copy, and at a logout or shutdown, the dialog stays the last step, when all else is saved;
        // `applicationWillTerminate` makes the copy once more after it.
        let asksFirst = answer == .terminateNow && !Self.quitIsLogoutOrShutdown && SessionCookies.shared.copiesAtQuit && KeepAwakeManager.shared.asksAtQuit
        if asksFirst {
            controller.scheduleRunner.stop()
            controller.saveSession()
            isRestoringSleep = true
            KeepAwakeManager.shared.stop()
            isRestoringSleep = false
        }
        // Undated cookies of browser panes are read and written before cmds ends (#1314), at most 3 s, 20 s with an update (8 s at a logout or shutdown),
        // and 1 s more after the dialog.
        guard answer == .terminateNow,
              SessionCookies.shared.saveBeforeQuit(atLogout: Self.quitIsLogoutOrShutdown, afterDialog: asksFirst, { sender.reply(toApplicationShouldTerminate: true) }) else { return answer }
        return .terminateLater
    }

    private func quitAnswer() -> NSApplication.TerminateReply {
        let edited = RemoteEdits.shared.namesNotUploaded
        if !edited.isEmpty, !Self.quitWithoutConfirmation {
            let alert = NSAlert()
            alert.messageText = String(localized: "Some edited files are not uploaded to their servers yet.")
            alert.informativeText = String(localized: "\(edited.joined(separator: ", ")): quitting stops their uploads. Their edited copies stay in \(RemoteEdits.base.path).")
            alert.addButton(withTitle: String(localized: "Quit"))
            alert.addButton(withTitle: String(localized: "Cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        }
        let mails = MailComposer.unsavedCount()
        if mails > 0, !Self.quitWithoutConfirmation {
            let alert = NSAlert()
            alert.messageText = String(localized: "A mail you are writing could not be saved.", comment: "Quit question (#1445)")
            alert.informativeText = String(localized: "The disk does not take it: it may be full. Quitting loses what you wrote since the last save.", comment: "Quit question (#1445)")
            alert.addButton(withTitle: String(localized: "Quit"))
            alert.addButton(withTitle: String(localized: "Cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        }
        let renders = VideoJobs.shared.unfinishedCount
        if renders > 0, !Self.quitWithoutConfirmation {
            let alert = NSAlert()
            alert.messageText = String(localized: "Videos are still being exported.")
            alert.informativeText = String(localized: "\(renders) video exports are not finished. Quitting stops them; nothing half-written is kept.")
            alert.addButton(withTitle: String(localized: "Quit"))
            alert.addButton(withTitle: String(localized: "Cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        }
        guard !Self.quitWithoutConfirmation else { return .terminateNow }
        // Logging out, restarting or shutting down: only the agents are asked about, as before #919, so the Mac is
        // not held up by a dev server or an SSH session.
        let ends = Self.quitIsLogoutOrShutdown ? Array(quitEnds(agentsOnly: true)) : quitEnds()
        guard !ends.isEmpty else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = String(localized: "Quit cmds?")
        alert.informativeText = String(localized: "Quitting ends:", comment: "Quit question, followed by a list (#919)")
            + ends.map { "\n• " + $0 }.joined()
        alert.addButton(withTitle: String(localized: "Quit"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    /// The quit comes from a logout, restart or shutdown (the quit Apple event's reason).
    private static var quitIsLogoutOrShutdown: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              let reason = event.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))?.enumCodeValue else { return false }
        return [kAELogOut, kAEReallyLogOut, kAEShowRestartDialog, kAERestart, kAEShowShutdownDialog, kAEShutDown]
            .map { OSType($0) }.contains(reason)
    }

    /// What quitting would end, one line each (#919): agents, other programs and SSH sessions in terminals, file
    /// transfers and browser downloads (neither is resumed at the next launch). Empty: nothing to ask about.
    func quitEnds(agentsOnly: Bool = false) -> [String] {
        let agents = controller.workspaces.reduce(0) { $0 + $1.agentPanes.count }
        var ends: [String] = []
        if agents > 0 {
            ends.append(String(localized: "\(agents) AI agent sessions (you can resume them later from the saved sessions)",
                               comment: "Quit question list item (#919)"))
        }
        guard !agentsOnly else { return ends }
        let programs = controller.busyNonAgentPaneCount
        if programs > 0 {
            ends.append(String(localized: "\(programs) terminals running a program or an SSH session", comment: "Quit question list item (#919)"))
        }
        let transfers = TransferCenter.shared.unfinishedCount
        if transfers > 0 {
            ends.append(String(localized: "\(transfers) file transfers (not resumed later)", comment: "Quit question list item (#919)"))
        }
        let downloads = BrowserDownloads.shared.unfinishedCount
        if downloads > 0 {
            ends.append(String(localized: "\(downloads) browser downloads (not resumed later)", comment: "Quit question list item (#919)"))
        }
        return ends
    }

    /// Brings the main window forward (menu bar item); on workspace `id` if given, at `pane` (the reply panel's, #213)
    /// or else its pane that needs the user if there is one.
    private func showWorkspace(id: String?, pane paneID: String? = nil) {
        NSApp.activate()
        windowController.showWindow(nil)
        guard let id, let workspace = controller.workspace(id: id) else { return }
        if let paneID, workspace.panes[paneID] != nil {
            try? controller.goToPanes { try controller.focusPane(id: paneID) }
        } else if let pane = AgentOverview.waitingPane(in: workspace.orderedPanes) {
            try? controller.goToPanes { try controller.focusPane(id: pane.id) }
        } else {
            try? controller.goToPanes { try controller.selectWorkspace(id: id) }
        }
    }

    /// `cmds://workspace/<id>` (the widget, #96) opens cmds on that workspace; `cmds://` alone just brings it forward.
    /// Debug builds register `cmds-dev://` instead (#236), so the release's widget never opens a development build.
    /// http(s) URLs (cmds chosen as the default browser, #162) open in a browser split beside the focused pane.
    // MARK: - Metadata scan pace (#1158)

    /// Someone sees the usage figures and agent states now (`MetadataMonitor.isWatched`): a cmds window at least partly
    /// on screen (the main window, the Dashboard, any other normal window, or the menu bar's reply panel; not a menu, a
    /// tooltip or the menu bar item), a connected phone, or the menu bar menu open.
    private static func usageIsWatched() -> Bool {
        if SyncServer.shared.hasAuthenticatedClients || MenuBarStatusItem.shared?.menuIsOpen == true { return true }
        return NSApp.windows.contains(where: showsUsage)
    }

    /// A window whose being seen counts (`usageIsWatched`).
    private static func showsUsage(_ window: NSWindow) -> Bool {
        window.isSeen && ((window.level == .normal && !(window is NSPanel)) || window is ReplyPanelWindow)
    }

    /// Wires the metadata scan to what tells someone looks again, and the Dashboard to the catch-up scan.
    private func watchForUsageViewers(_ monitor: MetadataMonitor) {
        monitor.isWatched = { Self.usageIsWatched() }
        monitor.onCatchUp = {
            // Only an open Dashboard (asking `shared` would make one).
            guard NSApp.windows.contains(where: { $0.identifier?.rawValue == "cmds.dashboard" && $0.isSeen }) else { return }
            DashboardWindowController.shared.refresh()
        }
        let seen: @Sendable (Notification) -> Void = { [weak monitor] note in
            MainActor.assumeIsolated {
                // Only a window that counts and came into sight (not a tooltip, a menu or one that went away).
                if let window = note.object as? NSWindow, !Self.showsUsage(window) { return }
                monitor?.noteWatched()
            }
        }
        let center = NotificationCenter.default
        usageViewerObservers = [
            center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main, using: seen),
            center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main, using: seen),
            center.addObserver(forName: MenuBarStatusItem.menuWillOpen, object: nil, queue: .main, using: seen),
            center.addObserver(forName: SyncServer.clientAuthenticated, object: nil, queue: .main, using: seen),
        ]
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            switch url.scheme?.lowercased() {
            case "cmds", "cmds-dev":
                let parts = url.pathComponents.filter { $0 != "/" }
                showWorkspace(id: url.host == "workspace" ? parts.first : nil)
            case "http", "https":
                openInBrowserPane(url)
            default:
                break
            }
        }
    }

    private func openInBrowserPane(_ url: URL) {
        NSApp.activate()
        windowController.showWindow(nil)
        if controller.focusedPane == nil { controller.createWorkspace() }
        _ = try? controller.goToPanes { try controller.openBrowser(url: url.absoluteString) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { windowController.showWindow(nil) }
        return true
    }
}

extension AppDelegate: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let userInfo = response.notification.request.content.userInfo
        let paneID = userInfo["paneID"] as? String
        let aboutSchedules = userInfo["schedules"] as? Bool == true
        let aboutAntigravity = userInfo[AntigravitySetup.noticeUserInfoKey] as? Bool == true
        let action = response.actionIdentifier
        let account = userInfo[AppController.accountKey] as? String
        let noticeSchedule = userInfo[ScheduleRunner.noticeScheduleKey] as? String
        let noticeDue = userInfo[ScheduleRunner.noticeDueKey] as? Double
        let missedSchedule = userInfo[ScheduleRunner.missedScheduleKey] as? String
        let proposal = userInfo[ScheduleProposals.proposalKey] as? String
        let runRequest = userInfo[ScheduleProposals.runRequestKey] as? String
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if action == ScheduleRunner.runNowAction, let missedSchedule {
                    self.controller.scheduleRunner.runFromMissedNotice(id: missedSchedule)
                    completionHandler()
                    return
                }
                if action == ScheduleProposals.runRequestAction, let runRequest {
                    ScheduleProposals.shared.runRequested(id: runRequest, controller: self.controller)
                    completionHandler()
                    return
                }
                if let proposal, action != UNNotificationDismissActionIdentifier {
                    // Review, or a click on the notification: the proposal in the editor.
                    NSApp.activate()
                    SchedulesWindowController.shared.preferredProposal = proposal
                    SchedulesWindowController.shared.showWindow(nil)
                    SchedulesWindowController.shared.reviewNextProposal()
                    completionHandler()
                    return
                }
                if action == ScheduleRunner.skipAction {
                    if let noticeSchedule, let noticeDue {
                        self.controller.scheduleRunner.skipFromNotice(id: noticeSchedule, dueAt: Date(timeIntervalSince1970: noticeDue))
                    }
                    completionHandler()
                    return
                }
                if action == AppController.accountSwitchAction, let paneID, let pane = self.controller.pane(id: paneID) {
                    // The banner's Continue: the account the notification named, or the offer worked out again.
                    self.controller.continueAccountSwitch(pane, named: account)
                }
                if action == AppController.continueAtResetAction, let paneID, let pane = self.controller.pane(id: paneID) {
                    self.controller.continueWhenLimitResets(pane)
                }
                NSApp.activate()
                if aboutAntigravity {
                    SettingsWindowController.shared.show(tab: .agents)
                    completionHandler()
                    return
                }
                if aboutSchedules || action == ScheduleRunner.openSchedulesAction {
                    SchedulesWindowController.shared.showWindow(nil)
                    completionHandler()
                    return
                }
                self.windowController.showWindow(nil)
                if let paneID { self.showPane(ofNotification: paneID) }
            }
            completionHandler()
        }
    }

    /// The pane a clicked notification is about. When there is none, says so: the window that came forward shows another
    /// pane, which the person would take for the one meant (#1389).
    func showPane(ofNotification paneID: String) {
        // The one of an earlier click: its words are about another pane.
        let earlier = missingPaneNotice
        if let earlier { earlier.sheetParent?.endSheet(earlier) }
        guard controller.pane(id: paneID) == nil else {
            try? controller.goToPanes { try controller.focusPane(id: paneID) }
            return
        }
        guard let window = windowController.window else { return }
        guard window.attachedSheet == nil || window.attachedSheet === earlier else { return NSSound.beep() }
        let alert = NSAlert()
        if controller.closedPanes.entry(paneID) != nil {
            alert.messageText = String(localized: "The pane was closed.")
            alert.informativeText = String(localized: "The notification was about pane \(paneID), which has been closed since then. cmds shows the pane you used last.",
                                           comment: "after a click on a notification whose pane was closed (#1389)")
        } else {
            // Of an earlier run of cmds: its panes are open again under other ids.
            alert.messageText = String(localized: "The pane of this notification was not found.",
                                       comment: "after a click on a notification from before cmds restarted (#1389)")
            alert.informativeText = String(localized: "Pane ids change when cmds restarts, so pane \(paneID) may be open under another id. cmds shows the pane you used last.",
                                           comment: "after a click on a notification from before cmds restarted (#1389)")
        }
        alert.addButton(withTitle: String(localized: "OK"))
        missingPaneNotice = alert.window
        alert.beginSheetModal(for: window)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        // The ring and sidebar already show it while the app is frontmost; a schedule's notice has no pane to show it, and
        // an agent that points to another pane (#1385) has no other way there.
        let info = notification.request.content.userInfo
        let shown = info["schedules"] as? Bool == true || info[AppController.pointerKey] as? Bool == true
            || info[AppController.limitWarningInfoKey] as? Bool == true
        completionHandler(shown ? [.banner, .sound] : [])
    }
}
