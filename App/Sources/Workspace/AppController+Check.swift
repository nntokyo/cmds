import AppKit
import CmdsCore

/// Workspace › Run Check (#1369): the workspace's one check command, such as its tests, in a tab of its own. A person gives it in the app
/// (`editCheckCommand`): it is never read from the repository, and no method, CLI command or MCP tool sets or starts it. The pane queue types it,
/// only at an empty prompt; the result stays in the tab and in the sidebar until the next run (`CheckRun`).
extension AppController {
    /// Its pane, while it is in the workspace.
    func checkPane(of workspace: Workspace) -> Pane? {
        guard let tag = workspace.checkPaneTag else { return nil }
        return workspace.panes.values.first { $0.scheduleTag == tag }
    }

    /// ⌃⌘R: runs the command of the selected workspace, or asks for it first.
    func runCheckFromMenu() {
        guard let workspace = selectedWorkspace else { return NSSound.beep() }
        guard workspace.checkCommand != nil else { return editCheckCommand(workspace, runs: true) }
        runCheck(workspace)
    }

    /// Whether Run Check does something: not while the check runs or waits for its prompt.
    var canRunCheck: Bool {
        guard let workspace = selectedWorkspace, !workspace.isRemote else { return false }
        return !isCheckActive(workspace)
    }

    /// Its check runs or waits. One whose end the shell did not tell (`exec zsh`) is over when the pane's own shell waits at an empty prompt.
    private func isCheckActive(_ workspace: Workspace) -> Bool {
        guard let pane = checkPane(of: workspace), let check = pane.check, check.isActive else { return false }
        if case .running(let since) = check, Date().timeIntervalSince(since) > 3, let front = pane.terminal?.foregroundProcessGroupID,
           PaneProcessProbe.isOwnShell(PaneProcessProbe.frontProcess(ofGroup: front)), let prompt = pane.terminal?.shellPromptState,
           prompt.isEmptyCommandLine {
            setCheck(.noResult, in: pane)
            return false
        }
        return true
    }

    func runCheck(_ workspace: Workspace) {
        guard let command = workspace.checkCommand, !workspace.isRemote, !isCheckActive(workspace) else { return NSSound.beep() }
        do {
            let pane: Pane
            if let own = checkPane(of: workspace) { pane = own } else {
                let info = try split(paneID: workspace.focusedPaneID, direction: .right, cwd: workspace.workingDirectory ?? NSHomeDirectory(),
                                     focus: false, asTab: true, keepsZoom: true)
                pane = try resolvePane(info.id)
                workspace.checkPaneTag = scheduleTag(for: pane)
                scheduleSave()
            }
            // What the run before left. A question stays marked, without a failure waiting behind it.
            if pane.attentionKind == .question { pane.failureBehindQuestion = nil } else { clearNotification(of: pane, before: Date()) }
            setCheck(.waiting, in: pane)
            do {
                pane.checkItemID = nil
                pane.checkItemID = try paneQueue.add(text: command, paneID: pane.id, from: CheckRun.queueSource, shell: true,
                                      expiresAt: Date().addingTimeInterval(CheckRun.deadline)).item.id
            } catch {
                setCheck(.notRun, in: pane)
                throw error
            }
        } catch {
            NSLog("cmds: the check did not start: \(error)")
            NSSound.beep()
        }
    }

    // MARK: Its result

    private func checkPane(for item: PaneQueue.Item) -> Pane? {
        workspaces.lazy.flatMap(\.orderedPanes).first { $0.scheduleTag == item.paneTag && $0.checkItemID == item.id }
    }

    func checkTypingEnded(_ item: PaneQueue.Item, _ outcome: PaneQueue.Outcome, typedAt: Date?) {
        guard let pane = checkPane(for: item) else { return }
        setCheck(.typed(outcome, at: typedAt, last: pane.lastCommand), in: pane)
    }

    func checkLapsed(_ item: PaneQueue.Item) {
        guard let pane = checkPane(for: item) else { return }
        setCheck(.notRun, in: pane)
    }

    /// A command finished in `pane`, or its shell ended (`Pane.lastCommand`).
    func checkPaneFinished(_ pane: Pane) {
        guard let check = pane.check, let last = pane.lastCommand else { return }
        setCheck(check.finished(last), in: pane)
    }

