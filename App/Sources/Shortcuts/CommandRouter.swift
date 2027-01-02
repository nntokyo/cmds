import AppKit
import UniformTypeIdentifiers
import CmdsCore

/// Target of all app-specific menu items. Menu items have explicit targets so key equivalents work
/// regardless of which view (terminal, web view) is first responder.
@MainActor
final class CommandRouter: NSObject, NSMenuItemValidation {
    private let controller: AppController
    private weak var windowController: MainWindowController?

    /// File › Recent Agent Sessions (kept here: a menu's delegate is weak).
    let recentAgentSessions: RecentAgentSessionsMenu

    init(controller: AppController, windowController: MainWindowController) {
        self.controller = controller
        self.windowController = windowController
        recentAgentSessions = RecentAgentSessionsMenu(controller: controller)
        super.init()
        recentAgentSessions.showWindow = { [weak windowController] in windowController?.showWindow(nil) }
    }

    private var focusedBrowser: BrowserPane? { controller.focusedPane?.browser }
    private var focusedPreview: PreviewPane? { controller.focusedPane?.preview }
    private var focusedPageFind: PageFind? { focusedBrowser?.pageFind ?? focusedPreview?.pageFind }
    private var focusedFiles: FilesPane? { controller.focusedPane?.files }

    // MARK: File

    @objc func newWorkspace(_ sender: Any?) {
        windowController?.showWindow(nil)
        controller.createWorkspace()
        controller.setOperationsShown(false)
    }

    @objc func newSSHWorkspace(_ sender: Any?) {
        windowController?.showWindow(nil)
        controller.setOperationsShown(false)
        SSHConnectSheet.present(in: windowController?.window, controller: controller)
    }

    /// ⌥⌘N: a workspace in a new git worktree of the selected workspace's repository (WorktreeSheet).
    @objc func newWorktreeWorkspace(_ sender: Any?) {
        windowController?.showWindow(nil)
        controller.setOperationsShown(false)
        WorktreeSheet.present(in: windowController?.window, controller: controller,
                              directory: controller.selectedWorkspace?.localWorkingDirectory)
    }

    /// Types `r` / `R` into the `flutter run` behind the focused device live view (#861).
    @objc func flutterHotReload(_ sender: Any?) {
        guard let pane = controller.focusedPane, DeviceService.shared.flutterReload(fromLiveView: pane.id, restart: false) else {
            return NSSound.beep()
        }
    }

    @objc func flutterHotRestart(_ sender: Any?) {
        guard let pane = controller.focusedPane, DeviceService.shared.flutterReload(fromLiveView: pane.id, restart: true) else {
            return NSSound.beep()
        }
    }

    @objc func installRemoteHelper(_ sender: Any?) {
        guard let pane = controller.focusedPane else { return }
        RemoteHelperInstaller.confirmAndInstall(pane: pane, window: windowController?.window)
    }

    @objc func closePane(_ sender: Any?) {
        if FeedbackWindow.takesClose() { return }
        // Asks first when the pane is still running something (#919).
        guard let pane = controller.focusedPane else { return }
        let id = pane.id
        controller.confirmClosing([pane], title: String(localized: "Close “\(pane.title)”?", comment: "Asking before closing a busy pane (#919)"),
                                  window: windowController?.window) { [weak self] in try? self?.controller.closePane(id: id) }
    }

    @objc func closeWorkspace(_ sender: Any?) {
        if FeedbackWindow.takesClose() { return }
        // Asks about a worktree cmds created, or about panes still running something (#919).
        guard let workspace = controller.selectedWorkspace else { return }
        windowController?.sidebar.confirmClose(workspaceID: workspace.id)
    }

    /// File › New Agent on Local Model… (#1121): an agent started through `ollama launch` on a model of the model server.
    @objc func newAgentOnLocalModel(_ sender: Any?) {
        windowController?.showWindow(nil)
        controller.setOperationsShown(false)
        controller.newAgentOnLocalModel()
    }

    /// The workspace closed last, opened again as it was (#1118).
    @objc func reopenClosedWorkspace(_ sender: Any?) {
        do { try controller.goToPanes { _ = try controller.reopenClosedWorkspace() } } catch { NSSound.beep() }
    }

    // MARK: Find and command palette

    /// The focused pane when it is a terminal with a surface (not a disconnected SSH pane's overlay).
    private var focusedTerminalPane: Pane? {
        guard let pane = controller.focusedPane, pane.kind == .terminal, pane.terminal != nil,
              pane.container.overlay == nil else { return nil }
        return pane
    }

    /// The chat the keys go to: the one the main window's keyboard is in (the console's, #1118), else the focused pane's.
    private var keyChat: ChatTranscriptView? {
        var view = windowController?.window?.firstResponder as? NSView
        if let editor = view as? NSTextView, editor.isFieldEditor { view = editor.delegate as? NSView }
        while let current = view {
            if let chat = current as? ChatTranscriptView { return chat }
            view = current.superview
        }
        return controller.focusedPane?.chatView
    }

    /// ⌘F: the find bar of the focused terminal (TerminalFind), or of the page in a browser or a preview pane (PageFind, #338, #1367).
    @objc func find(_ sender: Any?) {
        if let chat = keyChat { chat.find.open() }
        else if let pane = focusedTerminalPane { pane.find.open() }
        else if let preview = focusedPreview { preview.openFind() } else { focusedBrowser?.openFind() }
    }
    /// ⌘G / ⇧⌘G: next (terminal: up, older output; browser: down the page) / previous hit.
    @objc func findNext(_ sender: Any?) {
        if let chat = keyChat { chat.find.navigate(next: true) }
        else if let pane = focusedTerminalPane { pane.find.navigate(next: true) } else { focusedPageFind?.navigate(forward: true) }
    }
    @objc func findPrevious(_ sender: Any?) {
        if let chat = keyChat { chat.find.navigate(next: false) }
        else if let pane = focusedTerminalPane { pane.find.navigate(next: false) } else { focusedPageFind?.navigate(forward: false) }
    }

