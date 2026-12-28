import AppKit
import Combine
import CmdsCore
import os
import UserNotifications

/// SSH panes: connecting, reconnecting and their remote state. (moved out of AppController.swift.)
extension AppController {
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
    static let maxRemoteCwdLength = 4096
    static let maxRemoteBranchLength = 256

    /// Starts (or restarts) the `ssh` of an SSH pane: a new terminal surface running the same command with a fresh
    /// remote socket. The pane's restricted API socket is created on first use.
    func connectSSH(paneID: String?) throws {
        try connectSSH(pane: try resolvePane(paneID), emitChange: true)
    }

    func connectSSH(pane: Pane, emitChange: Bool) throws {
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
           workspace.id == selectedWorkspaceID, !typingOutsidePanes {
            pane.focus()
        }
    }

    /// The pane's `ssh` exited: keep the pane and its last screen, show the Reconnect overlay, drop agent usage
    /// reported over that connection.
    func sshDidDisconnect(_ pane: Pane) {
        guard let ssh = pane.ssh, ssh.connected else { return }
        ssh.didDisconnect()
        // What an agent on the server asked cannot be answered here any more.
        if pane.attentionKind == .question { clearAttention(pane) }
        pane.agentSignals.endedAt = Date()
        if pane.agentUsage != nil {
            // The agent on the server went with the connection: offer to resume it after reconnecting.
            offerResumeAfterDisconnect(pane)
            pane.agentUsage = nil
            pane.agentSource = nil
            scheduleAgentRefresh()
        }
        pane.agentSignals.hasUsage = false
        updateAgentActivity(pane)
        pane.sshAnswerTask?.cancel()
        pane.sshAnswerTask = nil
        pane.sshAnswer.reset()
        hideSSHNoAnswer(pane)
        if pane.reconnectAfterSSHExit {
            // Reconnect from the no-answer bar: the person asked for a new connection.
            pane.reconnectAfterSSHExit = false
            emit(.pane(workspaceID: pane.workspaceID, paneID: pane.id))
            try? connectSSH(pane: pane, emitChange: true)
            return
        }
        pane.setSSHOverlay(.disconnected)
        if let workspace = workspace(id: pane.workspaceID), workspace.focusedPaneID == pane.id,
           workspace.id == selectedWorkspaceID, !typingOutsidePanes {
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
    /// `account`: the account that notification's action continues with.
    /// `posts` false: the caller posts a macOS notification of its own.
    /// `kind`: none: a failure or a notice, by `level`. A question marks its pane also when the person is looking at it (#1358).
    /// `date`: when it happened (a parked Codex hook event's arrival, #1162), else now.
    func raiseAttention(pane: Pane, title: String?, body: String, category: String? = nil, account: String? = nil,
                        level: NotificationLevel = .info, kind: AttentionKind? = nil, date: Date = Date(), posts: Bool = true) {
        guard let workspace = workspace(id: pane.workspaceID) else { return }
        let text = [title, body].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: ": ")
        workspace.notificationText = text.isEmpty ? nil : text
        workspace.notificationPaneID = text.isEmpty ? nil : pane.id
        workspace.notificationDate = date
        workspace.notificationLevel = level
        emit(.notification(workspaceID: workspace.id, paneID: pane.id, title: title, body: body))
        let kind = kind ?? (level == .error ? .failure : .notice), seen = isVisiblyFocused(pane)
        if !seen || !kind.endsWhenSeen {
            pane.setAttention(true, kind: kind, level: level, at: date)
            updateDockBadge()
            if posts, !seen, !NSApp.isActive {
                postUserNotification(pane: pane, workspace: workspace, title: title, body: body, category: category, account: account)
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
}
