import AppKit
import CmdsCore

/// An SSH pane whose host stopped answering (#919, `SSHAnswerWatch`): after a key, the screen is looked at once a
/// second; unchanged for 10 s, the pane says so with Reconnect. cmds adds no ssh options and ends nothing by itself.
extension AppController {
    /// A person pressed a key in `pane`.
    func sshKeyPressed(_ pane: Pane) {
        guard let ssh = pane.ssh, ssh.connected, let terminal = pane.terminal else { return }
        pane.sshAnswer.keyPressed(screen: Self.answerScreen(terminal), at: Date())
        guard pane.sshAnswerTask == nil else { return }
        pane.sshAnswerTask = Task { [weak self, weak pane] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, let pane, let ssh = pane.ssh, ssh.connected, let terminal = pane.terminal else { break }
                let verdict = pane.sshAnswer.check(screen: Self.answerScreen(terminal), at: Date())
                if verdict == .noAnswer { self.showSSHNoAnswer(pane) }
                if verdict == .answered || pane.sshAnswer.since == nil { break }
            }
            guard let pane else { return }
            pane.sshAnswerTask = nil
            pane.sshAnswer.reset()
            self?.hideSSHNoAnswer(pane)
        }
    }

    /// The visible text and the cursor: what a remote echo changes.
    private static func answerScreen(_ terminal: TerminalSurface) -> String {
        let cursor = terminal.cursorPosition.map { "\($0.row),\($0.col)" } ?? "-"
        return cursor + "\n" + terminal.visibleText()
    }

    private func showSSHNoAnswer(_ pane: Pane) {
        // Another bar (an agent resume offer, an account switch) keeps its place; Dismiss is kept until an answer.
        guard let ssh = pane.ssh, pane.container.banner == nil, !pane.sshNoAnswerDismissed else { return }
        let banner = SSHNoAnswerBannerView(host: ssh.launch.host, seconds: Int(SSHAnswerWatch.limit))
        banner.onReconnect = { [weak self, weak pane] in
            guard let self, let pane else { return }
            self.endSSHToReconnect(pane)
        }
        banner.onDismiss = { [weak self, weak pane] in
            guard let self, let pane else { return }
            pane.sshNoAnswerDismissed = true
            self.hideSSHNoAnswer(pane)
        }
        pane.container.setBanner(banner)
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: banner.accessibilityLabel() ?? "",
                                        .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    /// Hides the bar (only this one) and forgets a Dismiss once the host answered.
    func hideSSHNoAnswer(_ pane: Pane) {
        if pane.sshAnswerTask == nil { pane.sshNoAnswerDismissed = false }
        if pane.container.banner is SSHNoAnswerBannerView { pane.container.setBanner(nil) }
    }

    /// Ends the pane's own `ssh` (the foreground process of its terminal, checked to be `ssh` started from this pane's
    /// terminal) and connects again once it has exited.
    private func endSSHToReconnect(_ pane: Pane) {
        guard let group = pane.terminal?.foregroundProcessGroupID, group > 1,
              PaneProcessProbe.name(of: group) == "ssh" else { return NSSound.beep() }
        pane.reconnectAfterSSHExit = true
        hideSSHNoAnswer(pane)
        kill(group, SIGTERM)
    }
}
