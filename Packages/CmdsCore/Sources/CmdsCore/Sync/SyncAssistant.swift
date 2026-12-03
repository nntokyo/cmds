import Foundation

// Asking the Mac's assistant from the phone (#243 P3a; docs/internals/sync-protocol.md "Assistant"). The Mac stays the
// brain (its workspaces, planner, safety rules); the phone hears, shows and speaks. Only the text of a request is
// sent, never audio. A paired phone can already read and type into every terminal, so this adds no new power.

extension SyncFeature {
    /// Phone (`hello.features`) and Mac (`welcome.features`, Macs that have the assistant: macOS 26+): the phone sends
    /// `assistantAsk`, the Mac answers with `assistantUpdate`s. Phones without it never send it; with a Mac without
    /// it the phone shows no Ask button.
    public static let assistant = "assistant"
}

extension ClientMessage {
    /// A request for the Mac's assistant, as if said to it with its name (`SyncFeature.assistant`). One at a time per
    /// phone: a new one replaces the one before.
    public struct AssistantAsk: Codable, Equatable, Sendable {
        /// Chosen by the phone; every `assistantUpdate` for this request carries it.
        public var id: String
        /// What the user said or typed (at most `SyncAssistant.maxLength` characters).
        public var text: String
        /// Said rather than typed: the phone speaks the answer.
        public var spoken: Bool?

        public init(id: String, text: String, spoken: Bool) {
            self.id = id
            self.text = text
            self.spoken = spoken
        }
    }
}

/// Where an `assistantAsk` is (`assistantUpdate.phase`). A phase of a newer Mac decodes as nil (`AssistantUpdate.state`).
public enum SyncAssistantPhase: String, Codable, Equatable, Sendable, CaseIterable {
    /// The Mac works on it.
    case thinking
    /// The answer (`text`); the request is done.
    case answer
    /// It would type into a pane or start a session: the card waits for an OK on the Mac (`text`: what the assistant
    /// said about it). Confirming on the phone comes with P3b.
    case onMac
    /// Not handled (`reason`); the request is done.
    case refused
}

/// Why an `assistantAsk` was refused (`assistantUpdate.reason`).
public enum SyncAssistantRefusal: String, Codable, Equatable, Sendable, CaseIterable {
    /// This Mac has no assistant (macOS before 26, or not unlocked).
    case unavailable
    /// The assistant is off on the Mac.
    case off
    /// Settings › Assistant › Allow requests from iPhone is off.
    case notAllowed
    /// Empty, or longer than `SyncAssistant.maxLength`.
    case invalid
    /// No answer within `SyncAssistant.timeout`.
    case timedOut
    /// Another request (from the Mac or a phone) took its place.
    case replaced
}

extension ServerMessage {
    /// How an `assistantAsk` goes: `thinking`, then one of `answer`, `onMac` or `refused`.
    public struct AssistantUpdate: Codable, Equatable, Sendable {
        public var id: String
        /// A `SyncAssistantPhase`, as a string so a newer Mac's phase reaches an older phone.
        public var phase: String
        public var text: String?
        /// A `SyncAssistantRefusal` for `refused`, as a string for the same reason.
        public var reason: String?

        public init(id: String, phase: SyncAssistantPhase, text: String? = nil, reason: SyncAssistantRefusal? = nil) {
            self.id = id
            self.phase = phase.rawValue
            self.text = text
            self.reason = reason?.rawValue
        }

        public var state: SyncAssistantPhase? { SyncAssistantPhase(rawValue: phase) }
        public var refusal: SyncAssistantRefusal? { reason.flatMap(SyncAssistantRefusal.init(rawValue:)) }
        /// Nothing more comes for this request.
        public var isFinal: Bool { state != .thinking }
    }
}

public enum SyncAssistant {
    public static let maxLength = 1000
    /// How long the Mac waits for an answer (a web question or a detailed summary runs `claude -p`).
    public static let timeout: TimeInterval = 120

    /// The request's text, trimmed; nil when it is empty or too long.
    public static func text(of ask: ClientMessage.AssistantAsk) -> String? {
        let text = ask.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= maxLength else { return nil }
        return text
    }
}