    /// ⇧⌘P: CommandPalette over the main window.
    /// Workspace › Run Project Commands: the workspace's `.cmds.json` (AppController+ProjectFile).
    @objc func runProjectCommands(_ sender: Any?) { controller.runProjectCommandsFromMenu() }
    /// Workspace › Show Changes, also a button of the title bar: the selected workspace compared with its base.
    @objc func showChanges(_ sender: Any?) {
        guard let id = controller.selectedWorkspaceID else { return }
        ShowChangesAction.run(workspaceID: id, controller: controller, window: windowController?.window)
    }
    /// Workspace › Show Changes Since the Last Prompt (#1366).
    @objc func showChangesSinceLastPrompt(_ sender: Any?) {
        guard let id = controller.selectedWorkspaceID else { return }
        ShowChangesAction.run(workspaceID: id, scope: .lastPrompt, controller: controller, window: windowController?.window)
    }
    /// Workspace › Run Check and Check Command…: the selected workspace's check command (AppController+Check).
    @objc func runCheck(_ sender: Any?) { controller.runCheckFromMenu() }
    @objc func editCheckCommand(_ sender: Any?) { controller.editCheckCommandFromMenu() }
    /// Workspace › Environment Variables…: the selected workspace's variables (AppController+WorkspaceEnvironment).
    @objc func editWorkspaceEnvironment(_ sender: Any?) { controller.editWorkspaceEnvironmentFromMenu() }

    /// ⇧⌘F: Find in All Terminals (CommandPalette.presentTerminalSearch).
    @objc func findInAllTerminals(_ sender: Any?) {
        windowController?.showWindow(nil)
        CommandPalette.presentTerminalSearch(controller: controller, over: windowController?.window)
    }

    /// ⌥⇧⌘F: Find in Project (CommandPalette.presentProjectSearch).
    @objc func findInProject(_ sender: Any?) {
        windowController?.showWindow(nil)
        CommandPalette.presentProjectSearch(controller: controller, over: windowController?.window)
    }

    @objc func showCommandPalette(_ sender: Any?) {
        windowController?.showWindow(nil)
        CommandPalette.present(controller: controller, over: windowController?.window)
    }

    // MARK: Workspace

    @objc func selectWorkspace(_ sender: NSMenuItem) {
        let event = NSApp.currentEvent
        controller.workspaceNumberPressed(sender.tag, isRepeat: event?.type == .keyDown && event?.isARepeat == true)
        controller.setOperationsShown(false)
    }
    @objc func nextWorkspace(_ sender: Any?) { controller.goToPanes { controller.selectAdjacentWorkspace(offset: 1) } }
    @objc func previousWorkspace(_ sender: Any?) { controller.goToPanes { controller.selectAdjacentWorkspace(offset: -1) } }
    @objc func renameWorkspace(_ sender: Any?) { windowController?.sidebar.promptRename() }

    // MARK: Workspace order and groups (#525)

    @objc func moveWorkspaceUp(_ sender: Any?) {
        if (try? controller.stepWorkspace(id: nil, by: -1)) != true { NSSound.beep() }
    }
    @objc func moveWorkspaceDown(_ sender: Any?) {
        if (try? controller.stepWorkspace(id: nil, by: 1)) != true { NSSound.beep() }
    }
    @objc func newWorkspaceGroup(_ sender: Any?) { windowController?.sidebar.promptNewGroup() }
    @objc func removeFromWorkspaceGroup(_ sender: Any?) {
        guard let id = controller.selectedWorkspaceID else { return }
        let ids = controller.isTiling ? controller.tiledWorkspaceIDs : [id]
        try? controller.setGroup(nil, for: ids)
    }
    @objc func toggleWorkspaceGroupCollapsed(_ sender: Any?) {
        guard let group = controller.selectedWorkspace?.group else { return }
        try? controller.setGroup(group, collapsed: !controller.collapsedGroups.contains(group))
    }
    @objc func makeGroupsFromProjects(_ sender: Any?) { windowController?.sidebar.makeGroupsFromProjects() }

    // MARK: Pane

    @objc func splitRight(_ sender: Any?) { _ = try? controller.split(direction: .right) }
    @objc func splitDown(_ sender: Any?) { _ = try? controller.split(direction: .down) }
    // Window › Claude Harness (`cmds harness`, CmdsCore/ClaudeHarness.swift): each runs in a terminal split below the
    // focused pane, in its directory, so its progress, the diff and the question before applying show there.
    @objc func harnessOverview(_ sender: Any?) { runHarness("report --open") }
    @objc func harnessSuggest(_ sender: Any?) { runHarness("suggest --open") }
    @objc func harnessSkill(_ sender: Any?) { runHarness("skill --open") }
    @objc func harnessReview(_ sender: Any?) {
        let language = Locale.preferredLanguages.first?.hasPrefix("ja") == true ? " --language Japanese" : ""
        runHarness("review --open" + language)
    }

    /// Runs `cmds harness …` in a terminal below the focused pane: in its folder on this Mac (the project the command
    /// looks at) and with its Claude account (whose config folder holds the sessions), else in the home folder.
    private func runHarness(_ arguments: String) {
        let command = "cmds harness \(arguments); echo; exec \"${SHELL:-/bin/zsh}\" -l"
        if controller.focusedPane == nil { controller.createWorkspace(title: "Harness") }
        let pane = controller.focusedPane
        let local = pane.map { $0.ssh == nil && $0.files?.host == nil && $0.browser == nil } ?? false
        let cwd = local ? pane?.workingDirectory : nil
        let account = local && pane?.files == nil
            ? pane?.claudeAccount.flatMap { controller.claudeAccounts.account(named: $0) } : nil
        guard (try? controller.split(direction: .down, kind: .terminal, cwd: cwd ?? NSHomeDirectory(), command: command,
                                     account: account)) != nil else { return NSSound.beep() }
    }

