import XCTest
@testable import CmdsCore

final class ScheduleKeepAwakeTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testNothingAheadHoldsNothing() {
        let decision = ScheduleKeepAwake.decide(nextFireTimes: [], activeRuns: 0, now: now)
        XCTAssertFalse(decision.hold)
        XCTAssertNil(decision.recheckAt)
    }

    func testFiringFarAheadRechecksAtLead() {
        let at = now.addingTimeInterval(3600)
        let decision = ScheduleKeepAwake.decide(nextFireTimes: [at], activeRuns: 0, now: now)
        XCTAssertFalse(decision.hold)
        XCTAssertEqual(decision.recheckAt, at.addingTimeInterval(-ScheduleKeepAwake.lead))
    }

    func testFiringWithinLeadHolds() {
        let soon = now.addingTimeInterval(ScheduleKeepAwake.lead)
        let later = now.addingTimeInterval(7200)
        let decision = ScheduleKeepAwake.decide(nextFireTimes: [later, soon], activeRuns: 0, now: now)
        XCTAssertTrue(decision.hold)
        XCTAssertEqual(decision.upcoming, soon)
        XCTAssertEqual(decision.recheckAt, later.addingTimeInterval(-ScheduleKeepAwake.lead))
    }

    func testPassedFiringNotYetHandledStillHolds() {
        let decision = ScheduleKeepAwake.decide(nextFireTimes: [now.addingTimeInterval(-5)], activeRuns: 0, now: now)
        XCTAssertTrue(decision.hold)
    }

    func testRunningHolds() {
        let decision = ScheduleKeepAwake.decide(nextFireTimes: [], activeRuns: 1, now: now)
        XCTAssertTrue(decision.hold)
        XCTAssertTrue(decision.running)
        XCTAssertNil(decision.upcoming)
    }

    func testOnlyEnabledSchedulesCount() {
        let draft = ScheduleDraft(name: "x", trigger: .once(at: now), action: .startWorkspace(StartWorkspace(cwd: "/tmp")))
        var on = Schedule(id: "s1", draft: draft, origin: .app, createdAt: now, nextFireAt: now.addingTimeInterval(60))
        var off = on
        off.enabled = false
        on.enabled = true
        XCTAssertEqual(ScheduleKeepAwake.nextFireTimes([on, off]), [now.addingTimeInterval(60)])
    }
}
