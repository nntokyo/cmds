import AppKit
import CmdsCore

/// "Carry On Anew…" in the bar of a pane whose account is at its limit (docs/internals/account-switch-detail.md, "A new session in a
/// pane of its own"): the next account could only take the conversation with Claude Code's account question, or not at all. A person sees the
/// text and starts a new session with it, in a new pane. The old pane, its session, queue and schedules are only read, never changed.
extension AppController {
    nonisolated static var carryOnFolder: URL { CmdsEnv.supportDirectoryURL().appendingPathComponent("carry-on", isDirectory: true) }

    private static var personsShell: String? { ProcessInfo.processInfo.environment["SHELL"] }

    func canCarryOn(_ change: AccountSwitch) -> Bool {
        guard case .offered(let problem?) = change.phase, change.session?.host == nil, let to = change.to, claudeAccounts.account(named: to) != nil,
              SessionCarryOn.isOffered(from: change.from.flatMap { claudeAccounts.account(named: $0) }, shell: Self.personsShell) else { return false }
        switch problem {
        case .ownerQuestion, .notShared: return true
        default: return false
        }
    }

    /// The bar's button: reads the conversation off the main thread, then shows the text. Nothing is written or started yet.
    func openCarryOn(_ pane: Pane) {
        // The limit ended while the bar was there: it is made anew, without the button.
        if let change = pane.accountSwitch, !canCarryOn(change) { return updateResumeBanner(pane) }
        guard let change = pane.accountSwitch, let to = change.to,
              let session = switchableSession(pane), let window = pane.container.window, window.attachedSheet == nil else { return }
        let words = SessionHandover.Words(
            intro: String(localized: "This work goes on from an earlier session. Look at the present state of the files before you go on.",
                          comment: "handover (#1434): first line of the text a new Claude Code session gets"),
            prompts: String(localized: "Last requests", comment: "handover (#1434): heading"),
            answer: String(localized: "Last answer", comment: "handover (#1434): heading"),
            todos: String(localized: "Still to do", comment: "handover (#1434): heading"),
            place: String(localized: "Folder and branch", comment: "handover (#1434): heading"),
            files: String(localized: "Changed files", comment: "handover (#1434): heading"))
        Task { @MainActor [weak self, weak pane, weak window] in
            let (text, masked) = await Task.detached(priority: .userInitiated) { SessionHandover(session: session).text(words) }.value
            guard self != nil, let pane, !pane.isClosing, let window, window.attachedSheet == nil else { return }
            SessionHandoverController.show(on: window, text: text, masked: masked, account: to) { [weak self, weak pane] text in
                self?.startCarryOn(from: pane, session: session, to: to, text: text) ?? nil
            }
        }
    }

    /// Start in the sheet. Returns why no pane was opened.
    private func startCarryOn(from pane: Pane?, session: AgentSession, to name: String, text: String) -> String? {
        let account = claudeAccounts.account(named: name)
        var isFolder: ObjCBool = false
        let folder = SessionCarryOn.workingFolder(session)
        let moment = SessionCarryOn.Moment(
            text: text, hasPane: pane.map { !$0.isClosing && workspace(id: $0.workspaceID) != nil } ?? false, account: account,
            hasConfigDir: account.map { ClaudeAccounts.configDirExists($0) } ?? false,
            hasFolder: FileManager.default.fileExists(atPath: folder, isDirectory: &isFolder) && isFolder.boolValue)
        if let refusal = SessionCarryOn.refusal(moment) { return Self.carryOnText(refusal, account: name) }
        guard let pane, let account else { return Self.carryOnText(.paneGone, account: name) }
        let notStarted = String(localized: "Claude Code could not be started here. This is the text for it:",
                                comment: "new pane (#1434): printed in the terminal, the text follows")
        guard let start = SessionCarryOn.prepare(text: text, workingFolder: folder, configDir: account.configDir, notStarted: notStarted,
                                                   in: Self.carryOnFolder, shell: Self.personsShell) else {
            return String(localized: "The new session could not be prepared on this Mac.", comment: "handover sheet (#1434)")
        }
        do {
            _ = try split(paneID: pane.id, direction: .right, cwd: folder, command: start.command, account: account)
            return nil
        } catch {
            try? FileManager.default.removeItem(at: start.folder)
            return Self.carryOnText(.paneGone, account: name)
        }
    }

    private static func carryOnText(_ refusal: SessionCarryOn.Refusal, account: String) -> String {
        switch refusal {
        case .emptyText: return String(localized: "The text is empty.", comment: "handover sheet (#1434)")
        case .tooLong: return String(localized: "The text is too long: shorten it.", comment: "handover sheet (#1434)")
        case .accountGone: return String(localized: "The account “\(account)” is not set up in cmds any more.", comment: "handover sheet (#1434)")
        case .accountLimited: return String(localized: "“\(account)” has hit its limit too.", comment: "handover (#1434)")
        case .notSignedIn: return AccountSwitchProblem.notSignedIn(account: account).localized
        case .folderGone: return String(localized: "The folder of this session is not there any more.", comment: "handover sheet (#1434)")
        case .paneGone: return String(localized: "The pane was closed meanwhile. Copy the text if you need it.", comment: "handover sheet (#1434)")
        }
    }
}

private extension SessionHandover {
    /// From the record of `session` and its folder. Slow.
    init(session: AgentSession) {
        if let path = ClaudeTurnState.transcriptPath(sessionID: session.sessionID, configDir: session.configDir) {
            self.init(transcriptPath: path)
        } else {
            self.init()
        }
        guard let folder = session.cwd else { return }
        self.folder = (folder as NSString).abbreviatingWithTildeInPath
        readGit(in: folder)
    }
}