    // View › Developer (BrowserPane+WebDev.swift).
    @objc func browserViewSource(_ sender: Any?) {
        guard let pane = controller.focusedPane, pane.browser != nil else { return NSSound.beep() }
        controller.runDeveloperAction(.source, paneID: pane.id)
    }
    @objc func browserToggleConsole(_ sender: Any?) { focusedBrowser?.toggleConsole() }
    /// ⇧⌘C: pick an element of the page and tell the agent what is wrong with it (again: give up).
    @objc func browserPointAtElement(_ sender: Any?) {
        guard let browser = focusedBrowser else { return NSSound.beep() }
        browser.togglePointing()
    }
    @objc func browserSEOReport(_ sender: Any?) {
        guard let pane = controller.focusedPane, pane.browser != nil else { return NSSound.beep() }
        controller.runDeveloperAction(.seo, paneID: pane.id)
    }

    /// ⌘T: a new tab beside the focused pane (a browser tab in a browser, else a terminal).
    @objc func newTab(_ sender: Any?) { _ = try? controller.newTab() }
    @objc func nextTab(_ sender: Any?) { controller.selectAdjacentTab(offset: 1) }
    @objc func previousTab(_ sender: Any?) { controller.selectAdjacentTab(offset: -1) }
    @objc func moveTabLeft(_ sender: Any?) { controller.moveFocusedTab(by: -1) }
    @objc func moveTabRight(_ sender: Any?) { controller.moveFocusedTab(by: 1) }

    /// The focused pane is a tab of a group.
    private var focusedPaneIsTab: Bool {
        guard let workspace = controller.selectedWorkspace, let id = workspace.focusedPaneID else { return false }
        return workspace.root?.leaf(for: id)?.isTabGroup == true
    }
    @objc func openBrowser(_ sender: Any?) {
        guard (try? controller.split(direction: .right, kind: .browser)) != nil else { return }
        focusedBrowser?.focusAddressBar()
    }

