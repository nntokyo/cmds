import AppKit
import CmdsCore

/// From a map to work (#852 phase 4, docs/internals/maps-detail.md): a preview's map label that names a pane by tag
/// asks before its text is kept for that pane. Nothing is typed by the click itself: Send keeps the instruction through
/// the team board with no sender, so every queue rule applies (typed into Claude Code or Codex only when it is free,
/// never over a question or typed text).
extension AppController {
    /// Shows the confirmation sheet for `action`, read from the map in the file at `path`.
    func confirmMapAction(_ action: MapAction, file path: String) {
        let window = self.window
        // One question at a time: a second click while a sheet is open would stack another (and could send twice).
        if window?.attachedSheet != nil { return NSSound.beep() }
        let fileName = (path as NSString).lastPathComponent
        guard case .pane(let paneID) = resolveScheduleTarget(.tag(action.tag)), let pane = pane(id: paneID),
              AppController.isScheduleTarget(pane) else {
            return showMapActionProblem(String(localized: "No open terminal pane has the tag \(action.tag).",
                                               comment: "Map action sheet (#852): the label names a tag no pane has"),
                                        in: window)
        }
        // What runs in front now; the agent's last report only when that cannot be read (a report left by an agent that
        // has exited must not make a shell look like Claude Code).
        let agent: AgentKind?
        if let group = pane.terminal?.foregroundProcessGroupID {
            agent = PaneProcessProbe.agentKind(of: group)
        } else {
            agent = pane.agentUsage?.agent
        }
        // A title cannot add lines to the sheet.
        let workspace = String(String.UnicodeScalarView((workspace(id: pane.workspaceID)?.displayTitle ?? "").unicodeScalars.map {
            CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) ? " " : $0
        }))
        guard let agent, PaneQueueTiming.typesInto(agent) else {
            return showMapActionProblem(String(localized: "Pane \(pane.id) in “\(workspace)” does not run Claude Code or Codex now. A map can send only to those.",
                                               comment: "Map action sheet (#852): the named pane runs no agent the queue types into"),
                                        in: window)
        }
        let alert = NSAlert()
        alert.messageText = String(localized: "Send this to pane \(pane.id)?", comment: "Map action sheet (#852): title")
        let source = String(localized: "From the map in \(fileName), line \(action.line). The text is that file’s own.",
                            comment: "Map action sheet (#852): where the instruction comes from")
        let target = String(localized: "To: pane \(pane.id) (\(action.tag)) in “\(workspace)”, \(agent.displayName). It waits until the agent is free.",
                            comment: "Map action sheet (#852): the pane it goes to, resolved from the tag now")
        // The whole text (`MapAction.maxText` at most): what is sent is exactly what is shown.
        alert.informativeText = source + "\n" + target + "\n\n" + action.text
        // Cancel is the default button: Return never sends.
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.addButton(withTitle: String(localized: "Send", comment: "Map action sheet (#852): keep the instruction for the pane"))
        let send: () -> Void = { [weak self] in
            guard let self else { return }
            do {
                // The pane the user saw, not the tag again: a tag that moved meanwhile must not change the target.
                let (_, position) = try self.teamBoard.send(text: action.text, paneID: pane.id, workspaceTitle: nil, from: nil,
                                                            checkMinutes: nil)
                let done = NSAlert()
                done.messageText = String(localized: "Kept for pane \(pane.id)", comment: "Map action sheet (#852): the instruction was queued")
                done.informativeText = String(localized: "It is number \(position) in the pane’s queue. See it with cmds team orders.",
                                              comment: "Map action sheet (#852): where the queued instruction is")
                if let window = self.window { done.beginSheetModal(for: window) } else { done.runModal() }
            } catch {
                self.showMapActionProblem((error as? RPCError)?.message ?? error.localizedDescription, in: self.window)
            }
        }
        if let window {
            alert.beginSheetModal(for: window) { response in
                if response == .alertSecondButtonReturn { MainActor.assumeIsolated { send() } }
            }
        } else if alert.runModal() == .alertSecondButtonReturn {
            send()
        }
    }

    private func showMapActionProblem(_ text: String, in window: NSWindow?) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Not sent", comment: "Map action sheet (#852): nothing was kept")
        alert.informativeText = text
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }
}
