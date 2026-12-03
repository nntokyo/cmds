import CmdsCore
import Foundation
import os

private let remoteLog = Logger(subsystem: "tokyo.n-n.cmds", category: "assistant")

/// A request from a paired iPhone (#243 P3a; `SyncServer+Assistant`, `SyncFeature.assistant`).
struct AssistantRemote: Equatable {
    /// The phone's name, shown in the HUD with what it asked.
    let device: String
    /// The machine's request number once heard.
    var request: Int?
}

/// Requests from a paired iPhone. The phone recognised the speech; this gets only the text, as if it was said with the
/// assistant's name while the listen shortcut was held (`AssistantHeard.pushed`), and the machine handles it as any
/// other request: the same planner, answers and safety rules. Differences: the Mac does not speak the answer (the phone
/// does) and the HUD shows it as from the phone; listening paused still takes it (as the hotkey does while paused: the
/// microphone stays off and the assistant goes back to paused afterwards); a card waiting for an OK is never answered
/// from the phone (confirming on the phone is P3b), so the phone is told the card waits on the Mac.
@available(macOS 26.0, *)
extension AssistantController {
    enum RemoteOutcome: Equatable {
        case answer(String)
        /// A card waits for an OK on the Mac; what the assistant said about it.
        case onMac(String)
        case refused(SyncAssistantRefusal)
    }

    /// The current request came from a phone: nothing is spoken here.
    var remoteIsCurrent: Bool {
        guard let remote else { return false }
        return remote.request == nil || remote.request == machine.request
    }

    /// What the HUD shows as heard for a phone's request: "iPhone: status?".
    var remoteTranscript: String? {
        guard let remote, remoteIsCurrent, let transcript = machine.transcript else { return nil }
        return String(localized: "\(remote.device): \(transcript)", comment: "Assistant HUD: what a paired iPhone asked (device name: request)")
    }

    /// Handles a phone's request and waits for its outcome (at most `timeout`).
    func handleRemote(_ text: String, from device: String, timeout: TimeInterval = SyncAssistant.timeout) async -> RemoteOutcome {
        guard isOn else { return .refused(.off) }
        guard settings.assistantFromPhone else { return .refused(.notAllowed) }
        // A card waits: a "yes" typed on the phone must not confirm what the phone does not show.
        if machine.pending != nil { return .onMac(machine.answer ?? "") }
        remote = AssistantRemote(device: device, request: nil)
        let before = machine.request
        machine.hotkey(now: Date())
        if machine.request != before { interrupt() }
        let started = machine.request
        hear(text, heard: AssistantHeard(pushed: true))
        let request = machine.request
        guard request != started else {
            remote = nil
            refresh()
            return .refused(.invalid)
        }
        remote?.request = request
        remoteLog.info("request from a paired iPhone (text not logged)")
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            guard machine.request == request else { return .refused(.replaced) }
            if machine.pending != nil, machine.phase == .confirming || machine.phase == .speaking {
                return .onMac(machine.answer ?? "")
            }
            if machine.phase != .thinking, let answer = machine.answer { return .answer(answer) }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return .refused(.timedOut)
    }
}
