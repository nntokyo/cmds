import XCTest
@testable import CmdsCore

@MainActor
final class AgeSignalTests: XCTestCase {
    private let day: TimeInterval = 24 * 3600
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: Groups

    func testARangeIsOneOfFourGroups() {
        XCTAssertEqual(AgeGroup(lowerBound: nil, upperBound: 12), .under13)
        XCTAssertEqual(AgeGroup(lowerBound: 0, upperBound: 13), .under13)
        XCTAssertEqual(AgeGroup(lowerBound: 13, upperBound: 15), .from13To15)
        XCTAssertEqual(AgeGroup(lowerBound: 15, upperBound: 15), .from13To15)
        XCTAssertEqual(AgeGroup(lowerBound: 16, upperBound: 17), .from16To17)
        XCTAssertEqual(AgeGroup(lowerBound: 18, upperBound: nil), .adult)
        XCTAssertEqual(AgeGroup(lowerBound: 40, upperBound: nil), .adult)
        XCTAssertEqual(AgeGroup(lowerBound: 12, upperBound: 12), .under13)
        XCTAssertEqual(AgeGroup(lowerBound: 17, upperBound: 17), .from16To17)
        XCTAssertTrue(AgeGroup.gates == (13, 16, 18), "what the system is asked with")
    }

    func testAWideRangeCountsAsItsYoungestGroup() {
        XCTAssertEqual(AgeGroup(lowerBound: nil, upperBound: 17), .under13)
        XCTAssertEqual(AgeGroup(lowerBound: 13, upperBound: nil), .from13To15)
        XCTAssertEqual(AgeGroup(lowerBound: 16, upperBound: nil), .from16To17)
        XCTAssertNil(AgeGroup(lowerBound: nil, upperBound: nil), "says nothing")
    }

    // MARK: When to ask

    func testWhereItIsRequiredItAsksUntilThereIsAnAnswer() {
        var record = AgeSignalRecord()
        XCTAssertTrue(record.asks(.required, now: start))
        record.take(.declined, need: .required, now: start)
        XCTAssertTrue(record.asks(.required, now: start + 1), "declining is no answer")
        record.take(.shared(.adult), need: .required, now: start)
        XCTAssertFalse(record.asks(.required, now: start))
        XCTAssertFalse(record.asks(.required, now: start + 30 * day - 1))
        XCTAssertTrue(record.asks(.required, now: start + 30 * day))
        XCTAssertTrue(record.asks(.required, now: start - 1), "the clock was set back")
        record.take(.shared(nil), need: .required, now: start + 30 * day)
        XCTAssertFalse(record.asks(.required, now: start + 31 * day), "asked again: 30 days from there")
    }

    func testWhereItIsNotRequiredSomeoneWhoDeclinedIsNotAskedAgain() {
        var record = AgeSignalRecord()
        XCTAssertTrue(record.asks(.applies, now: start))
        record.take(.declined, need: .applies, now: start)
        XCTAssertFalse(record.asks(.applies, now: start + 1000 * day))
        XCTAssertTrue(record.asks(.required, now: start + 1), "it is required now")
        record.take(.declined, need: .required, now: start)
        XCTAssertFalse(record.asks(.applies, now: start + day), "still declined where it is not required")
        record.take(.shared(.adult), need: .required, now: start)
        XCTAssertFalse(record.asks(.applies, now: start + 30 * day - 1))
        XCTAssertTrue(record.asks(.applies, now: start + 30 * day), "an answer replaces the refusal")
    }

    func testNobodyElseIsAsked() {
        XCTAssertFalse(AgeSignalRecord().asks(.none, now: start))
        XCTAssertFalse(AgeSignalRecord(answeredAt: .distantPast).asks(.none, now: start))
    }

    // MARK: Stand-ins for the system

    /// Holds calls back until it is opened.
    @MainActor
    private final class Gate {
        private var open = true
        private var waiting: [CheckedContinuation<Void, Never>] = []
        func close() { open = false }
        func pass() async { if !open { await withCheckedContinuation { waiting.append($0) } } }
        func release() {
            open = true
            waiting.forEach { $0.resume() }
            waiting = []
        }
    }

    private struct Failure: Error {}

