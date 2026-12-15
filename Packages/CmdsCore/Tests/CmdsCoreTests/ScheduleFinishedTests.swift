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
        // Moved to a later time and left off: not finished, whatever ran before.
        var moved = ran
        moved.trigger = .once(at: now.addingTimeInterval(20 * day))
        XCTAssertNil(moved.finishedAt(now: now))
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
        // Limit triggers have no fixed time: never cleared, fired or not.
        XCTAssertNil(schedule(.limitReset(account: "work", delay: 60)).finishedAt(now: now))
        XCTAssertNil(schedule(.limitReset(account: "work", delay: 60), lastDueDaysAgo: 35).finishedAt(now: now))
        // A repeating one is never finished by firing.
        XCTAssertNil(schedule(.limitReset(account: "work", delay: 60, repeats: true), lastDueDaysAgo: 60).finishedAt(now: now))
    }

    func testFiredLimitTriggerAndEndedSchedule() {
        let ended = schedule(.interval(every: 600, from: now.addingTimeInterval(-90 * day)), until: now.addingTimeInterval(-31 * day))
        XCTAssertTrue(ended.finishedLongAgo(now: now))
        let endsLater = schedule(.interval(every: 600, from: now), until: now.addingTimeInterval(3 * day))
        XCTAssertNil(endsLater.finishedAt(now: now))
    }

    /// A schedule restored from Recently Deleted counts from its restore (its `createdAt`), not cleared again at once.
    func testCountsFromCreation() {
        let created = schedule(.once(at: now.addingTimeInterval(-40 * day)), createdDaysAgo: 1, lastDueDaysAgo: 40)
        XCTAssertEqual(created.finishedAt(now: now), now.addingTimeInterval(-1 * day))
        XCTAssertFalse(created.finishedLongAgo(now: now))
        var restored = schedule(.once(at: now.addingTimeInterval(-40 * day)), lastDueDaysAgo: 40)
        restored.keptSince = now.addingTimeInterval(-2 * day)
        XCTAssertFalse(restored.finishedLongAgo(now: now))
        // Kept with the schedule.
        let data = try! JSONEncoder().encode(restored)
        XCTAssertEqual(try! JSONDecoder().decode(Schedule.self, from: data).keptSince, restored.keptSince)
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
        // Full of removed ones: a finished one gets no room (it stays in the list).
        var full = ScheduleTrash()
        for i in 0..<ScheduleTrash.maxEntries {
            full.add(DeletedSchedule(schedule: json, deletedAt: now.addingTimeInterval(-Double(i + 1) * 60), reason: .removed), now: now)
        }
        full.add(DeletedSchedule(schedule: json, deletedAt: now, reason: .finished), now: now)
        XCTAssertFalse(full.deleted.contains { $0.reason == .finished })
    }

    /// Read by an older cmds, `finished` is an entry removed (not a dropped one).
    func testUnknownReasonReadsAsRemoved() throws {
        let data = Data(#"{"schedule":{"id":"s00000001"},"deletedAt":1793000000,"reason":"later"}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(DeletedSchedule.self, from: data).reason, .removed)
        let finished = Data(#"{"schedule":{"id":"s00000001"},"deletedAt":1793000000,"reason":"finished"}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(DeletedSchedule.self, from: finished).reason, .finished)
    }

    /// The limit of schedules on tells how to add one anyway: turned off (#785).
    func testLimitMessageOffersAddingOff() {
        XCTAssertTrue(ScheduleProblem.tooManySchedules.english.contains("--disabled"))
        XCTAssertTrue(ScheduleProblem.tooManySchedules.english.contains("enabled: false"))
    }
}