    /// ⇧⌘O: pick a file and show it in a preview split to the right of the focused pane.
    @objc func openInPreview(_ sender: Any?) {
        windowController?.showWindow(nil)
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = String(localized: "Choose a file to preview")
        panel.prompt = String(localized: "Preview")
        if let directory = controller.selectedWorkspace?.workingDirectory, controller.selectedWorkspace?.isRemote == false {
            panel.directoryURL = URL(fileURLWithPath: directory, isDirectory: true)
        }
        let open: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            if self.controller.focusedPane == nil { self.controller.createWorkspace() }
            do {
                try self.controller.openFile(path: url.path)
            } catch {
                NSSound.beep()
            }
        }
        if let window = windowController?.window { panel.beginSheetModal(for: window, completionHandler: open) } else { open(panel.runModal()) }
    }

    /// File › New Issues Pane (#1119): the issues of the GitHub repository the focused pane is in, split to its right.
    /// The pane says when the folder is in none; an SSH pane (the folder is on the server): a beep.
    @objc func openIssuesPane(_ sender: Any?) {
        windowController?.showWindow(nil)
        guard let pane = controller.focusedPane, let folder = controller.issuesFolder(for: pane),
              let target = try? PreviewTarget.checked(path: folder, format: .issues) else { return NSSound.beep() }
        if pane.preview?.format == .issues {
            pane.preview?.open(path: target.path, format: .issues)
            return
        }
        do {
            try controller.split(paneID: pane.id, direction: .right, kind: .preview, file: target)
        } catch {
            NSSound.beep()
        }
    }

    /// File › New Mail Pane.
    @objc func openMailPane(_ sender: Any?) {
        windowController?.showWindow(nil)
        if controller.focusedPane == nil { controller.createWorkspace() }
        do { try controller.openMail() } catch { NSSound.beep() }
    }

    /// ⇧⌘E: a files pane split to the right of the focused pane, in its folder (docs/guide/files.md). From an SSH pane
    /// it lists that pane's remote folder on its host.
    @objc func openFilesPane(_ sender: Any?) {
        windowController?.showWindow(nil)
        if controller.focusedPane == nil { controller.createWorkspace() }
        if let pane = controller.focusedPane, let ssh = pane.ssh {
            let folder = pane.workingDirectory ?? ssh.launch.remoteCwd ?? ""
            _ = try? controller.openFolder(paneID: pane.id, path: folder, host: ssh.launch.host)
            return
        }
        if let files = controller.focusedPane?.files, let host = files.host {
            _ = try? controller.split(direction: .right, kind: .files, cwd: files.folder, filesHost: host)
            return
        }
        _ = try? controller.split(direction: .right, kind: .files)
    }

    /// File › Open Folder Tree (⌃⌘E), also the sidebar's folder tree button: the workspace's folder as a tree.
    @objc func openFolderTree(_ sender: Any?) {
        windowController?.showWindow(nil)
        do { try controller.openFolderTreePane() } catch { NSSound.beep() }
    }

    /// File › New Remote Files Pane…: a folder on an SSH host.
    @objc func openRemoteFilesPane(_ sender: Any?) {
        windowController?.showWindow(nil)
        RemoteFilesSheet.present(in: windowController?.window, controller: controller)
    }

    /// Window › Transfers.
    @objc func showTransfers(_ sender: Any?) {
        TransfersWindowController.shared.showWindow(nil)
    }

    // Pane › Files (the focused files pane; its list also takes the keys in docs/reference/shortcuts.md).
    @objc func filesCopyToOtherPane(_ sender: Any?) { focusedFiles?.copyToOtherPane() }
    @objc func filesMoveToOtherPane(_ sender: Any?) { focusedFiles?.moveToOtherPane() }
    @objc func filesCompare(_ sender: Any?) { focusedFiles?.compareWithOtherPane() }
    @objc func filesNewFolder(_ sender: Any?) { focusedFiles?.newFolder() }
    @objc func filesRename(_ sender: Any?) { focusedFiles?.renameSelection() }
    @objc func filesMoveToTrash(_ sender: Any?) { focusedFiles?.moveToTrash() }
    @objc func filesPreview(_ sender: Any?) { focusedFiles?.previewSelection() }
    @objc func filesEdit(_ sender: Any?) { focusedFiles?.editSelection() }
    @objc func filesStopEditing(_ sender: Any?) { focusedFiles?.stopEditing() }
    @objc func filesEnclosingFolder(_ sender: Any?) { focusedFiles?.goUp() }
    @objc func filesGoToFolder(_ sender: Any?) { focusedFiles?.goToFolder() }
    @objc func filesConnectToServer(_ sender: Any?) { focusedFiles?.connectToServer() }
    @objc func filesToggleHidden(_ sender: Any?) { focusedFiles?.toggleHiddenFiles() }
    @objc func filesToggleTree(_ sender: Any?) { focusedFiles?.toggleFolderTree() }
    @objc func filesToggleFollow(_ sender: Any?) { focusedFiles?.toggleFollowTerminal() }
    @objc func filesOpenTerminal(_ sender: Any?) { focusedFiles?.openTerminalHere() }

    // MARK: Export / import (AppController+Transfer.swift)

    @objc func exportWorkspaces(_ sender: Any?) {
        windowController?.showWindow(nil)
        let bundle: WorkspaceBundle
        do {
            bundle = try controller.exportBundle()
        } catch {
            return showTransferError(String(localized: "Cannot export workspaces"), error)
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "cmds-workspaces.json"
        panel.allowedContentTypes = [.json]
        panel.message = String(localized: "Workspaces and their agent sessions, to import into another cmds")
        let save: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            do {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                try encoder.encode(bundle).write(to: url, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            } catch {
                self?.showTransferError(String(localized: "Cannot export workspaces"), error)
            }
        }
        if let window = windowController?.window { panel.beginSheetModal(for: window, completionHandler: save) } else { save(panel.runModal()) }
    }

    @objc func importWorkspaces(_ sender: Any?) {
        windowController?.showWindow(nil)
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.json]
        panel.message = String(localized: "Choose a workspace file exported from cmds")
        panel.prompt = String(localized: "Import")
        let open: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            let bundle: WorkspaceBundle
            do {
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                guard size <= WorkspaceBundle.maxBytes else { throw TransferError("bundle is too large (max \(WorkspaceBundle.maxBytes) bytes)") }
                bundle = try WorkspaceBundle.read(try Data(contentsOf: url))
            } catch {
                return self.showTransferError(String(localized: "Cannot import workspaces"), error)
            }
            DispatchQueue.main.async { self.confirmImport(bundle) }
        }
        if let window = windowController?.window { panel.beginSheetModal(for: window, completionHandler: open) } else { open(panel.runModal()) }
    }

    /// With workspaces open: add the imported ones after them, or replace them.
    private func confirmImport(_ bundle: WorkspaceBundle) {
        guard !controller.workspaces.isEmpty else {
            controller.importBundle(bundle)
            return
        }
        let alert = NSAlert()
        let count = bundle.workspaces.count
        let sessions = bundle.agentSessionCount
        alert.messageText = String(localized: "Import Workspaces")
        alert.informativeText = String(localized: "Workspaces: \(count), agent sessions: \(sessions). Add keeps the open workspaces; Replace closes them.")
        alert.addButton(withTitle: String(localized: "Add"))
        alert.addButton(withTitle: String(localized: "Replace"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        let handle: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            switch response {
            case .alertFirstButtonReturn: self?.controller.importBundle(bundle, mode: .append)
            case .alertSecondButtonReturn: self?.controller.importBundle(bundle, mode: .replace)
            default: break
            }
        }
        if let window = windowController?.window { alert.beginSheetModal(for: window, completionHandler: handle) } else { handle(alert.runModal()) }
    }

    /// Pane › Export Scrollback… (#253): the focused terminal's whole scrollback to a file the user picks (mode 0600;
    /// the save panel has already asked about replacing an existing file). Optionally with ANSI colours.
    @objc func exportScrollback(_ sender: Any?) {
        guard let pane = focusedTerminalPane else { return NSSound.beep() }
        windowController?.showWindow(nil)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = ScrollbackExport.fileName(title: pane.title)  // "Terminal …" for an untitled pane
        panel.allowedContentTypes = [.plainText]
        panel.allowsOtherFileTypes = true
        panel.message = String(localized: "The pane's whole scrollback. It may contain passwords or tokens; the file is readable only by you.")
        let colours = NSButton(checkboxWithTitle: String(localized: "Keep colors (ANSI escape codes)"), target: nil, action: nil)
        colours.state = .off
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 32))
        colours.frame.origin = NSPoint(x: 12, y: 8)
        colours.sizeToFit()
        accessory.addSubview(colours)
        panel.accessoryView = accessory
        let paneID = pane.id
        let save: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            let ansi = colours.state == .on
            Task { @MainActor in
                do {
                    _ = try await self.controller.exportScrollback(paneID: paneID, path: url.path, ansi: ansi, force: true)
                } catch {
                    self.showTransferError(String(localized: "Cannot export the scrollback"), error)
                }
            }
        }
        if let window = windowController?.window { panel.beginSheetModal(for: window, completionHandler: save) } else { save(panel.runModal()) }
    }

    private func showTransferError(_ title: String, _ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = (error as? TransferError)?.message ?? (error as? RPCError)?.message ?? error.localizedDescription
        if let window = windowController?.window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }

    // MARK: Agent sessions

    @objc func resumeAgentSession(_ sender: Any?) {
        guard let pane = controller.focusedPane, controller.requestResume(pane) == nil else { return NSSound.beep() }
    }

    /// Help › Getting Started: the first-run chooser again (#1096).
    @objc func showGettingStarted(_ sender: Any?) {
        FirstRunChooser.present(in: windowController?.window, controller: controller)
    }

    /// Pane › Restore Checkpoint… (#1096): the focused terminal's project back to before an agent's turn.
    @objc func restoreCheckpoint(_ sender: Any?) {
        guard let pane = focusedTerminalPane else { return NSSound.beep() }
        controller.chooseCheckpoint(for: pane)
    }

    @objc func resumeAllAgentSessions(_ sender: Any?) {
        _ = try? controller.resumeAgentSessions(paneID: nil, all: true, byPerson: true)
    }

    @objc func setAgentResumeMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = AgentResumeMode(rawValue: raw) else { return }
        AgentResumeSettings.mode = mode
    }

    /// View › Show as Chat / Show CLI (#593): the focused Claude Code pane's conversation as a chat, or back.
    @objc func toggleChatView(_ sender: Any?) {
        guard let pane = controller.focusedPane else { return NSSound.beep() }
        do {
            try controller.setChatShown(pane, pane.chatView == nil)
        } catch {
            NSSound.beep()
        }
    }

    /// View › Show Subagents (same setting as Settings › Agents).
    @objc func setSubagentDisplay(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let display = SubagentDisplay(rawValue: raw) else { return }
        AppSettings.shared.showSubagents = display
    }

    @objc func focusLeft(_ sender: Any?) { windowController?.focusNeighbor(.left) }
    @objc func focusRight(_ sender: Any?) { windowController?.focusNeighbor(.right) }
    @objc func focusUp(_ sender: Any?) { windowController?.focusNeighbor(.up) }
    @objc func focusDown(_ sender: Any?) { windowController?.focusNeighbor(.down) }
    /// ⌥⇧⌘ + arrow: swaps the focused pane with its neighbour on screen (also across tiles; #218).
    @objc func swapLeft(_ sender: Any?) { swap(.left) }
    @objc func swapRight(_ sender: Any?) { swap(.right) }
    @objc func swapUp(_ sender: Any?) { swap(.up) }
    @objc func swapDown(_ sender: Any?) { swap(.down) }
    private func swap(_ direction: FocusDirection) {
        guard let pane = controller.focusedPane, let other = windowController?.content.neighbor(of: pane.id, direction: direction)
        else { return NSSound.beep() }
        do {
            try controller.swapPanes(a: pane.id, b: other)
            try controller.focusPane(id: pane.id)
        } catch {
            NSSound.beep()  // as a drop that cannot be done (#223)
        }
    }

    /// Pane › Move to Workspace…: a picker of the other workspaces (and a new one) in the command palette's panel.
    @objc func moveToWorkspace(_ sender: Any?) {
        guard let pane = controller.focusedPane else { return }
        windowController?.showWindow(nil)
        CommandPalette.presentWorkspacePicker(movingPane: pane.id, controller: controller, over: windowController?.window)
    }

    @objc func moveToNewWorkspace(_ sender: Any?) {
        guard let pane = controller.focusedPane else { return NSSound.beep() }
        controller.movePaneToNewWorkspaceFromUI(paneID: pane.id)
    }

    /// ⌃⌘ + arrow (#919): moves the divider next to the focused pane that runs across that direction (the nearest
    /// side-by-side split for ←/→, stacked for ↑/↓), 40 pt a press, as dragging it would. Beeps when there is none.
    @objc func moveDividerLeft(_ sender: Any?) { moveDivider(.left) }
    @objc func moveDividerRight(_ sender: Any?) { moveDivider(.right) }
    @objc func moveDividerUp(_ sender: Any?) { moveDivider(.up) }
    @objc func moveDividerDown(_ sender: Any?) { moveDivider(.down) }

    static let dividerStep: CGFloat = 40

    private func dividerView(_ direction: FocusDirection) -> SplitContainerView? {
        guard let pane = controller.focusedPane, let workspace = controller.workspace(id: pane.workspaceID),
              workspace.zoomedPaneID == nil,
              let split = workspace.root?.leaf(for: pane.id)?.enclosingSplit(axis: direction == .left || direction == .right ? .horizontal : .vertical)
        else { return nil }
        return windowController?.content.splitView(for: split)
    }

    private func moveDivider(_ direction: FocusDirection) {
        guard let view = dividerView(direction),
              view.moveDivider(by: direction == .left || direction == .up ? -Self.dividerStep : Self.dividerStep)
        else { return NSSound.beep() }
        // VoiceOver hears where the divider is now.
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: String(localized: "\(Int((view.node.ratio * 100).rounded()))%"),
            .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }

    #if DEBUG
    /// Tests (`debug.divider`, #919): whether the command for `direction` is available, and with `press` runs it as
    /// the menu would (the views' ratio afterwards).
    func debugDivider(_ direction: String, press: Bool) throws -> JSONValue {
        let directions: [String: FocusDirection] = ["left": .left, "right": .right, "up": .up, "down": .down]
        guard let focus = directions[direction] else { throw RPCError.invalidParams("direction: left, right, up or down") }
        let view = dividerView(focus)
        if press { moveDivider(focus) }
        return .object(["enabled": .bool(view != nil), "ratio": view.map { .number($0.node.ratio) } ?? .null])
    }
    #endif

    /// ⇧⌘↩: zooms the active tile in the tiled view, else the focused pane.
    @objc func toggleZoom(_ sender: Any?) {
        if controller.isTiling { controller.toggleTileZoom() } else { try? controller.toggleZoom() }
    }
    @objc func toggleTileAll(_ sender: Any?) { controller.goToPanes { controller.toggleTileAll() } }
    @objc func tileSelected(_ sender: Any?) { controller.goToPanes { controller.restoreTileSelection() } }
    @objc func showSingleWorkspace(_ sender: Any?) { try? controller.goToPanes { try controller.setTiling(.off) } }
    @objc func jumpToAttention(_ sender: Any?) { controller.goToPanes { controller.jumpToNextAttention() } }
    /// ⌃⇧⌘ + arrow: moves the active tile (beeps at the edge).
    @objc func moveTileLeft(_ sender: Any?) { moveTile(.left) }
    @objc func moveTileRight(_ sender: Any?) { moveTile(.right) }
    @objc func moveTileUp(_ sender: Any?) { moveTile(.up) }
    @objc func moveTileDown(_ sender: Any?) { moveTile(.down) }
    private func moveTile(_ direction: TileArrangement.Direction) {
        if !controller.moveActiveTile(direction) { NSSound.beep() }
    }

    // MARK: Browser

    @objc func browserFocusAddress(_ sender: Any?) { focusedBrowser?.focusAddressBar() }
    /// ⌘R: reload the focused browser, preview or files pane, or reconnect the focused SSH pane whose ssh is not running.
    @objc func browserReload(_ sender: Any?) {
        if let pane = controller.focusedDisconnectedSSHPane {
            try? controller.connectSSH(paneID: pane.id)
        } else if let preview = controller.focusedPane?.preview {
            preview.reload()
        } else if let files = focusedFiles {
            files.reload()
        } else {
            focusedBrowser?.reload()
        }
    }
    /// View › Reload on File Changes: the focused browser pane's watch on or off (#252).
    @objc func browserToggleWatch(_ sender: Any?) { focusedBrowser?.toggleWatch() }
    /// ⌘[ / ⌘]: the focused browser's or files pane's history.
    @objc func browserBack(_ sender: Any?) {
        if let files = focusedFiles { files.goBack() } else { focusedBrowser?.goBack() }
    }
    @objc func browserForward(_ sender: Any?) {
        if let files = focusedFiles { files.goForward() } else { focusedBrowser?.goForward() }
    }

    // MARK: View / Help

    @objc func toggleSidebar(_ sender: Any?) { windowController?.toggleSidebar() }
    @objc func toggleConsole(_ sender: Any?) { windowController?.toggleConsole() }
    @objc func toggleCompactSidebar(_ sender: Any?) { windowController?.toggleCompactSidebar() }
    @objc func toggleShortRows(_ sender: Any?) { AppSettings.shared.shortSidebarRows.toggle() }
    @objc func filterWorkspaces(_ sender: Any?) { windowController?.showSidebarFilter() }
    @objc func toggleWorkspaceUsage(_ sender: Any?) {
        SidebarPreferences.showsWorkspaceUsage.toggle()
        windowController?.sidebar.reload()
    }
    @objc func toggleGroupByProject(_ sender: Any?) {
        guard let sidebar = windowController?.sidebar else { return }
        sidebar.setGroupsByProject(!sidebar.groupsByProject)
    }

    @objc func showPermissionQuestions(_ sender: Any?) { PermissionQuestionsWindowController.shared.show() }
    @objc func showMarks(_ sender: Any?) { MarksWindowController.shared.showWindow(sender) }
    @objc func showFeedback(_ sender: Any?) { FeedbackWindowController.shared.showFeedback(sender) }

    @objc func showShortcuts(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Keyboard Shortcuts")
        alert.informativeText = String(localized: """
            New workspace ⌘N · Close pane ⌘W · Close workspace ⇧⌘W
            Workspace 1–9 ⌘1…⌘9 · Next/previous ⌃Tab / ⌃⇧Tab, ⇧⌘] / ⇧⌘[
            Split right ⌘D · Split down ⇧⌘D · Zoom pane ⇧⌘↩
            New tab ⌘T · Next/previous tab ⌥⌘] / ⌥⌘[ · Close tab ⌘W
            Focus pane ⌥⌘←/→/↑/↓ · Swap pane ⌥⇧⌘←/→/↑/↓ · Next attention ⇧⌘U
            Browser split ⇧⌘B · Address ⌘L · Reload ⌘R · Back ⌘[ · Forward ⌘]
            Open in Preview ⇧⌘O · ⌘-click a file path in a terminal to preview it
            New Files Pane ⇧⌘E · Open Folder Tree ⌃⌘E · in the list: Return open · Space preview · F5/F6 copy/move to the other pane · F2 rename · F7 new folder · ⌘⌫ Trash · ⌘↑ up · ⇧⌘. hidden files
            Toggle sidebar ⌘B · Rename workspace ⇧⌘R
            Tile workspaces: ⌘-click / ⇧-click in the sidebar · Tile all ⌃⌘T · Zoom tile ⇧⌘↩
            """)
        if let window = windowController?.window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }

    // MARK: Debug

    #if DEBUG
    /// Lights a pane that is not focused (or the focused one when it is alone), to exercise the ring.
    @objc func debugNotifyOtherPane(_ sender: Any?) {
        let panes = controller.workspaces.flatMap(\.orderedPanes)
        let target = panes.first { $0.id != controller.focusedPane?.id } ?? controller.focusedPane
        guard let target else { return }
        try? controller.notify(paneID: target.id, title: "Debug", body: "Agent is waiting for input in \(target.id)")
    }

    /// Notifies the focused pane after 3 s, so it can be tested with the app in the background.
    @objc func debugNotifyFocusedPaneLater(_ sender: Any?) {
        guard let id = controller.focusedPane?.id else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            MainActor.assumeIsolated {
                try? self?.controller.notify(paneID: id, title: "Debug", body: "Delayed notification for \(id)")
            }
        }
    }

    @objc func debugSetStatus(_ sender: Any?) {
        try? controller.setStatus(workspaceID: nil, text: "Status set at \(Date().formatted(date: .omitted, time: .standard))")
    }
    #endif

    // MARK: Validation

    /// What works while the operations view lies over the panes (#1488): all else would act on a pane that nobody sees.
    /// A new command that needs no pane is added here on purpose.
    private static let worksInOperations: Set<Selector> = [
        #selector(showDevelopment(_:)), #selector(showOperations(_:)), #selector(showCommandPalette(_:)),
        #selector(newWorkspace(_:)), #selector(newSSHWorkspace(_:)), #selector(newWorktreeWorkspace(_:)),
        #selector(newAgentOnLocalModel(_:)), #selector(reopenClosedWorkspace(_:)), #selector(selectWorkspace(_:)),
        #selector(nextWorkspace(_:)), #selector(previousWorkspace(_:)), #selector(jumpToAttention(_:)),
        #selector(toggleTileAll(_:)), #selector(tileSelected(_:)), #selector(showSingleWorkspace(_:)),
        #selector(findInAllTerminals(_:)), #selector(filterWorkspaces(_:)),
        #selector(toggleSidebar(_:)), #selector(toggleCompactSidebar(_:)), #selector(toggleShortRows(_:)),
        #selector(toggleConsole(_:)), #selector(toggleWorkspaceUsage(_:)), #selector(toggleGroupByProject(_:)),
        #selector(makeGroupsFromProjects(_:)), #selector(setAgentResumeMode(_:)), #selector(setSubagentDisplay(_:)),
        #selector(resumeAllAgentSessions(_:)), #selector(exportWorkspaces(_:)), #selector(importWorkspaces(_:)),
        #selector(showTransfers(_:)), #selector(showPermissionQuestions(_:)), #selector(showMarks(_:)),
        #selector(showShortcuts(_:)), #selector(showGettingStarted(_:)), #selector(showFeedback(_:)),
    ]

    /// Also while the keys are in the console's conversation, which stays in view.
    private static let findsInChat: Set<Selector> = [#selector(find(_:)), #selector(findNext(_:)), #selector(findPrevious(_:))]

    @objc func showDevelopment(_ sender: Any?) { controller.setOperationsShown(false) }
    @objc func showOperations(_ sender: Any?) {
        windowController?.showWindow(nil)
        controller.setOperationsShown(true)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if controller.operationsShown, let action = menuItem.action, !Self.worksInOperations.contains(action),
           !(keyChat != nil && Self.findsInChat.contains(action)) { return false }
        switch menuItem.action {
        case #selector(showDevelopment(_:)), #selector(showOperations(_:)):
            menuItem.state = (menuItem.action == #selector(showOperations(_:))) == controller.operationsShown ? .on : .off
            return AppController.operationsEnabled
        case #selector(find(_:)):
            return keyChat != nil || focusedTerminalPane != nil || focusedBrowser != nil || focusedPreview?.canFind == true
        case #selector(findInProject(_:)):
            return controller.focusedPane.flatMap(controller.issuesFolder(for:)) != nil
        case #selector(runCheck(_:)):
            return controller.canRunCheck
        case #selector(exportScrollback(_:)):
            return focusedTerminalPane != nil
        case #selector(restoreCheckpoint(_:)):
            return focusedTerminalPane.map { $0.ssh == nil && $0.workingDirectory != nil } ?? false
        case #selector(findNext(_:)), #selector(findPrevious(_:)):
            if let chat = keyChat { return chat.find.isOpen }
            if let pane = focusedTerminalPane { return pane.find.isOpen }
            return focusedPageFind?.isOpen == true
        case #selector(browserReload(_:)):
            if controller.focusedDisconnectedSSHPane != nil {
                menuItem.title = String(localized: "Reconnect SSH")
                return true
            }
            if controller.focusedPane?.preview != nil {
                menuItem.title = String(localized: "Reload Preview")
                return true
            }
            if focusedFiles != nil {
                menuItem.title = String(localized: "Reload Folder")
                return true
            }
            menuItem.title = String(localized: "Reload Page")
            return focusedBrowser != nil
        case #selector(toggleChatView(_:)):
            let pane = controller.focusedPane
            menuItem.title = pane?.chatView != nil
                ? String(localized: "Show CLI", comment: "View menu (#593): back from the chat view to the agent's terminal")
                : String(localized: "Show as Chat", comment: "View menu (#593): show the focused Claude Code pane as a chat")
            return pane?.chatView != nil || pane?.chatSource != nil
        case #selector(resumeAgentSession(_:)):
            return controller.focusedPane?.resumeOffer != nil
        case #selector(resumeAllAgentSessions(_:)):
            return controller.pendingResumeCount > 0
        case #selector(setAgentResumeMode(_:)):
            menuItem.state = (menuItem.representedObject as? String) == AgentResumeSettings.mode.rawValue ? .on : .off
            return true
        case #selector(setSubagentDisplay(_:)):
            menuItem.state = (menuItem.representedObject as? String) == AppSettings.shared.showSubagents.rawValue ? .on : .off
            return true
        case #selector(installRemoteHelper(_:)):
            return controller.focusedPane?.ssh?.connected == true
        case #selector(flutterHotReload(_:)), #selector(flutterHotRestart(_:)):
            // Cheap first: only a device live view looks at the terminals.
            guard let pane = controller.focusedPane, pane.preview != nil else { return false }
            return DeviceService.shared.hasFlutterRun(forLiveView: pane.id)
        case #selector(browserBack(_:)):
            if let files = focusedFiles { return !files.backStack.isEmpty }
            return focusedBrowser != nil
        case #selector(browserForward(_:)):
            if let files = focusedFiles { return !files.forwardStack.isEmpty }
            return focusedBrowser != nil
        case #selector(browserFocusAddress(_:)):
            return focusedBrowser != nil
        case #selector(browserToggleWatch(_:)):
            menuItem.state = focusedBrowser?.watch != nil ? .on : .off
            return focusedBrowser != nil
        case #selector(filesToggleHidden(_:)):
            menuItem.state = focusedFiles?.showHidden == true ? .on : .off
            return focusedFiles != nil
        case #selector(filesToggleTree(_:)):
            menuItem.state = focusedFiles?.showsFolderTree == true ? .on : .off
            return focusedFiles != nil
        case #selector(filesToggleFollow(_:)):
            menuItem.state = focusedFiles?.followsTerminal == true ? .on : .off
            return focusedFiles != nil
        case #selector(filesCopyToOtherPane(_:)), #selector(filesMoveToOtherPane(_:)),
             #selector(filesMoveToTrash(_:)), #selector(filesPreview(_:)):
            return focusedFiles?.selectedEntries.isEmpty == false
        case #selector(filesCompare(_:)):
            return focusedFiles?.otherPane?() != nil
        case #selector(filesEdit(_:)):
            return focusedFiles?.selectedEntries.contains { !$0.isFolder } == true
        case #selector(filesStopEditing(_:)):
            guard let files = focusedFiles else { return false }
            return !files.editSessions(for: files.selectedEntries).isEmpty
        case #selector(filesRename(_:)):
            // One row, like Rename in the list's context menu.
            return focusedFiles?.selectedEntries.count == 1
        case #selector(filesNewFolder(_:)), #selector(filesEnclosingFolder(_:)), #selector(filesGoToFolder(_:)), #selector(filesConnectToServer(_:)),
             #selector(filesOpenTerminal(_:)):
            return focusedFiles != nil
        case #selector(browserViewSource(_:)), #selector(browserSEOReport(_:)):
            return focusedBrowser != nil
        case #selector(browserPointAtElement(_:)):
            menuItem.state = focusedBrowser?.isPointing == true ? .on : .off
            return focusedBrowser != nil
        case #selector(browserToggleConsole(_:)):
            menuItem.title = focusedBrowser?.isConsoleOpen == true ? String(localized: "Hide Console") : String(localized: "Show Console")
            return focusedBrowser != nil
        case #selector(nextTab(_:)), #selector(previousTab(_:)), #selector(moveTabLeft(_:)), #selector(moveTabRight(_:)):
            return focusedPaneIsTab
        case #selector(closePane(_:)):
            menuItem.title = focusedPaneIsTab ? String(localized: "Close Tab") : String(localized: "Close Pane")
            return controller.focusedPane != nil
        case #selector(reopenClosedWorkspace(_:)):
            return !controller.closedWorkspaces.entries.isEmpty
        case #selector(closeWorkspace(_:)), #selector(splitRight(_:)), #selector(newTab(_:)),
             #selector(splitDown(_:)), #selector(openBrowser(_:)), #selector(renameWorkspace(_:)),
             #selector(focusLeft(_:)), #selector(focusRight(_:)), #selector(focusUp(_:)), #selector(focusDown(_:)):
            return controller.focusedPane != nil
        case #selector(swapLeft(_:)), #selector(swapRight(_:)), #selector(swapUp(_:)), #selector(swapDown(_:)):
            let directions: [Selector: FocusDirection] = [#selector(swapLeft(_:)): .left, #selector(swapRight(_:)): .right,
                                                          #selector(swapUp(_:)): .up, #selector(swapDown(_:)): .down]
            guard let pane = controller.focusedPane, let action = menuItem.action, let direction = directions[action] else {
                return false
            }
            return windowController?.content.neighbor(of: pane.id, direction: direction) != nil
        case #selector(moveDividerLeft(_:)), #selector(moveDividerRight(_:)), #selector(moveDividerUp(_:)),
             #selector(moveDividerDown(_:)):
            let directions: [Selector: FocusDirection] = [#selector(moveDividerLeft(_:)): .left, #selector(moveDividerRight(_:)): .right,
                                                          #selector(moveDividerUp(_:)): .up, #selector(moveDividerDown(_:)): .down]
            guard let action = menuItem.action, let direction = directions[action] else { return false }
            return dividerView(direction) != nil
        case #selector(moveToWorkspace(_:)):
            guard let workspace = controller.selectedWorkspace, controller.focusedPane != nil else { return false }
            return controller.workspaces.count > 1 || workspace.panes.count > 1
        case #selector(moveToNewWorkspace(_:)):
            return controller.focusedPane != nil && (controller.selectedWorkspace?.panes.count ?? 0) > 1
        case #selector(toggleCompactSidebar(_:)):
            menuItem.state = windowController?.sidebar.isCompact == true ? .on : .off
            return true
        case #selector(toggleShortRows(_:)):
            menuItem.state = AppSettings.shared.shortSidebarRows ? .on : .off
            return windowController?.sidebar.isCompact != true
        case #selector(toggleWorkspaceUsage(_:)):
            menuItem.state = SidebarPreferences.showsWorkspaceUsage ? .on : .off
            return true
        case #selector(toggleGroupByProject(_:)):
            // Named groups take its place (Make Groups from Projects).
            let named = controller.workspaces.contains { $0.group != nil }
            menuItem.state = windowController?.sidebar.groupsByProject == true && !named ? .on : .off
            return !named
        case #selector(makeGroupsFromProjects(_:)):
            return controller.workspaces.count >= 2
        case #selector(removeFromWorkspaceGroup(_:)):
            // As the action: the tiled workspaces while tiled, else the selected one.
            let ids = controller.isTiling ? controller.tiledWorkspaceIDs : controller.selectedWorkspaceID.map { [$0] } ?? []
            return ids.contains { controller.workspace(id: $0)?.group != nil }
        case #selector(toggleWorkspaceGroupCollapsed(_:)):
            let group = controller.selectedWorkspace?.group
            menuItem.title = group.map { controller.collapsedGroups.contains($0) } == true
                ? String(localized: "Expand Group") : String(localized: "Collapse Group")
            return group != nil
        case #selector(moveWorkspaceUp(_:)), #selector(moveWorkspaceDown(_:)), #selector(newWorkspaceGroup(_:)):
            return controller.selectedWorkspaceID != nil
        case #selector(toggleZoom(_:)):
            if controller.isTiling {
                menuItem.title = String(localized: "Zoom Tile")
                menuItem.state = controller.tileZoomedWorkspaceID != nil ? .on : .off
                return true
            }
            menuItem.title = String(localized: "Zoom Pane")
            menuItem.state = controller.selectedWorkspace?.zoomedPaneID != nil ? .on : .off
            return (controller.selectedWorkspace?.panes.count ?? 0) > 1
        case #selector(toggleTileAll(_:)):
            menuItem.state = controller.isTiling && controller.tileMode == .all ? .on : .off
            return controller.isTiling || controller.workspaces.count >= 2
        case #selector(tileSelected(_:)):
            return controller.canRestoreTileSelection
        case #selector(showSingleWorkspace(_:)):
            return controller.isTiling
        case #selector(moveTileLeft(_:)), #selector(moveTileRight(_:)), #selector(moveTileUp(_:)),
             #selector(moveTileDown(_:)):
            return controller.canMoveActiveTile
        case #selector(selectWorkspace(_:)):
            return controller.workspaces.indices.contains(menuItem.tag)
        case #selector(showChanges(_:)), #selector(showChangesSinceLastPrompt(_:)):
            // Only in a repository, as far as is known: the summary comes with the branch.
            return controller.selectedWorkspace.map { !$0.isRemote && $0.gitSummary != nil } ?? false
        case #selector(jumpToAttention(_:)):
            return controller.attentionCount > 0
        case #selector(toggleConsole(_:)):
            // A check mark while the console shows (VoiceOver says it too).
            menuItem.state = windowController?.isConsoleShown == true ? .on : .off
            return windowController != nil
        default:
            return true
        }
    }
}
