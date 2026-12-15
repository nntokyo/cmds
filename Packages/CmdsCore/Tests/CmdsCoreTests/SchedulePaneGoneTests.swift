import XCTest
@testable import CmdsCore

/// A schedule whose pane has been gone for a day is turned off (#770): the decision over its history.
final class SchedulePaneGoneTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_793_000_000)
    private let hour: TimeInterval = 3600

    private func run(_ id: String, hoursAgo: Double, state: ScheduleRunState = .skipped,
                     reason: ScheduleReason? = .paneNotFound, schedule: String = "s1") -> ScheduleRun {
        let at = now.addingTimeInterval(-hoursAgo * hour)
        return ScheduleRun(id: id, scheduleID: schedule, scheduleName: "Report", cause: .scheduled, dueAt: at,
                           startedAt: at, endedAt: at, state: state, reason: reason)
    }

    private func since(_ runs: [ScheduleRun]) -> Date? {
        ScheduleHistory.paneGoneSince(runs, scheduleID: "s1", now: now)
    }

    func testThreeSkipsOverADayTurnOff() {
        let runs = [run("r3", hoursAgo: 0), run("r2", hoursAgo: 12), run("r1", hoursAgo: 24)]
        XCTAssertEqual(since(runs), now.addingTimeInterval(-24 * hour))
        // The order of the list does not matter.
        XCTAssertEqual(since(runs.reversed()), now.addingTimeInterval(-24 * hour))
    }

    func testFewerThanThreeSkipsDoNot() {
        XCTAssertNil(since([run("r2", hoursAgo: 0), run("r1", hoursAgo: 48)]))
        XCTAssertNil(since([run("r1", hoursAgo: 0)]))
        XCTAssertNil(since([]))
    }

    func testLessThanADayDoesNot() {
        XCTAssertNil(since([run("r3", hoursAgo: 0), run("r2", hoursAgo: 12), run("r1", hoursAgo: 23.9)]))
    }

    func testASuccessBreaksTheRow() {
        let runs = [run("r4", hoursAgo: 0), run("r3", hoursAgo: 1),
                    run("r2", hoursAgo: 2, state: .succeeded, reason: .commandTyped),
                    run("r1", hoursAgo: 30)]
        XCTAssertNil(since(runs))
        // The latest run succeeded: nothing to turn off, however long the skips before it.
        let recovered = [run("r4", hoursAgo: 0, state: .succeeded, reason: .confirmed),
                         run("r3", hoursAgo: 1), run("r2", hoursAgo: 20), run("r1", hoursAgo: 30)]
        XCTAssertNil(since(recovered))
        // Another skip reason breaks it too.
        let other = [run("r3", hoursAgo: 0), run("r2", hoursAgo: 1, reason: .ambiguousTarget), run("r1", hoursAgo: 30)]
        XCTAssertNil(since(other))
    }

    func testMissedRunsNeitherCountNorBreak() {
        let runs = [run("r4", hoursAgo: 0), run("m", hoursAgo: 6, state: .missed, reason: .macAsleep),
                    run("r2", hoursAgo: 12), run("r1", hoursAgo: 25)]
        XCTAssertEqual(since(runs), now.addingTimeInterval(-25 * hour))
        XCTAssertNil(since([run("r2", hoursAgo: 0), run("m", hoursAgo: 6, state: .missed, reason: .macAsleep),
                            run("r1", hoursAgo: 25)]))
    }

    func testOtherSchedulesRunsAreIgnored() {
        let runs = [run("r3", hoursAgo: 0), run("x1", hoursAgo: 1, state: .succeeded, reason: .confirmed, schedule: "s2"),
                    run("r2", hoursAgo: 12), run("x2", hoursAgo: 13, schedule: "s2"), run("r1", hoursAgo: 24)]
        XCTAssertEqual(since(runs), now.addingTimeInterval(-24 * hour))
        // Skips of another schedule do not make up the three.
        XCTAssertNil(since([run("r2", hoursAgo: 0), run("x1", hoursAgo: 12, schedule: "s2"), run("r1", hoursAgo: 30)]))
    }

    func testARowThatFillsTheHistoryIsLongEnough() {
        // Every 5 minutes: the kept history (50 runs) spans about 4 hours, all of them skips.
        let full = (0..<ScheduleLimits.maxRunsPerSchedule).map { run("r\($0)", hoursAgo: Double($0) * 5 / 60) }
        XCTAssertNotNil(since(full))
        XCTAssertNil(since(Array(full.dropLast())))
    }
}