    private func setCheck(_ check: CheckRun, in pane: Pane) {
        guard pane.check != check else { return }
        (pane.check, pane.checkDate) = (check, Date())
        emit(.pane(workspaceID: pane.workspaceID, paneID: pane.id))
        emit(.workspace(id: pane.workspaceID))
    }

    // MARK: The command

    /// Workspace › Check Command…
    func editCheckCommandFromMenu() {
        guard let workspace = selectedWorkspace else { return NSSound.beep() }
        editCheckCommand(workspace, runs: false)
    }

    func setCheckCommand(_ text: String, workspace: Workspace) throws {
        workspace.checkCommand = try CheckRun.command(text)
        scheduleSave()
        emit(.workspace(id: workspace.id))
    }

    /// `runs`: asked for by Run Check, so the command runs when it is given.
    private func editCheckCommand(_ workspace: Workspace, runs: Bool, text: String? = nil, failed: Bool = false) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Check Command", comment: "title of the editor of the workspace's check command (#1369)")
        let help = String(localized: """
            One command for this workspace, such as npm test. Workspace › Run Check (⌃⌘R) runs it in a tab of its own. \
            Leave it empty for none.
            """, comment: "check command editor (#1369)")
        alert.informativeText = failed ? String(localized: "One line of at most 2000 characters, without tabs.", comment: "check command editor (#1369): the text cannot be a command") + "\n\n" + help : help
        if failed { alert.alertStyle = .warning }
        let field = NSTextField(string: text ?? workspace.checkCommand ?? "")
        field.frame = NSRect(x: 0, y: 0, width: 360, height: 24)
        field.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.setAccessibilityLabel(alert.messageText)
        alert.accessoryView = field
        alert.addButton(withTitle: runs ? String(localized: "Save and Run", comment: "check command editor (#1369)") : String(localized: "Save"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        let handle: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .alertFirstButtonReturn, self.workspace(id: workspace.id) != nil else { return }
            let edited = field.stringValue
            // After this sheet has gone.
            DispatchQueue.main.async {
                do {
                    try self.setCheckCommand(edited, workspace: workspace)
                    if runs, workspace.checkCommand != nil { self.runCheck(workspace) }
                } catch {
                    self.editCheckCommand(workspace, runs: runs, text: edited, failed: true)
                }
            }
        }
        if let window {
            alert.beginSheetModal(for: window, completionHandler: handle)
            alert.window.initialFirstResponder = field
        } else {
            alert.ask(then: handle)
        }
    }
}

extension CheckRun {
    /// The sidebar's line.
    @MainActor var text: String {
        switch self {
        case .waiting, .running: String(localized: "Check running", comment: "sidebar (#1369)")
        case .passed(let seconds): String(localized: "Check passed (\(Self.span(seconds)))", comment: "sidebar (#1369); argument: duration")
        case .failed(let code, let seconds):
            String(localized: "Check failed (exit \(code), \(Self.span(seconds)))", comment: "sidebar (#1369); arguments: exit code, duration")
        case .noResult: String(localized: "Check ended without a result", comment: "sidebar (#1369)")
        case .notRun: String(localized: "Check not run: look at its tab", comment: "sidebar (#1369): its tab was not at an empty prompt, or does not tell")
        }
    }

    @MainActor private static let formatter = DateComponentsFormatter()

    @MainActor private static func span(_ seconds: Double) -> String {
        formatter.unitsStyle = .abbreviated
        formatter.allowedUnits = seconds >= 3600 ? [.hour, .minute] : [.minute, .second]
        return formatter.string(from: seconds.rounded()) ?? "\(Int(seconds)) s"
    }
}

extension Workspace {
    /// The check while the sidebar's last line is about it.
    private var shownCheck: CheckRun? {
        guard let tag = checkPaneTag, let pane = panes.values.first(where: { $0.scheduleTag == tag }), let check = pane.check,
              check.isShown(since: pane.checkDate, notice: notificationText == nil ? nil : notificationSetAt, asks: panes.values.contains { $0.attentionKind == .question })
        else { return nil }
        return check
    }

    /// The last line tells of a failed check: it stays in a short row too.
    var showsFailedCheck: Bool {
        if case .failed = shownCheck { return true }
        return false
    }

    /// The sidebar's last line: what its panes tell or its check (#1369), whichever is newer.
    var statusLine: (text: String, level: NotificationLevel)? {
        shownCheck.map { ($0.text, $0.level) } ?? notificationText.map { ($0, notificationLevel) }
    }
}
