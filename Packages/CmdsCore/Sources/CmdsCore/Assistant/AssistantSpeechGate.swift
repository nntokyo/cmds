import Foundation

/// Recognition only while someone speaks (#243 P4): the assistant listens all the time, but speech recognition, the
/// costly part, is fed audio only from just before speech begins (by level, `AssistantEndpoint`, relative to the room)
/// until `hangover` after its last loud moment. In a quiet room the recogniser then gets nothing most of the time; the
/// first syllable is kept by `preRoll` of audio held back while closed. A loud room keeps it open, as before.
/// Pure, unit-tested (AssistantSpeechGateTests).
public struct AssistantSpeechGate: Equatable, Sendable {
    /// Audio kept while closed and handed over when it opens: speech starts quieter than the level that counts as
    /// speech, and the level is judged a couple of buffers late.
    public static let preRoll: TimeInterval = 0.6
    /// Open this long after the last loud moment: longer than the quiet that ends an utterance
    /// (`AssistantEndpoint.quiet`), so the recogniser gets the end of it and the pause before the next.
    public static let hangover: TimeInterval = 1.6

    public enum Change: Equatable, Sendable {
        case open
        case close
    }

    public private(set) var isOpen = false
    /// The last moment the level was at least what keeps speech going (`AssistantEndpoint.continueLevel`): soft speech
    /// after a final result keeps it open, though it would not count as speech beginning.
    private var lastActive: Date?

    public init() {}

    /// After each level: `began` is true when speech began with it, `active` when the level is at least what keeps
    /// speech going. Returns what to do with the way to the recogniser, if anything changes.
    public mutating func update(began: Bool, active: Bool, now: Date) -> Change? {
        if began || (isOpen && active) { lastActive = now }
        if began {
            guard !isOpen else { return nil }
            isOpen = true
            return .open
        }
        guard isOpen else { return nil }
        if let lastActive, now.timeIntervalSince(lastActive) < Self.hangover { return nil }
        isOpen = false
        return .close
    }

    /// Back to closed (a new start of the microphone).
    public mutating func reset() {
        isOpen = false
        lastActive = nil
    }

    /// Seconds of audio the recogniser got against the audio heard, for a summary (0…1).
    public static func share(fed: TimeInterval, heard: TimeInterval) -> Double {
        heard > 0 ? min(1, max(0, fed / heard)) : 0
    }
}