    private final class Fake: AgeSignalSource {
        var needs: Result<AgeSignalNeed, Error> = .success(.required)
        var answer: Result<AgeSignalAnswer, Error> = .success(.shared(.adult))
        var asked = 0
        let gate = Gate()
        func need() async throws -> AgeSignalNeed {
            await gate.pass()
            return try needs.get()
        }
        func ask() async throws -> AgeSignalAnswer {
            asked += 1
            return try answer.get()
        }
    }

    private final class FakeParent: ParentalConsentSource {
        var required: Result<Bool, Error> = .success(true)
        var question: Result<ParentalConsentQuestion, Error> = .success(.sent)
        /// Sent while the question is still on screen.
        var answersWhileAsked: [Bool] = []
        var asked: [String] = []
        let gate = Gate()
        private var streams: [AsyncStream<(approved: Bool, change: String)>.Continuation] = []
        func isRequired() async throws -> Bool {
            await gate.pass()
            return try required.get()
        }
        func ask(change: String) async throws -> ParentalConsentQuestion {
            asked.append(change)
            answersWhileAsked.forEach { answer($0, change) }
            for _ in 0..<20 { await Task.yield() }
            return try question.get()
        }
        func answers() -> AsyncStream<(approved: Bool, change: String)> { AsyncStream { streams.append($0) } }
        /// Stays open, like the system's.
        func answer(_ approved: Bool, _ change: String) { streams.forEach { $0.yield((approved, change)) } }
    }

    private var suite = ""
    private var defaults: UserDefaults!
    private var store: AgeSignalStore { AgeSignalStore(defaults) }

    override func setUp() async throws {
        suite = "AgeSignalTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    /// Lets the main actor's other tasks run until `done`, a few seconds at most.
    private func settle(_ what: String, _ done: () -> Bool) async {
        for _ in 0..<2000 where !done() { try? await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertTrue(done(), what)
    }

    // MARK: A launch

    @discardableResult
    private func launch(_ fake: Fake, at now: Date) async -> AgeSignalCheck {
        let check = AgeSignalCheck(source: fake, store: store)
        await check.run(now: { now })
        await check.run(now: { now })
        return check
    }

    func testEachLaunchAsksAtMostOnce() async {
        let fake = Fake()
        fake.answer = .success(.declined)
        for launches in 1...3 {
            let check = await launch(fake, at: start)
            XCTAssertEqual(fake.asked, launches)
            XCTAssertNil(check.group)
        }
        fake.answer = .success(.shared(.from13To15))
        let first = await launch(fake, at: start)
        XCTAssertEqual(first.group, .from13To15)
        let asked = fake.asked
        let second = await launch(fake, at: start + day)
        XCTAssertEqual(fake.asked, asked, "answered yesterday")
        XCTAssertNil(second.group, "the group does not outlive its launch")
        await launch(fake, at: start + 30 * day)
        XCTAssertEqual(fake.asked, asked + 1)
    }

    func testTwoStartsAtOnceAskOnce() async {
        let fake = Fake()
        fake.gate.close()
        let check = AgeSignalCheck(source: fake, store: store)
        let starts = (0..<2).map { _ in Task { await check.run() } }
        await Task.yield()
        fake.gate.release()
        for start in starts { await start.value }
        XCTAssertEqual(fake.asked, 1)
    }

    func testOnlyWhoNeedsItIsAsked() async {
        let fake = Fake()
        fake.needs = .success(.none)
        await launch(fake, at: start)
        XCTAssertEqual(fake.asked, 0)
        XCTAssertNil(defaults.persistentDomain(forName: suite), "nothing kept")
        fake.needs = .success(.applies)
        fake.answer = .success(.declined)
        await launch(fake, at: start)
        await launch(fake, at: start + 100 * day)
        XCTAssertEqual(fake.asked, 1, "declined where it is not required")
        fake.needs = .success(.required)
        await launch(fake, at: start + 100 * day)
        XCTAssertEqual(fake.asked, 2)
    }

    func testAnErrorIsNoAnswer() async {
        let fake = Fake()
        fake.needs = .failure(Failure())
        await launch(fake, at: start)
        XCTAssertEqual(fake.asked, 0, "not known whether it is needed")
        fake.needs = .success(.required)
        fake.answer = .failure(Failure())
        await launch(fake, at: start)
        await launch(fake, at: start)
        XCTAssertEqual(fake.asked, 2, "the next launch asks")
        XCTAssertEqual(store.age, AgeSignalRecord())
        store.age = AgeSignalRecord(answeredAt: start)
        await launch(fake, at: start + 31 * day)
        XCTAssertEqual(store.age, AgeSignalRecord(answeredAt: start), "still due")
    }

    /// The 30 days count from the answer, not from the moment the question came up.
    func testTheAnswerIsDatedWhenItComes() async {
        var times = [start, start + 600]
        let check = AgeSignalCheck(source: Fake(), store: store)
        await check.run(now: { times.count > 1 ? times.removeFirst() : times[0] })
        XCTAssertEqual(store.age.answeredAt, start + 600)
    }

    // MARK: What is kept

    /// Neither the range nor the group is on disk after a launch: only when, and that someone declined.
    func testTheAgeIsNotKept() async throws {
        var kept: Set<Data> = []
        for group in AgeGroup.allCases {
            defaults.removePersistentDomain(forName: suite)
            let fake = Fake()
            fake.answer = .success(.shared(group))
            let check = await launch(fake, at: start)
            XCTAssertEqual(check.group, group)
            let domain = try XCTUnwrap(defaults.persistentDomain(forName: suite))
            XCTAssertEqual(Array(domain.keys), [AgeSignalStore.ageKey])
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(domain[AgeSignalStore.ageKey] as? Data)) as? [String: Any])
            XCTAssertEqual(Set(object.keys), ["answeredAt", "declinedWhereNotRequired"])
            kept.insert(try JSONSerialization.data(withJSONObject: object, options: .sortedKeys))
        }
        XCTAssertEqual(kept.count, 1, "the same whatever the age")
    }

