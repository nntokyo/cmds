import CmdsCore
import Foundation

/// The demo Mac's assistant (`-mock`, #243 P3a): a status answer, a card that waits on the Mac for "start …", and
/// `-mockAssistantOff` refuses as a Mac with the assistant off does.
enum MockAssistant {
    static func answer(_ ask: ClientMessage.AssistantAsk) -> ServerMessage.AssistantUpdate {
        if UserDefaults.standard.bool(forKey: "mockAssistantOff") {
            return .init(id: ask.id, phase: .refused, reason: .off)
        }
        let text = ask.text.lowercased()
        if text.hasPrefix("start") || text.contains("始め") {
            return .init(id: ask.id, phase: .onMac, text: String(localized: "Start Claude in api?"))
        }
        return .init(id: ask.id, phase: .answer,
                     text: String(localized: "Two agents are working. web is waiting for your answer."))
    }
}
