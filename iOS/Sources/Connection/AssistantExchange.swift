import CmdsCore
import Foundation

/// One request to the Mac's assistant and how it went (#243 P3a, cards P3b; `CompanionClient.askAssistant`).
struct AssistantExchange: Equatable, Identifiable {
    enum State: Equatable {
        case thinking
        case answer(String)
        /// It would type into a pane or start a session: the card, and what the assistant said about it. Confirm or
        /// Cancel here (`CompanionClient.answerAssistantCard`) or on the Mac; the answer follows.
        case card(SyncAssistantCard, String)
        /// A card made on the Mac waits there (what the assistant said); this request was not heard.
        case onMac(String)
        case refused(SyncAssistantRefusal?)
        /// The phone lost the Mac before the answer came.
        case notConnected
    }

    let id: String
    let question: String
    let spoken: Bool
    private(set) var state: State = .thinking
    /// Confirm or Cancel was tapped on the card: the buttons wait for the Mac's answer.
    var cardAnswered = false

    init(id: String = UUID().uuidString, question: String, spoken: Bool) {
        self.id = id
        self.question = question
        self.spoken = spoken
    }

    var isDone: Bool {
        switch state {
        case .thinking, .card: return false
        default: return true
        }
    }

    var card: SyncAssistantCard? {
        if case .card(let card, _) = state { return card }
        return nil
    }

    mutating func receive(_ update: ServerMessage.AssistantUpdate) {
        switch update.state {
        case .thinking: state = .thinking
        case .answer: state = .answer(update.text ?? "")
        case .card:
            if let card = update.card { state = .card(card, update.text ?? "") } else { state = .refused(nil) }
        case .onMac: state = .onMac(update.text ?? "")
        case .refused, nil: state = .refused(update.refusal)
        }
    }

    mutating func fail(_ state: State) { self.state = state }

    /// What is shown (and read out) for the outcome.
    var text: String? {
        switch state {
        case .thinking: return nil
        case .answer(let text): return text
        case .card(_, let said): return said.isEmpty ? nil : said
        case .onMac(let said):
            let note = String(localized: "It waits for your OK on the Mac.")
            return said.isEmpty ? note : said + "\n" + note
        case .refused(let reason): return Self.text(of: reason)
        case .notConnected: return String(localized: "Not connected to the Mac.")
        }
    }

    static func text(of reason: SyncAssistantRefusal?) -> String {
        switch reason {
        case .unavailable: return String(localized: "This Mac has no assistant (it needs macOS 26 or later).")
        case .off: return String(localized: "The assistant is off on the Mac. Turn it on in the cmds menu bar.")
        case .notAllowed: return String(localized: "The Mac does not take requests from iPhone (Settings › Assistant).")
        case .invalid: return String(localized: "The Mac could not take that request.")
        case .timedOut: return String(localized: "The Mac did not answer in time.")
        case .replaced: return String(localized: "Another request came first.")
        case nil: return String(localized: "The Mac did not handle the request.")
        }
    }
}