    /// What an installed version wrote is still read: otherwise an update asks everybody again.
    func testWhatIsKeptStaysReadable() {
        defaults.set(Data(#"{"answeredAt":1000,"declinedWhereNotRequired":false}"#.utf8), forKey: "ageSignal")
        XCTAssertEqual(store.age, AgeSignalRecord(answeredAt: Date(timeIntervalSinceReferenceDate: 1000)))
        defaults.set(Data(#"{"declinedWhereNotRequired":true}"#.utf8), forKey: "ageSignal")
        XCTAssertEqual(store.age, AgeSignalRecord(declinedWhereNotRequired: true))
        for state in ["pending", "approved", "refused", "withdrawn"] {
            defaults.set(Data(#"{"change":"new","askedAt":1000,"state":"\#(state)"}"#.utf8), forKey: "parentalConsent")
            XCTAssertEqual(store.consent?.state.rawValue, state)
            XCTAssertEqual(store.consent?.change, "new")
        }
        for key in ["ageSignal", "parentalConsent"] { defaults.set(Data("damaged".utf8), forKey: key) }
        XCTAssertEqual(store.age, AgeSignalRecord())
        XCTAssertNil(store.consent)
    }

    // MARK: A parent's consent

    func testAParentsAnswers() {
        var consent = ParentalConsent(change: "new", askedAt: start)
        func allows(_ required: Bool = true) -> Bool { ParentalConsent.allows(consent, change: "new", required: required) }
        for (approved, state) in [(nil, .pending), (false, .refused), (true, .approved), (false, .withdrawn), (false, .withdrawn),
                                  (true, .approved)] as [(Bool?, ParentalConsent.State)] {
            if let approved { consent.take(approved: approved) }
            XCTAssertEqual(consent.state, state)
            XCTAssertEqual(allows(), state == .approved)
            XCTAssertTrue(allows(false), "nobody has to be asked")
            XCTAssertEqual(ParentalConsent.asks(consent, change: "new", now: start + 30 * day), state == .pending, "\(state): decided")
        }
        XCTAssertFalse(ParentalConsent.allows(consent, change: "newer", required: true), "each change is asked for")
        XCTAssertFalse(ParentalConsent.allows(nil, change: "new", required: true))
        let pending = ParentalConsent(change: "new", askedAt: start)
        XCTAssertFalse(ParentalConsent.asks(pending, change: "new", now: start + 30 * day - 1))
        XCTAssertTrue(ParentalConsent.asks(pending, change: "newer", now: start))
        XCTAssertTrue(ParentalConsent.asks(nil, change: "new", now: start))
    }

    private func consentCheck(_ parent: FakeParent, change: String? = "new") -> ParentalConsentCheck {
        let check = ParentalConsentCheck(change: change, source: parent, store: store)
        check.listen()
        check.listen()
        return check
    }

    func testAParentIsAskedOnceAndTheAnswersCountWhileTheAppRuns() async {
        let parent = FakeParent()
        let check = consentCheck(parent)
        XCTAssertFalse(check.allowsChange, "not known yet")
        await check.ask()
        await check.ask()
        XCTAssertEqual(store.consent?.state, .pending)
        parent.answer(true, "old")
        for (approved, state) in [(false, ParentalConsent.State.refused), (true, .approved), (false, .withdrawn)] {
            parent.answer(approved, "new")
            await settle("\(state)") { self.store.consent?.state == state }
            XCTAssertEqual(check.allowsChange, approved)
        }
        await consentCheck(parent).ask()
        XCTAssertEqual(parent.asked, ["new"], "the parent has decided")
        await consentCheck(parent, change: "newer").ask()
        XCTAssertEqual(parent.asked, ["new", "newer"])
        XCTAssertEqual(store.consent?.change, "newer")
    }

    func testAnAnswerThatComesWhileAskingIsKept() async {
        let parent = FakeParent()
        parent.answersWhileAsked = [true]
        let check = consentCheck(parent)
        await check.ask()
        await settle("approved") { self.store.consent?.state == .approved }
        XCTAssertTrue(check.allowsChange)
    }

    func testAnAnswerOnThisPhoneCountsAtOnce() async {
        for approved in [true, false] {
            store.consent = nil
            let parent = FakeParent()
            parent.question = .success(.answered(approved: approved))
            let check = consentCheck(parent)
            await check.ask()
            XCTAssertEqual(store.consent?.state, approved ? .approved : .refused)
            XCTAssertEqual(check.allowsChange, approved)
        }
    }

    func testAQuestionThatWasNotSentIsAskedAtTheNextLaunch() async {
        let parent = FakeParent()
        for question in [Result<ParentalConsentQuestion, Error>.success(.notSent), .failure(Failure())] {
            parent.question = question
            let check = consentCheck(parent)
            await check.ask()
            parent.answer(true, "old")
            for _ in 0..<20 { await Task.yield() }
            XCTAssertNil(store.consent)
            XCTAssertFalse(check.allowsChange)
        }
        parent.question = .success(.sent)
        await consentCheck(parent).ask()
        XCTAssertEqual(parent.asked.count, 3)
        XCTAssertEqual(store.consent?.state, .pending)
    }

    func testNoParentIsAskedWithoutNeed() async {
        let parent = FakeParent()
        parent.required = .success(false)
        var check = consentCheck(parent)
        await check.ask()
        XCTAssertTrue(check.allowsChange, "an adult, or a place without the rule")
        parent.required = .failure(Failure())
        check = consentCheck(parent)
        await check.ask()
        XCTAssertFalse(check.allowsChange, "not known: the change waits")
        var approved = ParentalConsent(change: "new", askedAt: start)
        approved.take(approved: true)
        store.consent = approved
        XCTAssertTrue(check.allowsChange, "approved before")
        check = consentCheck(parent, change: nil)
        await check.ask()
        XCTAssertTrue(check.allowsChange, "a version without a significant change")
        XCTAssertEqual(parent.asked, [])
    }

    // MARK: Both

    /// A system that never answers the one question does not keep a parent's answer from being taken.
    func testAnOpenAgeQuestionDoesNotHoldUpAParentsAnswer() async {
        var approved = ParentalConsent(change: "new", askedAt: start)
        approved.take(approved: true)
        store.consent = approved
        let fake = Fake(), parent = FakeParent()
        fake.gate.close()
        let consent = ParentalConsentCheck(change: "new", source: parent, store: store)
        let task = AgeSignalLaunch.start(age: AgeSignalCheck(source: fake, store: store), consent: consent)
        parent.answer(false, "new")
        await settle("withdrawn") { self.store.consent?.state == .withdrawn }
        XCTAssertFalse(consent.allowsChange)
        XCTAssertEqual(fake.asked, 0)
        fake.gate.release()
        await task.value
        XCTAssertEqual(fake.asked, 1)
    }

    func testAParentIsAskedAfterTheAgeQuestion() async {
        let fake = Fake(), parent = FakeParent()
        fake.gate.close()
        let task = AgeSignalLaunch.start(age: AgeSignalCheck(source: fake, store: store),
                                         consent: ParentalConsentCheck(change: "new", source: parent, store: store))
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(parent.asked, [], "one question at a time")
        fake.gate.release()
        await task.value
        XCTAssertEqual(parent.asked, ["new"])
    }
}
