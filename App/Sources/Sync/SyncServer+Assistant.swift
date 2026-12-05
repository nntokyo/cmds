import CmdsCore
import Foundation
import os

/// `assistantAsk` (#243 P3a, `SyncFeature.assistant`): a paired phone's request for the assistant, answered with
/// `assistantUpdate`s (thinking, then answer / onMac / refused, or a card and then the answer). Only the text arrives;
/// it is never logged. `assistantCard` (P3b): the phone's Confirm or Cancel on that card.
extension SyncServer {
    /// `welcome.features` on a Mac that has the assistant (macOS 26+, unlocked); whether it is on is told per request.
    static var assistantFeatures: [String] {
        if #available(macOS 26.0, *), AssistantController.shared?.isUnlocked == true { return [SyncFeature.assistant] }
        return []
    }

    func askAssistant(_ ask: ClientMessage.AssistantAsk, from client: Client) {
        func update(_ phase: SyncAssistantPhase, text: String? = nil, reason: SyncAssistantRefusal? = nil,
                    card: SyncAssistantCard? = nil) {
            send(.assistantUpdate(.init(id: ask.id, phase: phase, text: text, reason: reason, card: card)), to: client)
        }
        guard let text = SyncAssistant.text(of: ask) else { return update(.refused, reason: .invalid) }
        guard #available(macOS 26.0, *), let assistant = AssistantController.shared, assistant.isUnlocked else {
            return update(.refused, reason: .unavailable)
        }
        client.assistantTask?.cancel()
        client.assistantAskID = ask.id
        update(.thinking)
        let device = client.deviceName
        client.assistantTask = Task { @MainActor in
            let outcome = await assistant.handleRemote(text, from: device) { action, said in
                guard !Task.isCancelled else { return }
                update(.card, text: said, card: SyncAssistantCard(action))
            }
            guard !Task.isCancelled else { return }
            client.assistantTask = nil
            client.assistantAskID = nil
            switch outcome {
            case .answer(let answer): update(.answer, text: answer)
            case .onMac(let said): update(.onMac, text: said)
            case .refused(let reason): update(.refused, reason: reason)
            }
        }
    }

    func answerAssistantCard(_ answer: ClientMessage.AssistantCard, from client: Client) {
        guard client.assistantAskID == answer.id, client.assistantTask != nil,
              #available(macOS 26.0, *), let assistant = AssistantController.shared else { return }
        // The request's update follows from `handleRemote` (the answer after it ran or was cancelled).
        assistant.answerRemoteCard(confirm: answer.confirm, spoken: answer.spoken == true)
    }
}
