import AppKit
import CmdsCore

/// An SSH pane whose host stopped answering (#919, `SSHAnswerWatch`): after Return, the screen is looked at once a
/// second; unchanged for 10 s, the pane says so with Reconnect and is looked at every 5 s. Only Return starts a watch: the remote side answers
/// it with a new line or a redrawn screen, where other keys can rightly change nothing (Tab with no completion, ↑ at
/// the end of history, an input method composing text). cmds adds no ssh options and ends nothing by itself.
extension AppController {
    /// A person pressed a key in `pane`.
    func sshKeyPressed(_ pane: Pane) {
        guard let ssh = pane.ssh, ssh.connected, let terminal = pane.terminal, terminal.lastKeyWasReturn,
              pane.sshAnswer.screen == nil else { return }
        pane.sshAnswer.keyPressed(screen: Self.answerScreen(terminal), at: Date())
        guard pane.sshAnswerTask == nil else { return }
        pane.sshAnswerTask = Task { [weak self, weak pane] in
            var verdict = SSHAnswerWatch.Verdict.waiting
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(SSHAnswerWatch.lookInterval(after: verdict)))
                guard let self, let pane, let ssh = pane.ssh, ssh.connected, let terminal = pane.terminal else { break }
                verdict = pane.sshAnswer.check(screen: Self.answerScreen(terminal), at: Date())
                if verdict == .noAnswer { self.showSSHNoAnswer(pane) }
                if verdict == .answered || pane.sshAnswer.since == nil { break }
            }
            // Cancelled by a disconnect: that already cleaned up, and a new connection may have its own watch.
            guard let pane, !Task.isCancelled else { return }
            pane.sshAnswerTask = nil
            pane.sshAnswer.reset()
            self?.hideSSHNoAnswer(pane)
        }
    }

    /// The visible text, the cursor and how many rows the whole screen has (history included): what a remote answer
    /// changes, also when a new line scrolls a screen of identical lines (Return held at a prompt after `clear`).
    private static func answerScreen(_ terminal: TerminalSurface) -> String {
        let cursor = terminal.cursorPosition.map { "\($0.row),\($0.col)" } ?? "-"
        let rows = terminal.scrollbar().map { "\($0.total + $0.pruned)" } ?? "-"
        return cursor + " " + rows + "\n" + terminal.visibleText()
    }

    private func showSSHNoAnswer(_ pane: Pane) {
        // Another bar (an agent resume offer, an account switch) keeps its place; Dismiss is kept until an answer.
        guard let ssh = pane.ssh, pane.container.banner == nil, !pane.sshNoAnswerDismissed,
              !pane.reconnectAfterSSHExit else { return }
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

    /// Ends the pane's own `ssh` and connects again once it has exited. The terminal runs `login`, which runs the
    /// `ssh` cmds started in the same process group: that child, checked by name, is the one ended (by its pid).
    private func endSSHToReconnect(_ pane: Pane) {
        guard let group = pane.terminal?.foregroundProcessGroupID, group > 1,
              let ssh = Self.sshProcess(inGroup: group) else { return NSSound.beep() }
        pane.reconnectAfterSSHExit = true
        hideSSHNoAnswer(pane)
        kill(ssh, SIGTERM)
        // An ssh that does not end: a later exit of its own must show the Disconnected overlay as usual.
        Task { [weak pane] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard let pane, pane.reconnectAfterSSHExit else { return }
            pane.reconnectAfterSSHExit = false
            NSSound.beep()
        }
    }

    /// The group leader itself when it is `ssh`, else its only child named `ssh` (`login` runs it as `-ssh`).
    private static func sshProcess(inGroup group: pid_t) -> pid_t? {
        if PaneProcessProbe.name(of: group) == "ssh" { return group }
        var children = [pid_t](repeating: 0, count: 64)
        // `proc_listpids` returns bytes (unlike `proc_listchildpids`, whose unit differs between releases).
        let bytes = children.withUnsafeMutableBytes { proc_listpids(UInt32(PROC_PPID_ONLY), UInt32(group), $0.baseAddress, Int32($0.count)) }
        guard bytes > 0 else { return nil }
        let found = children.prefix(Int(bytes) / MemoryLayout<pid_t>.size).filter { $0 > 1 && PaneProcessProbe.name(of: $0) == "ssh" }
        return found.count == 1 ? found[0] : nil
    }
}
