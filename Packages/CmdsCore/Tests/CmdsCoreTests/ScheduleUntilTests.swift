import XCTest
@testable import CmdsCore

/// An end date for repeating schedules (#750): stored as the exclusive end, clamped, validated.
final class ScheduleUntilTests: XCTestCase {
    private let tokyo = TimeZone(identifier: "Asia/Tokyo")!
    private let created = Date(timeIntervalSince1970: 1_793_000_000)

    private func date(_ iso: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: iso)!
    }

    private func daily(until: Date?) -> ScheduleDraft {
        ScheduleDraft(name: "Report", trigger: .weekly(WeeklyRule(weekdays: Set(Weekday.allCases), times: [TimeOfDay("09:00")!],
                                                                   timeZone: "Asia/Tokyo")),
                      action: .startWorkspace(StartWorkspace(cwd: "~/src/app", command: "make report")), until: until)
    }

    func testCodableRoundTrip() throws {
        let until = date("2026-12-20T00:00:00+09:00")
        let with = Schedule(id: "s1a2b3c4d", draft: daily(until: until), origin: .app, createdAt: created)
        let data = try JSONEncoder().encode(with)
        let object = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        XCTAssertEqual(object["until"] as? Double, until.timeIntervalSince1970)
        let decoded = try JSONDecoder().decode(Schedule.self, from: data)
        XCTAssertEqual(decoded, with)
        XCTAssertEqual(decoded.draft.until, until)

        // Without one: not written, read back as nil (also from files of older builds).
        let without = Schedule(id: "s1a2b3c4e", draft: daily(until: nil), origin: .app, createdAt: created)
        let plain = try JSONEncoder().encode(without)
        XCTAssertNil((try JSONSerialization.jsonObject(with: plain) as! [String: Any])["until"])
        XCTAssertEqual(try JSONDecoder().decode(Schedule.self, from: plain), without)
        XCTAssertEqual(without.requiredVersion, with.requiredVersion)

        // A draft as the API takes it: an ISO 8601 string works too; a malformed one is ignored.
        let draft = try JSONDecoder().decode(ScheduleDraft.self, from: Data("""
            {"name": "x", "trigger": {"type": "interval", "every": 3600, "from": 1793000000},
             "action": {"type": "startWorkspace", "cwd": "/tmp"}, "until": "2026-12-19T15:00:00Z"}
            """.utf8))
        XCTAssertEqual(draft.until, until)
        XCTAssertEqual(try JSONDecoder().decode(ScheduleDraft.self, from: JSONEncoder().encode(draft)), draft)
    }

    func testLastDayConversion() {
        XCTAssertEqual(ScheduleCalendar.until(lastDay: "2026-12-19", timeZone: tokyo), date("2026-12-20T00:00:00+09:00"))
        XCTAssertEqual(ScheduleCalendar.until(lastDay: "2026-12-31", timeZone: tokyo), date("2027-01-01T00:00:00+09:00"))
        XCTAssertNil(ScheduleCalendar.until(lastDay: "2026-02-30", timeZone: tokyo))
        XCTAssertNil(ScheduleCalendar.until(lastDay: "2026-12-1", timeZone: tokyo))
        XCTAssertNil(ScheduleCalendar.until(lastDay: "tomorrow", timeZone: tokyo))
        XCTAssertEqual(ScheduleCalendar.lastDay(until: date("2026-12-20T00:00:00+09:00"), timeZone: tokyo), "2026-12-19")
    }

    func testClampAndEnd() {
        let until = date("2026-12-20T00:00:00+09:00")
        XCTAssertEqual(ScheduleCalendar.clamped(until.addingTimeInterval(-1), until: until), until.addingTimeInterval(-1))
        XCTAssertNil(ScheduleCalendar.clamped(until, until: until))
        XCTAssertNil(ScheduleCalendar.clamped(until.addingTimeInterval(3600), until: until))
        XCTAssertEqual(ScheduleCalendar.clamped(until.addingTimeInterval(3600), until: nil), until.addingTimeInterval(3600))
        XCTAssertNil(ScheduleCalendar.clamped(nil, until: until))

        // The last daily 09:00 before the end is the 19th; after it there is none.
        let draft = daily(until: until)
        let last = ScheduleCalendar.nextFire(draft.trigger, after: date("2026-12-19T08:00:00+09:00"), accounts: [])
        XCTAssertEqual(ScheduleCalendar.clamped(last, until: until), date("2026-12-19T09:00:00+09:00"))
        let after = ScheduleCalendar.nextFire(draft.trigger, after: date("2026-12-19T09:00:00+09:00"), accounts: [])
        XCTAssertNil(ScheduleCalendar.clamped(after, until: until))

        var schedule = Schedule(id: "s1a2b3c4d", draft: draft, origin: .app, createdAt: created,
                                nextFireAt: date("2026-12-19T09:00:00+09:00"))
        XCTAssertFalse(schedule.isOver(now: date("2026-12-19T08:00:00+09:00")))
        // No time left before the end: over (turned off by the runner).
        schedule.nextFireAt = nil
        XCTAssertTrue(schedule.isOver(now: date("2026-12-19T10:00:00+09:00")))
        // The end passed while cmds was not running.
        schedule.nextFireAt = date("2026-12-19T09:00:00+09:00")
        XCTAssertTrue(schedule.isOver(now: until))
        // Off, or without an end: never.
        schedule.enabled = false
        XCTAssertFalse(schedule.isOver(now: until))
        schedule.enabled = true
        schedule.until = nil
        XCTAssertFalse(schedule.isOver(now: until.addingTimeInterval(86400 * 365)))

        // A repeating limit trigger waiting for its next limit (no next time) ends only when the end has come.
        var waiting = Schedule(id: "s1a2b3c4e", draft: ScheduleDraft(name: "Go on", trigger: .codexLimitReset(delay: 60, repeats: true),
                                                                     action: .sendText(SendText(target: .tag("t1a2b3c4d"), text: "go", to: .agent)),
                                                                     until: until),
                               origin: .app, createdAt: created)
        XCTAssertFalse(waiting.isOver(now: until.addingTimeInterval(-60)))
        XCTAssertTrue(waiting.isOver(now: until))
        waiting.until = nil
        XCTAssertFalse(waiting.isOver(now: until))
    }

    func testValidation() {
        let now = date("2026-12-15T12:00:00+09:00")
        func problems(_ draft: ScheduleDraft) -> [ScheduleProblem] {
            ScheduleValidation.problems(draft, accounts: [], existing: 0, now: now)
        }
        XCTAssertEqual(problems(daily(until: date("2026-12-20T00:00:00+09:00"))), [])
        XCTAssertEqual(problems(daily(until: now)), [.untilInPast])
        XCTAssertEqual(problems(daily(until: now.addingTimeInterval(-86400))), [.untilInPast])

        // One-shot triggers cannot have one (also in the check of a stored schedule).
        let once = ScheduleDraft(name: "x", trigger: .once(at: now.addingTimeInterval(3600)),
                                 action: .startWorkspace(StartWorkspace(cwd: "/tmp")), until: now.addingTimeInterval(86400))
        XCTAssertEqual(ScheduleValidation.problems(once), [.untilOnOneShot])
        var limit = once
        limit.trigger = .codexLimitReset(delay: 60)
        XCTAssertEqual(ScheduleValidation.problems(limit), [.untilOnOneShot])
        limit.trigger = .codexLimitReset(delay: 60, repeats: true)
        XCTAssertEqual(ScheduleValidation.problems(limit), [])

        // A new end date is checked in full; other edits and clearing it are not, and do not move the next run.
        let old = daily(until: nil)
        var new = old
        new.until = now
        XCTAssertTrue(ScheduleValidation.needsFullCheck(old: old, new: new))
        XCTAssertFalse(ScheduleValidation.rearms(old: old, new: new))
        XCTAssertFalse(ScheduleValidation.needsFullCheck(old: new, new: old))
        var renamed = new
        renamed.name = "Other"
        XCTAssertFalse(ScheduleValidation.needsFullCheck(old: new, new: renamed))
        XCTAssertTrue(ScheduleProblem.untilInPast.english.hasPrefix("the end date has already passed"))
    }
}
