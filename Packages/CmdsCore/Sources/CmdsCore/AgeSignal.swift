import Foundation

/// The iPhone app's use of the system's declared age range (#1263, docs/internals/age-signal.md): when to ask, what of
/// the answer is kept, and a parent's consent to a significant change. The system's frameworks are behind
/// `AgeSignalSource`, so all of it runs in tests.
///
/// The range and the group are never written to disk, logged or sent; they are gone when the app ends.
public enum AgeGroup: String, CaseIterable, Equatable, Sendable {
    case under13, from13To15, from16To17, adult

    /// The ages the groups start at, as the system is asked about them (`requestAgeRange(ageGates:)`).
    public static let gates = (13, 16, 18)

    /// The group of an answered range: the youngest one it can mean, as an answer may span more than one gate. nil for
    /// a range without bounds, which says nothing.
    public init?(lowerBound: Int?, upperBound: Int?) {
        guard lowerBound != nil || upperBound != nil else { return nil }
        switch lowerBound ?? 0 {
        case ..<Self.gates.0: self = .under13
        case ..<Self.gates.1: self = .from13To15
        case ..<Self.gates.2: self = .from16To17
        default: self = .adult
        }
    }

    public var isMinor: Bool { self != .adult }
}

/// Whether the system wants this person asked, looked up at every launch.
public enum AgeSignalNeed: Equatable, Sendable {
    /// The system says an age range is required for this person.
    case required
    /// An older system only says that age features apply to this person, not whether they are required.
    case applies
    case none
}

/// What the person answered.
public enum AgeSignalAnswer: Equatable, Sendable {
    /// nil: shared, but without bounds.
    case shared(AgeGroup?)
    case declined
}

/// All that is kept between launches: when the person last answered, and that they declined where it is not required.
public struct AgeSignalRecord: Codable, Equatable, Sendable {
    public var answeredAt: Date?
    public var declinedWhereNotRequired = false

    public init(answeredAt: Date? = nil, declinedWhereNotRequired: Bool = false) {
        self.answeredAt = answeredAt
        self.declinedWhereNotRequired = declinedWhereNotRequired
    }

    /// An answer is asked for again after this long.
    public static let answerLasts: TimeInterval = 30 * 24 * 3600

    /// Whether this launch asks. Required: until there is an answer (declining is none), then every 30 days.
    public func asks(_ need: AgeSignalNeed, now: Date) -> Bool {
        switch need {
        case .none: return false
        case .applies where declinedWhereNotRequired: return false
        case .applies, .required:
            guard let answeredAt else { return true }
            // An answer from the future: the clock was set back since, so its age is not known.
            return now < answeredAt || now.timeIntervalSince(answeredAt) >= Self.answerLasts
        }
    }

    public mutating func take(_ answer: AgeSignalAnswer, need: AgeSignalNeed, now: Date) {
        switch answer {
        case .shared:
            self = AgeSignalRecord(answeredAt: now)
        case .declined:
            // Nothing newer is known than before: the old answer does not count any longer.
            self = AgeSignalRecord(declinedWhereNotRequired: need == .applies)
        }
    }
}

/// A parent's consent to one significant change of the app, as far as the system tells the app. Consent taken back for
/// the whole app is not among it: the system then does not open the app, and tells only a server of the developer's.
public struct ParentalConsent: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable {
        /// Asked, or still to be asked: no answer yet.
        case pending
        case approved
        case refused
        /// Refused after it was approved.
        case withdrawn
    }

    /// The change's text as the parent saw it; an answer to another change does not count.
    public var change: String
    public private(set) var state = State.pending

    public init(change: String) { self.change = change }

    public mutating func take(approved: Bool, change: String) {
        guard change == self.change else { return }
        if approved {
            state = .approved
        } else {
            state = state == .approved || state == .withdrawn ? .withdrawn : .refused
        }
    }

    /// Whether what the change brought may be used: always where no consent is required, else only once approved.
    public static func allows(_ consent: ParentalConsent?, change: String, required: Bool) -> Bool {
        !required || (consent?.change == change && consent?.state == .approved)
    }
}

/// What the app needs of the system; the iPhone app's is `SystemAgeSignal`.
@MainActor
public protocol AgeSignalSource {
    func need() async throws -> AgeSignalNeed
    /// Shows the system's question; throws when it could not be asked or answered.
    func ask() async throws -> AgeSignalAnswer
}

/// Asks at most once a launch, beside everything else: nothing waits for it, and an error only means that the next
/// launch tries again.
@MainActor
public final class AgeSignalCheck {
    private let source: any AgeSignalSource
    private let load: () -> AgeSignalRecord
    private let save: (AgeSignalRecord) -> Void
    private var started = false
    /// The group of this launch's answer, in memory only. The app does the same for every group.
    public private(set) var group: AgeGroup?

    public init(source: any AgeSignalSource, load: @escaping () -> AgeSignalRecord, save: @escaping (AgeSignalRecord) -> Void) {
        self.source = source
        self.load = load
        self.save = save
    }

    /// For each launch; later calls do nothing.
    public func run(now: () -> Date = Date.init) async {
        guard !started else { return }
        started = true
        guard let need = try? await source.need() else { return }
        var record = load()
        guard record.asks(need, now: now()), let answer = try? await source.ask() else { return }
        record.take(answer, need: need, now: now())
        save(record)
        if case .shared(let group) = answer { self.group = group }
    }
}

/// The system's side of a parent's consent; the iPhone app's is `SystemParentalConsent`.
@MainActor
public protocol ParentalConsentSource {
    /// Whether a significant change needs a parent's consent for this person.
    func isRequired() async throws -> Bool
    /// Sends the question to the parent; returns before they answer.
    func ask(change: String) async throws
    /// The answers as they come, also to questions of earlier launches.
    func answers() -> AsyncStream<(approved: Bool, change: String)>
}

/// Asks a parent once about the version's significant change and keeps what they answer.
@MainActor
public final class ParentalConsentCheck {
    /// The change in the words the parent reads; nil: this version has none, and nothing is asked or held back.
    private let change: String?
    private let source: any ParentalConsentSource
    private let load: () -> ParentalConsent?
    private let save: (ParentalConsent) -> Void
    private var started = false
    /// nil: not known (not looked up yet, or the system could not tell).
    private var required: Bool?

    public init(change: String?, source: any ParentalConsentSource, load: @escaping () -> ParentalConsent?,
                save: @escaping (ParentalConsent) -> Void) {
        self.change = change
        self.source = source
        self.load = load
        self.save = save
    }

    /// Whether the version's significant change may be used now. Not while it is unknown whether a parent has to agree.
    public var allowsChange: Bool {
        guard let change else { return true }
        return ParentalConsent.allows(load(), change: change, required: required ?? true)
    }

    /// For each launch; runs on to take the answers. Later calls do nothing.
    public func run() async {
        guard let change, !started else { return }
        started = true
        // Before asking, so an answer cannot be missed.
        let answers = source.answers()
        required = try? await source.isRequired()
        // Kept once the question is out: when it could not be sent, the next launch asks.
        if required == true, load()?.change != change, (try? await source.ask(change: change)) != nil {
            save(ParentalConsent(change: change))
        }
        for await answer in answers {
            var consent = load().flatMap { $0.change == change ? $0 : nil } ?? ParentalConsent(change: change)
            guard answer.change == change else { continue }
            consent.take(approved: answer.approved, change: answer.change)
            save(consent)
        }
    }
}
