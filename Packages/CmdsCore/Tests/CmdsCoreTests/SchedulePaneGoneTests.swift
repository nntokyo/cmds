import XCTest
@testable import CmdsCore

/// A schedule whose pane has been gone for a day is turned off (#770): the row it keeps (`Schedule.notePaneGone`).
final class SchedulePaneGoneTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_793_000_000)
    private let hour: TimeInterval = 3600

    private func run(_ id: String, hoursAgo: Double, state: ScheduleRunState = .skipped,
                     reason: ScheduleReason? = .paneNotFound, schedule: String = "s1") -> ScheduleRun {
        let at = now.addingTimeInterval(-hoursAgo * hour)
        return ScheduleRun(id: id, scheduleID: schedule, scheduleName: "Report", cause: .scheduled, dueAt: at,
                           startedAt: at, endedAt: at, state: state, reason: reason, pane: "p1")
    }

    /// The runs as the runner hands them over: its own, oldest first, missed ones not passed.
    private func since(_ runs: [ScheduleRun]) -> Date? {
        var schedule = Schedule(id: "s00000001", draft: ScheduleDraft(name: "Report", trigger: .interval(every: 600, from: now),
                                                                      action: .sendText(SendText(target: .tag("t1a2b3c4d"), text: "x", to: .agent))),
                                origin: .app, createdAt: now)
        for run in runs.filter({ $0.scheduleID == "s1" && $0.state != .missed }).sorted(by: { $0.startedAt < $1.startedAt }) {
            schedule.notePaneGone(run)
        }
        return schedule.paneGoneLongEnough(now: now)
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

    func testAShortIntervalNeedsADayToo() {
        // Every 5 minutes for 4 hours: many skips, but not a day yet (the history's 50-run limit does not matter).
        let runs = (0..<48).map { run("r\($0)", hoursAgo: Double($0) * 5 / 60) }
        XCTAssertNil(since(runs))
    }

    func testTheRowSurvivesCoding() throws {
        var schedule = Schedule(id: "s00000001", draft: ScheduleDraft(name: "Report", trigger: .interval(every: 600, from: now),
                                                                      action: .sendText(SendText(target: .tag("t1a2b3c4d"), text: "x", to: .agent))),
                                origin: .app, createdAt: now)
        for hours in [30.0, 12, 0] { schedule.notePaneGone(run("r", hoursAgo: hours)) }
        let decoded = try JSONDecoder().decode(Schedule.self, from: JSONEncoder().encode(schedule))
        XCTAssertEqual(decoded.paneGoneSkips, 3)
        XCTAssertEqual(decoded.paneGoneLongEnough(now: now), now.addingTimeInterval(-30 * hour))
        schedule.forgetPaneGone()
        let cleared = String(decoding: try JSONEncoder().encode(schedule), as: UTF8.self)
        XCTAssertFalse(cleared.contains("paneGone"))
    }
}

/// A schedule whose last run ended on what only a person can fix shows it in the list until a run ends otherwise (#804).
final class ScheduleWaitsForYouTests: XCTestCase {
    private func run(_ state: ScheduleRunState, _ reason: ScheduleReason?) -> ScheduleRun {
        let at = Date(timeIntervalSince1970: 1_000_000)
        return ScheduleRun(id: "r", scheduleID: "s", scheduleName: "Report", cause: .scheduled, dueAt: at, startedAt: at,
                           endedAt: at, state: state, reason: reason, pane: "p1")
    }

    func testWaiting() {
        func waiting(_ runs: [ScheduleRun], enabled: Bool = true, pane: String? = "p1") -> ScheduleProblem? {
            ScheduleProblem.waiting(runs: runs, enabled: enabled, targetPane: pane)
        }
        XCTAssertEqual(waiting([run(.failed, .sessionOfOtherAccount)]), .waitsForYou(.sessionOfOtherAccount))
        XCTAssertEqual(waiting([run(.failed, .claudeLoginExpired)]), .waitsForYou(.claudeLoginExpired))
        XCTAssertNil(waiting([run(.succeeded, .confirmed), run(.failed, .claudeLoginExpired)]))
        XCTAssertNil(waiting([run(.failed, .inputBoxNotFound)]))
        XCTAssertNil(waiting([]))
        // A skipped or missed run says nothing about the pane: the failure before it still waits.
        XCTAssertEqual(waiting([run(.skipped, .previousRunActive), run(.failed, .claudeLoginExpired)]), .waitsForYou(.claudeLoginExpired))
        // Off, or pointed at another pane: nothing waits.
        XCTAssertNil(waiting([run(.failed, .claudeLoginExpired)], enabled: false))
        XCTAssertNil(waiting([run(.failed, .claudeLoginExpired)], pane: "p2"))
        XCTAssertTrue(ScheduleProblem.waitsForYou(.claudeLoginExpired).waits)
        XCTAssertFalse(ScheduleProblem.paneGone.waits)
        XCTAssertTrue(ScheduleProblem.waitsForYou(.claudeLoginExpired).english.hasPrefix("its last run needs you: "))
    }
}
