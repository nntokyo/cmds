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
        XCTAssertEqual(AgeGroup.allCases.filter(\.isMinor), [.under13, .from13To15, .from16To17])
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
        record.take(.shared(.adult), need: .required, now: start)
        XCTAssertTrue(record.asks(.applies, now: start + 30 * day), "an answer replaces the refusal")
    }

    func testNobodyElseIsAsked() {
        XCTAssertFalse(AgeSignalRecord().asks(.none, now: start))
        XCTAssertFalse(AgeSignalRecord(answeredAt: .distantPast).asks(.none, now: start))
    }

    /// Neither the range nor the group is on disk: only when, and that someone declined.
    func testTheAgeIsNotKept() throws {
        var records: [Data] = []
        for group in AgeGroup.allCases {
            var record = AgeSignalRecord()
            record.take(.shared(group), need: .required, now: start)
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            records.append(try encoder.encode(record))
        }
        XCTAssertEqual(Set(records).count, 1, "the same whatever the age")
        let keys = try XCTUnwrap(JSONSerialization.jsonObject(with: records[0]) as? [String: Any]).keys
        XCTAssertEqual(Set(keys), ["answeredAt", "declinedWhereNotRequired"])
        XCTAssertEqual(try JSONDecoder().decode(AgeSignalRecord.self, from: records[0]), AgeSignalRecord(answeredAt: start))
    }

    // MARK: A launch

    private final class Fake: AgeSignalSource {
        var needs: Result<AgeSignalNeed, Error> = .success(.required)
        var answer: Result<AgeSignalAnswer, Error> = .success(.shared(.adult))
        var asked = 0
        func need() async throws -> AgeSignalNeed { try needs.get() }
        func ask() async throws -> AgeSignalAnswer {
            asked += 1
            return try answer.get()
        }
    }

    private struct Failure: Error {}

    private var stored = AgeSignalRecord()

    private func launch(_ fake: Fake, at now: Date) async -> AgeSignalCheck {
        let check = AgeSignalCheck(source: fake, load: { self.stored }, save: { self.stored = $0 })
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
        for group in AgeGroup.allCases {
            stored = AgeSignalRecord()
            fake.answer = .success(.shared(group))
            let check = await launch(fake, at: start)
            XCTAssertEqual(check.group, group)
        }
        let asked = fake.asked
        let check = await launch(fake, at: start + day)
        XCTAssertEqual(fake.asked, asked, "answered yesterday")
        XCTAssertNil(check.group, "the group does not outlive its launch")
        _ = await launch(fake, at: start + 30 * day)
        XCTAssertEqual(fake.asked, asked + 1)
    }

    func testAnErrorIsNoAnswer() async {
        let fake = Fake()
        fake.needs = .failure(Failure())
        _ = await launch(fake, at: start)
        XCTAssertEqual(fake.asked, 0, "not known whether it is needed")
        fake.needs = .success(.required)
        fake.answer = .failure(Failure())
        _ = await launch(fake, at: start)
        XCTAssertEqual(fake.asked, 1)
        XCTAssertEqual(stored, AgeSignalRecord(), "nothing kept: the next launch asks")
        _ = await launch(fake, at: start)
        XCTAssertEqual(fake.asked, 2)
        // An error after an answer that is due again keeps the old date, which is still due.
        stored = AgeSignalRecord(answeredAt: start)
        _ = await launch(fake, at: start + 31 * day)
        XCTAssertEqual(stored, AgeSignalRecord(answeredAt: start))
    }

    // MARK: A parent's consent

    func testOnlyAnApprovedChangeIsUsedWhereConsentIsRequired() {
        func allows(_ consent: ParentalConsent?, required: Bool = true) -> Bool {
            ParentalConsent.allows(consent, change: "new", required: required)
        }
        var consent = ParentalConsent(change: "new")
        XCTAssertFalse(allows(nil), "not asked yet")
        XCTAssertEqual(consent.state, .pending)
        XCTAssertFalse(allows(consent))
        consent.take(approved: false, change: "new")
        XCTAssertEqual(consent.state, .refused)
        XCTAssertFalse(allows(consent))
        consent.take(approved: true, change: "new")
        XCTAssertEqual(consent.state, .approved, "a parent may change their mind")
        XCTAssertTrue(allows(consent))
        consent.take(approved: false, change: "new")
        XCTAssertEqual(consent.state, .withdrawn)
        XCTAssertFalse(allows(consent))
        consent.take(approved: false, change: "new")
        XCTAssertEqual(consent.state, .withdrawn)
        for state in [nil, consent] { XCTAssertTrue(allows(state, required: false), "nobody has to be asked") }
    }

    func testAnAnswerToAnotherChangeDoesNotCount() throws {
        var consent = ParentalConsent(change: "new")
        consent.take(approved: true, change: "old")
        XCTAssertEqual(consent.state, .pending)
        consent.take(approved: true, change: "new")
        XCTAssertFalse(ParentalConsent.allows(consent, change: "newer", required: true), "each change is asked for")
        XCTAssertEqual(try JSONDecoder().decode(ParentalConsent.self, from: JSONEncoder().encode(consent)), consent)
    }

    private final class FakeParent: ParentalConsentSource {
        var required: Result<Bool, Error> = .success(true)
        var sends = true
        var replies: [(approved: Bool, change: String)] = []
        var asked: [String] = []
        func isRequired() async throws -> Bool { try required.get() }
        func ask(change: String) async throws {
            asked.append(change)
            if !sends { throw Failure() }
        }
        func answers() -> AsyncStream<(approved: Bool, change: String)> {
            AsyncStream { stream in
                replies.forEach { stream.yield($0) }
                stream.finish()
            }
        }
    }

    private var consent: ParentalConsent?

    private func launch(_ parent: FakeParent, change: String? = "new") async -> Bool {
        let check = ParentalConsentCheck(change: change, source: parent, load: { self.consent }, save: { self.consent = $0 })
        if change != nil { XCTAssertFalse(check.allowsChange && consent?.state != .approved, "not known yet") }
        await check.run()
        await check.run()
        return check.allowsChange
    }

    func testAParentIsAskedOnceAndTheAnswerCounts() async {
        let parent = FakeParent()
        var allowed = await launch(parent)
        XCTAssertFalse(allowed)
        XCTAssertEqual(consent?.state, .pending)
        allowed = await launch(parent)
        XCTAssertFalse(allowed)
        XCTAssertEqual(parent.asked, ["new"], "pending: not asked again")
        for (approved, state) in [(false, ParentalConsent.State.refused), (true, .approved), (false, .withdrawn)] {
            parent.replies = [(approved, "old"), (approved, "new")]
            allowed = await launch(parent)
            XCTAssertEqual(consent?.state, state)
            XCTAssertEqual(allowed, approved)
        }
        XCTAssertEqual(parent.asked, ["new"], "refused or withdrawn: the parent has decided")
        parent.replies = []
        allowed = await launch(parent, change: "newer")
        XCTAssertFalse(allowed)
        XCTAssertEqual(parent.asked, ["new", "newer"])
    }

    func testAQuestionThatCouldNotBeSentIsAskedAtTheNextLaunch() async {
        let parent = FakeParent()
        parent.sends = false
        var allowed = await launch(parent)
        XCTAssertFalse(allowed)
        XCTAssertNil(consent)
        parent.sends = true
        allowed = await launch(parent)
        XCTAssertEqual(parent.asked.count, 2)
        XCTAssertEqual(consent?.state, .pending)
    }

    func testNoParentIsAskedWithoutNeed() async {
        let parent = FakeParent()
        parent.required = .success(false)
        var allowed = await launch(parent)
        XCTAssertTrue(allowed, "an adult, or a place without the rule")
        parent.required = .failure(Failure())
        allowed = await launch(parent)
        XCTAssertFalse(allowed, "not known: the change waits")
        parent.required = .success(true)
        allowed = await launch(parent, change: nil)
        XCTAssertTrue(allowed, "a version without a significant change")
        XCTAssertEqual(parent.asked, [])
        XCTAssertNil(consent)
    }
}
