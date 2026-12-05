import CmdsCore
import Foundation
import os

private let remoteLog = Logger(subsystem: "tokyo.n-n.cmds", category: "assistant")

/// A request from a paired iPhone (#243 P3a; `SyncServer+Assistant`, `SyncFeature.assistant`).
struct AssistantRemote: Equatable {
    /// The phone's name, shown in the HUD with what it asked.
    let device: String
    /// The machine's request number once heard; moves on with its card (`carryRemote`).
    var request: Int?
    /// The request's card was sent to the phone (#243 P3b): the phone may confirm or cancel it.
    var cardShown = false
}

/// Requests from a paired iPhone. The phone recognised the speech; this gets only the text, as if it was said with the
/// assistant's name while the listen shortcut was held (`AssistantHeard.pushed`), and the machine handles it as any
/// other request: the same planner, answers and safety rules. Differences: the Mac does not speak (the phone does) and
/// the HUD shows the request as from the phone; listening paused still takes it (as the hotkey does while paused: the
/// microphone stays off and the assistant goes back to paused afterwards). A card the request makes is sent to the
/// phone (P3b) and shown on the HUD as always: a tap on the phone (the phone's click) or Return, a click or a "yes" on
/// the Mac confirms it, whichever comes first. A card from an earlier request on the Mac is never answered from the
/// phone: the phone is told it waits on the Mac.
@available(macOS 26.0, *)
extension AssistantController {
    enum RemoteOutcome: Equatable {
        case answer(String)
        /// A card from elsewhere waits for an OK on the Mac; what the assistant said about it.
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

    /// A card was confirmed, cancelled or timed out (the machine moved to the next request number): a phone's request
    /// follows it, so what is said about it stays quiet here and goes to the phone. Called before the step is performed.
    func carryRemote(_ step: AssistantMachine.Step) {
        switch step {
        case .execute, .cancelled, .expired:
            guard let request = remote?.request, request == machine.request - 1 else { return }
            remote?.request = machine.request
        default:
            return
        }
    }

    /// The phone tapped Confirm or Cancel on its request's card, or answered it by voice (`spoken`, #243 P3c). False
    /// when that card no longer waits, or for a spoken yes to a card that needs Return or a click here (a tap is the
    /// phone's click; a spoken yes never confirms such a card, on the Mac or on the phone).
    @discardableResult
    func answerRemoteCard(confirm: Bool, spoken: Bool = false) -> Bool {
        guard let remote, remote.cardShown, remoteIsCurrent, let pending = machine.pending,
              machine.phase == .confirming || machine.phase == .speaking else { return false }
        if confirm, spoken, !pending.allReasons.isEmpty {
            remoteLog.info("spoken yes from a paired iPhone ignored: the card needs a tap")
            return false
        }
        remoteLog.info("card \(confirm ? "confirmed" : "cancelled", privacy: .public) \(spoken ? "by voice" : "", privacy: .public) on a paired iPhone")
        key(confirm ? .confirm : .cancel)
        return true
    }

    /// The card's question for the phone: without the last sentence on how to confirm it here ("Confirm by voice or
    /// press Return."), as the phone has its own buttons.
    static func phoneQuestion(_ said: String) -> String {
        let strings = AssistantStrings.localized
        var question = said.trimmingCharacters(in: .whitespacesAndNewlines)
        for hint in [strings(.sayYesOrPressReturn), strings(.pressReturnToConfirm)] where question.hasSuffix(hint) {
            question = String(question.dropLast(hint.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return question
    }

    /// Handles a phone's request and waits for its outcome (at most `timeout` for the answer, again after a card is
    /// answered). `card` is called once when the request makes a card, with what the assistant said about it.
    func handleRemote(_ text: String, from device: String, timeout: TimeInterval = SyncAssistant.timeout,
                      card: (AssistantAction, String) -> Void = { _, _ in }) async -> RemoteOutcome {
        guard isOn else { return .refused(.off) }
        guard settings.assistantFromPhone else { return .refused(.notAllowed) }
        // A card from elsewhere waits: a "yes" typed on the phone must not confirm what the phone was not shown.
        if machine.pending != nil { return .onMac(machine.answer ?? "") }
        remote = AssistantRemote(device: device, request: nil)
        let before = machine.request
        machine.hotkey(now: Date())
        if machine.request != before { interrupt() }
        let started = machine.request
        hear(text, heard: AssistantHeard(pushed: true))
        var request = machine.request
        guard request != started else {
            remote = nil
            refresh()
            return .refused(.invalid)
        }
        remote?.request = request
        remoteLog.info("request from a paired iPhone (text not logged)")
        var deadline = Date().addingTimeInterval(timeout)
        var cardSent = false
        while Date() < deadline {
            if Task.isCancelled {
                // The phone went away or asked again: what follows of this request is the Mac's own again.
                if remote?.request == request { remote = nil }
                return .refused(.replaced)
            }
            if machine.request != request {
                // The card was answered (here or on the phone): its outcome is the answer.
                guard cardSent, remote?.request == machine.request else { return .refused(.replaced) }
                request = machine.request
                cardSent = false
                remote?.cardShown = false
                deadline = Date().addingTimeInterval(timeout)
                continue
            }
            if let pending = machine.pending, machine.phase == .confirming || machine.phase == .speaking {
                if !cardSent {
                    cardSent = true
                    remote?.cardShown = true
                    card(pending, Self.phoneQuestion(machine.answer ?? ""))
                }
                // The card waits as long as the machine lets it (`AssistantMachine.confirmationTimeout`).
                deadline = Date().addingTimeInterval(timeout)
            } else if machine.phase != .thinking, let answer = machine.answer {
                return .answer(answer)
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return .refused(.timedOut)
    }
}
