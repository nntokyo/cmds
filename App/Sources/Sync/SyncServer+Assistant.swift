import CmdsCore
import Foundation
import os

/// `assistantAsk` (#243 P3a, `SyncFeature.assistant`): a paired phone's request for the assistant, answered with
/// `assistantUpdate`s (thinking, then answer / onMac / refused). Only the text arrives; it is never logged.
extension SyncServer {
    /// `welcome.features` on a Mac that has the assistant (macOS 26+, unlocked); whether it is on is told per request.
    static var assistantFeatures: [String] {
        if #available(macOS 26.0, *), AssistantController.shared?.isUnlocked == true { return [SyncFeature.assistant] }
        return []
    }

    func askAssistant(_ ask: ClientMessage.AssistantAsk, from client: Client) {
        func update(_ phase: SyncAssistantPhase, text: String? = nil, reason: SyncAssistantRefusal? = nil) {
            send(.assistantUpdate(.init(id: ask.id, phase: phase, text: text, reason: reason)), to: client)
        }
        guard let text = SyncAssistant.text(of: ask) else { return update(.refused, reason: .invalid) }
        guard #available(macOS 26.0, *), let assistant = AssistantController.shared, assistant.isUnlocked else {
            return update(.refused, reason: .unavailable)
        }
        client.assistantTask?.cancel()
        update(.thinking)
        let device = client.deviceName
        client.assistantTask = Task { @MainActor in
            let outcome = await assistant.handleRemote(text, from: device)
            guard !Task.isCancelled else { return }
            client.assistantTask = nil
            switch outcome {
            case .answer(let answer): update(.answer, text: answer)
            case .onMac(let said): update(.onMac, text: said)
            case .refused(let reason): update(.refused, reason: reason)
            }
        }
    }
}
