import AppKit
import CmdsCore
import os

private let assistantLog = Logger(subsystem: "tokyo.n-n.cmds", category: "assistant")

/// Listening (#243): what was heard, the listen shortcut and the confirmation keys, turned into the machine's
/// steps and carried out.
@available(macOS 26.0, *)
extension AssistantController {
    /// A finished utterance from the microphone (or `debug.assistant`). Not addressed: dropped here, unstored.
    /// Said by name while the assistant speaks or works (barge-in), it stops that first; the HUD shows the new
    /// transcript at once.
    /// `speechEnd`: the last loud audio before this transcript (from the microphone; #248).
    /// `heard`: a loud room, the recogniser's confidence, push to talk (#270).
    func hear(_ text: String, speechEnd: Date? = nil, heard how: AssistantHeard = AssistantHeard()) {
        // Held for dictation (#607): typed into the pane, never a request.
        if how.pushed, dictation != nil, !listener.isHeld {
            dictated(text)
            return
        }
        let heard = Date()
        let request = machine.request
        let step = machine.hear(text, names: names, now: heard, heard: how)
        if machine.request != request { interrupt() }
        if case .handle = step { beginTimeline(at: heard, speechEnd: speechEnd) }
        perform(step)
    }

    /// The listen shortcut. In push to talk (#270) it is held while the user speaks: the microphone is heard from now
    /// until it comes up (`hotkeyReleased`).
    func hotkey() {
        guard isOn else { return }
        if listening == .pushToTalk {
            // Not while a dictation is held or finishing (#607): the two would be joined into one.
            guard !listener.isHeld, dictation == nil else { return }
            listener.push(true)
        }
        let request = machine.request
        machine.hotkey(now: Date())
        if machine.request != request { interrupt() }
        if machine.phase == .listening, !listener.isRunning, usesMicrophone {
            temporaryMicrophone = true
            startMicrophone()
        }
        refresh()
    }

    /// Return / Esc (while the card shows) and the card's buttons.
    func key(_ key: AssistantMachine.Key) {
        let request = machine.request
        let step = machine.key(key, now: Date())
        if machine.request != request { interrupt() }
        perform(step)
    }

    /// Stops what the assistant was saying or working out (a new request, barge-in): the voice, and the task with its
    /// `claude` process (cancelled: `AssistantBrain` terminates it). A late answer is dropped by its request number.
    func interrupt() {
        speech += 1
        streaming = nil
        voice.stop()
        work?.cancel()
        work = nil
        claudeWorkingFor = nil
    }

    /// The listen shortcut came up: in push to talk the utterance ends now (#270).
    func hotkeyReleased() {
        guard listener.isHeld else { return }
        listener.push(false)
    }

    func globalKeyReleased(_ key: AssistantHotkeys.Key) {
        if key == .listen { hotkeyReleased() }
        if key == .dictate { dictationKey(down: false) }
    }

    func globalKey(_ key: AssistantHotkeys.Key) {
        switch key {
        case .listen: hotkey()
        case .dictate: dictationKey(down: true)
        case .confirm, .enter, .cancel:
            if let shown = pendingShownAt, Date().timeIntervalSince(shown) < AssistantTuning.confirmArmDelay { return }
            self.key(key == .cancel ? .cancel : .confirm)
        }
    }

    func perform(_ step: AssistantMachine.Step) {
        if step != .ignore { lastStep = step }
        carryRemote(step)
        switch step {
        case .ignore:
            return
        case .wake:
            refresh()
        case .handle(var intent):
            // The answer to "Which one?": the request asked back about, aimed at the workspace named. The rest of its
            // utterance still follows; any other new request drops it.
            if let previous = askedBack, case .question(let answer) = intent, let retargeted = previous.retargeted(answer) {
                intent = retargeted
            } else {
                queued = []
                createdForQueue = []
            }
            askedBack = nil
            assistantLog.info("assistant command: \(String(describing: intent).prefix(24), privacy: .private)")
            refresh()
            handle(intent)
        case .execute(let action):
            run(action)
        case .cancelled:
            // No to one card of an utterance with several requests skips only that one: it says what it left out, then
            // goes on with the rest (`say` continues the queue once that has been said).
            let strings = AssistantStrings.localized
            if !queued.isEmpty, let action = machine.cancelledAction {
                say(strings(AssistantPlanner.skipped(action)))
            } else {
                say(strings(.cancelled))
            }
        case .needsKey:
            needsKey = true
            speakOnly(AssistantStrings.localized(.voiceNotEnough))
        case .expired:
            queued = []
            say(AssistantStrings.localized(.expired))
        }
    }
}

// MARK: Typed requests

@available(macOS 26.0, *)
extension AssistantController {
    /// Why a typed request (Shortcuts, Siri: #282) could not be handed over.
    enum TypedRequestRefusal: Error {
        case off, paused
    }

    /// A request typed in Shortcuts or said to Siri (#282): taken as if said with its name (as with the shortcut
    /// held), so it is answered, spoken and shown as always and anything that acts still waits on the card. Returns
    /// what the assistant answered (or asks on its card) within `timeout`, nil when it had nothing to say by then.
    func handleTyped(_ text: String, timeout: TimeInterval = AssistantTuning.typedRequestTimeout) async throws -> String? {
        guard isOn else { throw TypedRequestRefusal.off }
        guard !isPaused else { throw TypedRequestRefusal.paused }
        let before = machine.request
        hear(text, heard: AssistantHeard(pushed: true))
        let request = machine.request
        guard request != before else { return nil }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, machine.request == request {
            if machine.phase != .thinking, let answer = machine.answer { return answer }
            try await Task.sleep(for: .milliseconds(200))
        }
        return nil
    }
}
