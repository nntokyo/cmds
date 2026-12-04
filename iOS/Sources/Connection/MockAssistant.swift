import CmdsCore
import Foundation

/// The demo Mac's assistant (`-mock`, #243 P3a/P3b): a status answer; "start …" makes a card (Confirm starts it,
/// Cancel drops it), "delete …" a card that would need a click on the Mac; `-mockAssistantOff` refuses as a Mac with
/// the assistant off does.
enum MockAssistant {
    static func answer(_ ask: ClientMessage.AssistantAsk) -> ServerMessage.AssistantUpdate {
        if UserDefaults.standard.bool(forKey: "mockAssistantOff") {
            return .init(id: ask.id, phase: .refused, reason: .off)
        }
        let text = ask.text.lowercased()
        if text.hasPrefix("start") || text.contains("始め") {
            return .init(id: ask.id, phase: .card, text: String(localized: "Start Claude in api?"),
                         card: .init(items: [.init(kind: "start", workspace: "api", pane: nil, text: "claude", label: nil)], reasons: []))
        }
        if text.hasPrefix("delete") || text.contains("消して") {
            return .init(id: ask.id, phase: .card, text: String(localized: "Send this to web?"),
                         card: .init(items: [.init(kind: "reply", workspace: "web", pane: "zsh", text: "rm -rf dist", label: nil)],
                                     reasons: ["destructive"]))
        }
        return .init(id: ask.id, phase: .answer,
                     text: String(localized: "Two agents are working. web is waiting for your answer."))
    }

    static func answer(_ card: ClientMessage.AssistantCard) -> ServerMessage.AssistantUpdate {
        .init(id: card.id, phase: .answer, text: card.confirm ? String(localized: "Done.") : String(localized: "Cancelled."))
    }
}
