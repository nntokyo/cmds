import XCTest
@testable import CmdsCore

/// Schedules finished 30 days ago leave the list for Recently Deleted (#780): which count as finished, and when.
final class ScheduleFinishedTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_793_000_000)
    private let day: TimeInterval = 86400

    private func schedule(_ trigger: ScheduleTrigger, enabled: Bool = false, createdDaysAgo: Double = 100,
                          lastDueDaysAgo: Double? = nil, until: Date? = nil) -> Schedule {
        var s = Schedule(id: "s00000001",
                         draft: ScheduleDraft(name: "Report", enabled: enabled, trigger: trigger,
                                              action: .sendText(SendText(target: .tag("t1a2b3c4d"), text: "x", to: .agent)),
                                              until: until),
                         origin: .app, createdAt: now.addingTimeInterval(-createdDaysAgo * day))
        s.enabled = enabled
        s.lastDueAt = lastDueDaysAgo.map { now.addingTimeInterval(-$0 * day) }
        return s
    }

    func testOneTimeScheduleThatRan() {
        let ran = schedule(.once(at: now.addingTimeInterval(-31 * day)), lastDueDaysAgo: 31)
        XCTAssertEqual(ran.finishedAt(now: now), now.addingTimeInterval(-31 * day))
        XCTAssertTrue(ran.finishedLongAgo(now: now))
        // 29 days: still listed.
        XCTAssertFalse(schedule(.once(at: now.addingTimeInterval(-29 * day)), lastDueDaysAgo: 29).finishedLongAgo(now: now))
        // Turned off by hand before its time, which passed long ago: finished too (only Run Now could run it).
        XCTAssertTrue(schedule(.once(at: now.addingTimeInterval(-40 * day))).finishedLongAgo(now: now))
    }

    /// Anything that can still run when turned on, or that is on, stays.
    func testWhatStays() {
        XCTAssertNil(schedule(.once(at: now.addingTimeInterval(-40 * day)), enabled: true).finishedAt(now: now))
        XCTAssertNil(schedule(.once(at: now.addingTimeInterval(5 * day))).finishedAt(now: now))
        XCTAssertNil(schedule(.interval(every: 600, from: now)).finishedAt(now: now))
        XCTAssertNil(schedule(.interval(every: 600, from: now), lastDueDaysAgo: 60).finishedAt(now: now))
        // A one-shot limit trigger turned off before it fired can still be turned on.
        XCTAssertNil(schedule(.limitReset(account: "work", delay: 60)).finishedAt(now: now))
        // A repeating one is never finished by firing.
        XCTAssertNil(schedule(.limitReset(account: "work", delay: 60, repeats: true), lastDueDaysAgo: 60).finishedAt(now: now))
    }

    func testFiredLimitTriggerAndEndedSchedule() {
        XCTAssertTrue(schedule(.limitReset(account: "work", delay: 60), lastDueDaysAgo: 35).finishedLongAgo(now: now))
        let ended = schedule(.interval(every: 600, from: now.addingTimeInterval(-90 * day)), until: now.addingTimeInterval(-31 * day))
        XCTAssertTrue(ended.finishedLongAgo(now: now))
        let endsLater = schedule(.interval(every: 600, from: now), until: now.addingTimeInterval(3 * day))
        XCTAssertNil(endsLater.finishedAt(now: now))
    }

    /// A schedule restored from Recently Deleted counts from its restore (its `createdAt`), not cleared again at once.
    func testCountsFromCreation() {
        let restored = schedule(.once(at: now.addingTimeInterval(-40 * day)), createdDaysAgo: 1, lastDueDaysAgo: 40)
        XCTAssertEqual(restored.finishedAt(now: now), now.addingTimeInterval(-1 * day))
        XCTAssertFalse(restored.finishedLongAgo(now: now))
    }

    /// Recently Deleted full: cmds' own clearing goes first, never a schedule someone removed.
    func testTrashDropsFinishedFirst() {
        var trash = ScheduleTrash()
        let json = JSONValue.object(["id": .string("s00000001"), "name": .string("x")])
        trash.add(DeletedSchedule(schedule: json, deletedAt: now.addingTimeInterval(-10 * day), reason: .removed), now: now)
        for i in 0..<ScheduleTrash.maxEntries {
            trash.add(DeletedSchedule(schedule: json, deletedAt: now.addingTimeInterval(-Double(i) * 60), reason: .finished), now: now)
        }
        XCTAssertEqual(trash.deleted.count, ScheduleTrash.maxEntries)
        XCTAssertTrue(trash.deleted.contains { $0.reason == .removed })
        // Newest first still.
        XCTAssertEqual(trash.deleted.last?.reason, .removed)
    }

    /// Read by an older cmds, `finished` is an entry removed (not a dropped one).
    func testUnknownReasonReadsAsRemoved() throws {
        let data = Data(#"{"schedule":{"id":"s00000001"},"deletedAt":1793000000,"reason":"later"}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(DeletedSchedule.self, from: data).reason, .removed)
        let finished = Data(#"{"schedule":{"id":"s00000001"},"deletedAt":1793000000,"reason":"finished"}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(DeletedSchedule.self, from: finished).reason, .finished)
    }
}
