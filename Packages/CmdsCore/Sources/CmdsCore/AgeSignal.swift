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
    /// a range without bounds, which says nothing. A region may use other gates than the app's: the bounds still tell.
    public init?(lowerBound: Int?, upperBound: Int?) {
        guard lowerBound != nil || upperBound != nil else { return nil }
        switch lowerBound ?? 0 {
        case ..<Self.gates.0: self = .under13
        case ..<Self.gates.1: self = .from13To15
        case ..<Self.gates.2: self = .from16To17
        default: self = .adult
        }
    }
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

/// All that is kept of the question between launches: when the person last shared a range, and that they declined where it is not required.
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
            self = AgeSignalRecord(declinedWhereNotRequired: declinedWhereNotRequired || need == .applies)
        }
    }
}

/// A parent's consent to one significant change of the app, as far as the system tells the app. Consent taken back for
/// the whole app is not among it: the system then does not open the app, and tells only a server of the developer's.
public struct ParentalConsent: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable {
        /// The question is out: no answer yet.
        case pending
        case approved
        case refused
        /// Refused after it was approved.
        case withdrawn
    }

    /// The change's text as the parent saw it; an answer to another change does not count.
    public let change: String
    public private(set) var askedAt: Date
    public private(set) var state = State.pending

    public init(change: String, askedAt: Date) {
        self.change = change
        self.askedAt = askedAt
    }

    /// A question without an answer for this long is asked again: it may never have reached the parent.
    public static let questionLasts: TimeInterval = 30 * 24 * 3600

    public mutating func take(approved: Bool) {
        if approved {
            state = .approved
        } else {
            state = state == .approved || state == .withdrawn ? .withdrawn : .refused
        }
    }

    /// Whether a parent is to be asked about `change`: once, unless the question seems lost.
    public static func asks(_ consent: ParentalConsent?, change: String, now: Date) -> Bool {
        guard let consent, consent.change == change else { return true }
        return consent.state == .pending && (now < consent.askedAt || now.timeIntervalSince(consent.askedAt) >= questionLasts)
    }

    /// Whether what the change brought may be used: always where no consent is required, else only once approved.
    public static func allows(_ consent: ParentalConsent?, change: String, required: Bool) -> Bool {
        !required || (consent?.change == change && consent?.state == .approved)
    }
}

/// What is kept between launches, in the app's preferences.
public struct AgeSignalStore {
    static let ageKey = "ageSignal", consentKey = "parentalConsent"
    private let defaults: UserDefaults

    public init(_ defaults: UserDefaults) { self.defaults = defaults }

    public var age: AgeSignalRecord {
        get { read(Self.ageKey) ?? AgeSignalRecord() }
        nonmutating set { write(newValue, Self.ageKey) }
    }

    public var consent: ParentalConsent? {
        get { read(Self.consentKey) }
        nonmutating set { write(newValue, Self.consentKey) }
    }

    private func read<Value: Decodable>(_ key: String) -> Value? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
    }

    private func write(_ value: some Encodable, _ key: String) {
        defaults.set(try? JSONEncoder().encode(value), forKey: key)
    }
}

/// What the app needs of the system; the iPhone app's is `SystemAgeSignal`.
@MainActor
public protocol AgeSignalSource {
    func need() async throws -> AgeSignalNeed
    /// Shows the system's question; throws when it could not be asked or answered.
    func ask() async throws -> AgeSignalAnswer
}

/// Asks at most once a launch. An error only means that the next launch tries again.
@MainActor
public final class AgeSignalCheck {
    private let source: any AgeSignalSource
    private let store: AgeSignalStore
    private var started = false
    /// The group of this launch's answer, in memory only. The app does the same for every group.
    public private(set) var group: AgeGroup?

    public init(source: any AgeSignalSource, store: AgeSignalStore) {
        self.source = source
        self.store = store
    }

    /// For each launch; later calls do nothing.
    public func run(now: () -> Date = Date.init) async {
        guard !started else { return }
        started = true
        guard let need = try? await source.need() else { return }
        var record = store.age
        guard record.asks(need, now: now()), let answer = try? await source.ask() else { return }
        record.take(answer, need: need, now: now())
        store.age = record
        if case .shared(let group) = answer { self.group = group }
    }
}

/// What came of asking a parent.
public enum ParentalConsentQuestion: Equatable, Sendable {
    case sent
    /// Answered at once, on this phone.
    case answered(approved: Bool)
    case notSent
}

/// The system's side of a parent's consent; the iPhone app's is `SystemParentalConsent`.
@MainActor
public protocol ParentalConsentSource {
    /// Whether a significant change needs a parent's consent for this person; throws when that is not known.
    func isRequired() async throws -> Bool
    func ask(change: String) async throws -> ParentalConsentQuestion
    /// The answers as they come, also to questions of earlier launches.
    func answers() -> AsyncStream<(approved: Bool, change: String)>
}

/// Asks a parent about the version's significant change and keeps what they answer.
@MainActor
public final class ParentalConsentCheck {
    /// The change in the words the parent reads; nil: this version has none, and nothing is asked or held back.
    private let change: String?
    private let source: any ParentalConsentSource
    private let store: AgeSignalStore
    private var asked = false, listening = false
    /// nil: not known (not looked up yet, or the system could not tell).
    private var required: Bool?

    public init(change: String?, source: any ParentalConsentSource, store: AgeSignalStore) {
        self.change = change
        self.source = source
        self.store = store
    }

    /// Whether the version's significant change may be used now. Not while it is unknown whether a parent has to agree.
    public var allowsChange: Bool {
        guard let change else { return true }
        return ParentalConsent.allows(store.consent, change: change, required: required ?? true)
    }

    /// Takes the answers from now on, as long as the app runs. Later calls do nothing.
    public func listen() {
        guard let change, !listening else { return }
        listening = true
        let answers = source.answers()
        Task {
            for await answer in answers where answer.change == change { self.take(approved: answer.approved, change: change) }
        }
    }

    /// Asks where it is required, for each launch; later calls do nothing.
    public func ask(now: () -> Date = Date.init) async {
        guard let change, !asked else { return }
        asked = true
        required = try? await source.isRequired()
        let before = store.consent
        guard required == true, ParentalConsent.asks(before, change: change, now: now()),
              let question = try? await source.ask(change: change) else { return }
        switch question {
        case .notSent: break
        case .answered(let approved): take(approved: approved, change: change)
        // Not over an answer that came meanwhile.
        case .sent: if store.consent == before { store.consent = ParentalConsent(change: change, askedAt: now()) }
        }
    }

    private func take(approved: Bool, change: String) {
        var consent = store.consent.flatMap { $0.change == change ? $0 : nil } ?? ParentalConsent(change: change, askedAt: Date())
        consent.take(approved: approved)
        store.consent = consent
    }
}

/// Both at a launch, beside everything else: nothing waits for them, and they outlive the view that starts them.
@MainActor
public enum AgeSignalLaunch {
    @discardableResult
    public static func start(age: AgeSignalCheck, consent: ParentalConsentCheck) -> Task<Void, Never> {
        // First, and not after the questions: they can stay open for long.
        consent.listen()
        // One question after the other.
        return Task {
            await age.run()
            await consent.ask()
        }
    }
}
