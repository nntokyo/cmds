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
            guard let number = dictation?.number, listener.isHeld else { return }
            listener.push(false)
            // What was said arrives within moments, or the dictation is dropped (nothing said, the microphone not
            // started in time): never left waiting to swallow the next utterance.
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(AssistantListening.dictationDeliveryDeadline))
                guard let self, self.dictation?.number == number else { return }
                self.endDictation()
            }
            return
        }
        // Not while another utterance is held or finishing (the listen key's): the two would be joined.
        guard dictation == nil, !listener.hasHeld else { return }
        guard !controller.operationsShown else {
            speakOnly(String(localized: "Nothing to type into: switch to Development first.", comment: "assistant: the dictation shortcut was pressed while the operations view lies over the panes (#1488)"), muted: true)
            return
        }
        guard let pane = controller.focusedPane, pane.terminal != nil else {
            speakOnly(String(localized: "Nothing to type into: select a terminal pane first.", comment: "assistant: the dictation shortcut was pressed without a focused terminal pane (#607)"), muted: true)
            return
        }
        // The microphone may be off (paused, text-only): on for this dictation only.
        let start = !listener.isRunning && usesMicrophone
        dictationNumber += 1
        let number = dictationNumber
        dictation = (pane.id, start, number)
        if start { startMicrophone() }
        listener.push(true)
        assistantLog.info("assistant dictation started")
        // A lost key-up must not record on and on.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(AssistantListening.dictationMaxHold))
            guard let self, self.dictation?.number == number, self.listener.isHeld else { return }
            self.dictationKey(down: false)
        }
    }

    /// The dictation is over (typed, or dropped): its state and the microphone started for it.
    func endDictation() {
        guard let started = dictation?.startedMicrophone else { return }
        dictation = nil
        listener.discardHeld()
        if started, machine.phase == .paused { listener.stop() }
    }

    /// What was said while the dictation shortcut was held: cleaned and pasted, without Return.
    func dictated(_ text: String) {
        guard let paneID = dictation?.paneID else { return }
        endDictation()
        let clean = AssistantDictation.clean(text)
        guard !clean.isEmpty else { return }
        let previous = lastDictation.flatMap { $0.paneID == paneID && Date().timeIntervalSince($0.at) < 60 ? $0.text : nil }
        let pasted = AssistantDictation.joined(clean, after: previous)
        guard let pane = controller.pane(id: paneID), pane.terminal != nil, (try? controller.sendText(paneID: paneID, text: pasted)) != nil else {
            speakOnly(String(localized: "The pane for the dictation is gone.", comment: "assistant: the pane focused when dictation started was closed (#607)"), muted: true)
            return
        }
        pane.terminal?.noteHumanInput() // the person's own words (#919)
        lastDictation = (paneID, clean, Date())
        let title = controller.workspace(id: pane.workspaceID)?.displayTitle ?? ""
        assistantLog.info("assistant dictation typed \(clean.count, privacy: .public) characters")
        // The HUD shows the start of it only (a shared screen, the echo memory): the pane has all of it.
        speakOnly(String(localized: "Typed into \(title) (press Return to send): \(AssistantReport.clip(clean))", comment: "assistant: dictation pasted into a pane without Return (#607); workspace name, the text"), muted: true)
    }
}
