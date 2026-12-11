import AppKit
import CmdsCore
import os

private let assistantLog = Logger(subsystem: "tokyo.n-n.cmds", category: "assistant")

/// Dictation (#607): hold the dictation shortcut, speak, let go: what was said is pasted into the terminal pane that
/// was focused when the key went down, without Return, for the user to check and send. It uses push to talk's
/// recognition (one utterance for the whole hold, in any listening mode) and never goes to the assistant as a request.
/// The text is not logged.
@available(macOS 26.0, *)
extension AssistantController {
    /// The dictation shortcut went down or up.
    func dictationKey(down: Bool) {
        guard isOn else { return }
        guard down else {
            if dictation != nil { listener.push(false) }
            return
        }
        guard !listener.isHeld else { return }
        guard let pane = controller.focusedPane, pane.terminal != nil else {
            speakOnly(String(localized: "Nothing to type into: select a terminal pane first.", comment: "assistant: the dictation shortcut was pressed without a focused terminal pane (#607)"), muted: true)
            return
        }
        // The microphone may be off (paused, text-only): on for this dictation only.
        let start = !listener.isRunning && usesMicrophone
        dictation = (pane.id, start)
        if start { startMicrophone() }
        listener.push(true)
        assistantLog.info("assistant dictation started")
    }

    /// What was said while the dictation shortcut was held: cleaned and pasted, without Return.
    func dictated(_ text: String) {
        guard let (paneID, startedMicrophone) = dictation else { return }
        dictation = nil
        if startedMicrophone, machine.phase == .paused { listener.stop() }
        let clean = AssistantDictation.clean(text)
        guard !clean.isEmpty else { return }
        guard let pane = controller.pane(id: paneID), pane.terminal != nil, (try? controller.sendText(paneID: paneID, text: clean)) != nil else {
            speakOnly(String(localized: "The pane for the dictation is gone.", comment: "assistant: the pane focused when dictation started was closed (#607)"), muted: true)
            return
        }
        let title = controller.workspace(id: pane.workspaceID)?.displayTitle ?? ""
        assistantLog.info("assistant dictation typed \(clean.count, privacy: .public) characters")
        speakOnly(String(localized: "Typed into \(title) (press Return to send): \(clean)", comment: "assistant: dictation pasted into a pane without Return (#607); workspace name, the text"), muted: true)
    }
}
