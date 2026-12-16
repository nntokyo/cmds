import Foundation
import CmdsCore

/// A pane's conversation through Claude Code's copies of it (#858, docs/internals/account-switch-detail.md §5).
///
/// Resumed under another login, Claude Code may ask the account question and continue in a new session (a copy).
/// cmds keeps the ids of the conversation it resumed in a pane (`Pane.sessionLineage`): a switch's resuming phase ends
/// on the copy, and the continue run made for the pane types into it, instead of taking it for another session.
extension AppController {
    /// cmds typed a resume of `session` into the pane: the lineage starts there (or goes on, when it is one of it).
    func startLineage(_ pane: Pane, session: AgentSession, now: Date) {
        guard session.agent == .claude, session.host == nil else { return clearLineage(pane) }
        if !pane.sessionLineage.contains(session.sessionID) { pane.sessionLineage = [session.sessionID] }
        pane.lineageCheck = nil
        pane.lineageAwaitsReport = true
        pane.lineageWatchUntil = now.addingTimeInterval(SessionLineage.questionGrace)
    }

    func clearLineage(_ pane: Pane) {
        guard !pane.sessionLineage.isEmpty || pane.lineageCheck != nil else { return }
        pane.sessionLineage = []
        pane.lineageCheck = nil
        pane.lineageAwaitsReport = false
        pane.lineageWatchUntil = nil
        scheduleSave()
    }

    /// The pane reports a session id it did not report before (`rememberAgentSession`).
    func followLineage(_ pane: Pane, reported session: AgentSession, now: Date) {
        guard !pane.sessionLineage.isEmpty else { return }
        let id = session.sessionID
        let first = pane.lineageAwaitsReport
        pane.lineageAwaitsReport = false
        if pane.sessionLineage.contains(id) {
            if pane.lineageCheck != nil, pane.lineageCheck != id { pane.lineageCheck = nil }
            return endResumingIfBack(pane, sessionID: id)
        }
        guard session.agent == .claude, session.host == nil,
              first || pane.accountSwitch?.isResuming == true || (pane.lineageWatchUntil ?? .distantPast) > now else {
            return clearLineage(pane)
        }
        pane.lineageCheck = id
        let configDir = session.configDir
        Task { @MainActor [weak self, weak pane] in
            var sources: Set<String>?
            for (attempt, delay) in ([0] + SessionLineage.retryDelays).enumerated() {
                if attempt > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
                guard let pane, pane.lineageCheck == id else { return }
                let lineage = pane.sessionLineage
                sources = await Task.detached(priority: .utility) {
                    ClaudeTurnState.transcriptPath(sessionID: id, configDir: configDir)
                        .flatMap { ClaudeSessionCopy.sourceIDs(path: $0) }
                }.value
                // A file still being written may not show the records of the original yet.
                if let sources, SessionLineage.continues(lineage, sourceIDs: sources) { break }
            }
            guard let self, let pane, pane.lineageCheck == id else { return }
            pane.lineageCheck = nil
            if let sources, SessionLineage.continues(pane.sessionLineage, sourceIDs: sources) {
                pane.sessionLineage = SessionLineage.appending(id, to: pane.sessionLineage)
                self.scheduleSave()
                self.endResumingIfBack(pane, sessionID: id)
            } else if pane.accountSwitch?.isResuming == true {
                // Most likely the copy, not read in time (written late, or a first record past the read limit): the
                // lineage is kept; the switch ends once Claude Code has run quietly a while (`watchResuming`).
                return
            } else {
                self.clearLineage(pane)
            }
        }
    }

    /// cmds did not type the resume after all (no command, or an agent already runs on the pane's terminal): a
    /// switch resuming there is offered again, or over when another agent runs.
    func resumeNotTyped(_ pane: Pane, agentRunning: Bool) {
        guard var change = pane.accountSwitch, change.isResuming else { return }
        if agentRunning {
            pane.accountSwitch = nil
        } else {
            change.phase = .offered(problem: .resumeDidNotComeBack)
            pane.accountSwitch = change
        }
        updateResumeBanner(pane)
        scheduleSave()
    }

    /// A switch resuming in `pane` is done once the pane reports the resumed session or a copy of it, and the account
    /// question is not on its screen (else the switch tick ends it once the question is gone).
    func endResumingIfBack(_ pane: Pane, sessionID: String) {
        guard let change = pane.accountSwitch, change.isResuming,
              sessionID == change.session?.sessionID || pane.sessionLineage.contains(sessionID),
              pane.terminal.map({ !ClaudeSessionOwner.accountQuestionShown(screen: $0.visibleText()) }) ?? true
        else { return }
        pane.accountSwitch = nil
        updateResumeBanner(pane)
        scheduleSave()
    }
}
