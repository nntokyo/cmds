import Foundation

// Asking the Mac's assistant from the phone (#243 P3a, cards P3b; docs/internals/sync-protocol.md "Assistant"). The Mac stays the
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

    /// The answer to the card of an `assistantAsk` (`assistantUpdate` phase `card`, #243 P3b): a tap on Confirm or
    /// Cancel. A tap is the phone's click, so it also confirms cards that need Return or a click on the Mac. Ignored
    /// unless that request's card still waits (the Mac's Return, a "yes" there or the time limit may have come first).
    /// A spoken answer on the phone (#243 P3c, `spoken`) confirms only a card a spoken yes may confirm
    /// (`SyncAssistantCard.allowsSpokenYes`); the Mac ignores a spoken confirmation of any other card.
    public struct AssistantCard: Codable, Equatable, Sendable {
        /// The `assistantAsk` whose card it answers.
        public var id: String
        public var confirm: Bool
        /// Said ("yes" / 「はい」) rather than tapped. Absent from older phones: a tap.
        public var spoken: Bool?

        public init(id: String, confirm: Bool, spoken: Bool? = nil) {
            self.id = id
            self.confirm = confirm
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
    /// The request made a card (`card`; `text`: what the assistant said about it): it waits for `assistantCard` from
    /// the phone or an OK on the Mac, whichever comes first. Not final: the request ends with an `answer` (what the
    /// assistant said after doing it, or that it was cancelled or timed out).
    case card
    /// A card the phone did not make (an earlier request on the Mac) waits for an OK there (`text`: what the
    /// assistant said about it); this request was not heard.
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

/// What a card would do, as the Mac's HUD shows it (`assistantUpdate.card`, #243 P3b): exactly what would be typed, and
/// where.
public struct SyncAssistantCard: Codable, Equatable, Sendable {
    public struct Item: Codable, Equatable, Sendable {
        /// `reply` (the text and Return), `choose` (an option's number) or `start` (a new workspace running the
        /// command), as a string so a newer Mac's kind reaches an older phone.
        public var kind: String
        /// The workspace's title (`start`: the folder's name).
        public var workspace: String
        /// The pane's title (none for `start`).
        public var pane: String?
        /// Exactly what is typed: the reply, the option's digit, the command line.
        public var text: String
        /// The option's label, for `choose`.
        public var label: String?

        public init(kind: String, workspace: String, pane: String?, text: String, label: String?) {
            self.kind = kind
            self.workspace = workspace
            self.pane = pane
            self.text = text
            self.label = label
        }
    }

    /// One or more (several sessions on one card: all run, or none).
    public var items: [Item]
    /// Why a spoken yes is not enough (`AssistantSafety.Reason` raw values: destructive, publish, deploy,
    /// permissions, sshPane); empty: a "yes" on the Mac would do too.
    public var reasons: [String]

    public init(items: [Item], reasons: [String]) {
        self.items = items
        self.reasons = reasons
    }

    public init(_ action: AssistantAction) {
        items = action.all.map { action in
            let kind: String
            switch action.kind {
            case .reply: kind = "reply"
            case .choose: kind = "choose"
            case .startAgent: kind = "start"
            }
            return Item(kind: kind, workspace: action.workspaceTitle, pane: action.paneTitle, text: action.text, label: action.label)
        }
        reasons = action.allReasons.map(\.rawValue)
    }

    /// Whether a spoken yes may confirm it (#243 P3c): only when nothing on it needs Return or a click on the Mac.
    public var allowsSpokenYes: Bool { reasons.isEmpty }

    /// What a spoken answer to the card means (`heard`: what the phone recognised after reading the card out): true
    /// for yes (also for a card that needs a tap: the caller checks `allowsSpokenYes`), false for no / cancel, nil
    /// for anything else (the card keeps waiting for a tap).
    public static func spokenAnswer(_ heard: String) -> Bool? {
        switch AssistantIntent.parse(heard) {
        case .confirm: return true
        case .cancel: return false
        default: return nil
        }
    }
}

extension ServerMessage {
    /// How an `assistantAsk` goes: `thinking`, then one of `answer`, `onMac` or `refused`; or `card`, then `answer`.
    public struct AssistantUpdate: Codable, Equatable, Sendable {
        public var id: String
        /// A `SyncAssistantPhase`, as a string so a newer Mac's phase reaches an older phone.
        public var phase: String
        public var text: String?
        /// A `SyncAssistantRefusal` for `refused`, as a string for the same reason.
        public var reason: String?
        /// For `card`: what it would do.
        public var card: SyncAssistantCard?

        public init(id: String, phase: SyncAssistantPhase, text: String? = nil, reason: SyncAssistantRefusal? = nil,
                    card: SyncAssistantCard? = nil) {
            self.id = id
            self.phase = phase.rawValue
            self.text = text
            self.reason = reason?.rawValue
            self.card = card
        }

        public var state: SyncAssistantPhase? { SyncAssistantPhase(rawValue: phase) }
        public var refusal: SyncAssistantRefusal? { reason.flatMap(SyncAssistantRefusal.init(rawValue:)) }
        /// Nothing more comes for this request.
        public var isFinal: Bool { state != .thinking && state != .card }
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
