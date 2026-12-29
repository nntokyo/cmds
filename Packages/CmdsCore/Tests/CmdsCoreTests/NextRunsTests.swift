import XCTest
@testable import CmdsCore

final class NextRunsTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return calendar
    }()
    /// 2026-12-30 10:00 in Tokyo.
    private let now = Date(timeIntervalSince1970: 1_798_592_400)

    private func schedule(_ name: String, in seconds: TimeInterval?, enabled: Bool = true) -> Schedule {
        var schedule = Schedule(id: "s00000001", draft: ScheduleDraft(name: name, enabled: enabled, trigger: .once(at: now),
                                                                       action: .startWorkspace(StartWorkspace(cwd: "/tmp"))),
                                origin: .app, createdAt: now)
        schedule.nextFireAt = seconds.map { now.addingTimeInterval($0) }
        return schedule
    }

    func testTheEarliestEnabledOnesInOrder() {
        let all = [schedule("d", in: 400), schedule("off", in: 1, enabled: false), schedule("b", in: 200), schedule("never", in: nil),
                   schedule("a", in: 100), schedule("e", in: 500), schedule("c", in: 300)]
        XCTAssertEqual(NextRuns(of: all, count: 3).runs.map(\.name), ["a", "b", "c"])
        XCTAssertEqual(NextRuns(of: all, count: 10).runs.map(\.name), ["a", "b", "c", "d", "e"])
        XCTAssertEqual(NextRuns(of: [], count: 3).runs, [])
        XCTAssertEqual(NextRuns(of: all, count: 0).runs, [])
    }

    func testTheSameTimeKeepsTheOrderOfTheList() {
        let all = ["one", "two", "three", "four"].map { schedule($0, in: 60) }
        XCTAssertEqual(NextRuns(of: all, count: 3).runs.map(\.name), ["one", "two", "three"])
    }

    func testTheKeyStaysWhileTheTextsStay() {
        let runs = NextRuns(of: [schedule("a", in: 3600)], count: 3), key = runs.key(now: now, calendar: calendar)
        XCTAssertEqual(key, runs.key(now: now.addingTimeInterval(1800), calendar: calendar))
        // Another day: "today" is written differently.
        XCTAssertNotEqual(key, runs.key(now: now.addingTimeInterval(-11 * 3600), calendar: calendar))
        // Another name, another time.
        XCTAssertNotEqual(key, NextRuns(of: [schedule("b", in: 3600)], count: 3).key(now: now, calendar: calendar))
        XCTAssertNotEqual(key, NextRuns(of: [schedule("a", in: 3660)], count: 3).key(now: now, calendar: calendar))
    }

    func testTheKeyChangesWithTheWayATimeIsWritten() {
        // The same start of today, but another offset on the day of the run (summer time).
        var berlin = calendar, lagos = calendar
        berlin.timeZone = TimeZone(identifier: "Europe/Berlin")!
        lagos.timeZone = TimeZone(identifier: "Africa/Lagos")!
        XCTAssertEqual(berlin.startOfDay(for: now), lagos.startOfDay(for: now))
        let runs = NextRuns(of: [schedule("a", in: 180 * 86400)], count: 3)
        XCTAssertNotEqual(runs.key(now: now, calendar: berlin), runs.key(now: now, calendar: lagos))
        // 3:00 PM or 15:00.
        XCTAssertNotEqual(runs.key(now: now, calendar: calendar, locale: Locale(identifier: "en_US")),
                          runs.key(now: now, calendar: calendar, locale: Locale(identifier: "en_US@hours=h23")))
    }

    func testTheKeyChangesWhenADateComesWithinTheWeek() {
        let runs = NextRuns(of: [schedule("a", in: NextRuns.week + 60)], count: 3)
        XCTAssertNotEqual(runs.key(now: now, calendar: calendar), runs.key(now: now.addingTimeInterval(120), calendar: calendar))
    }
}
