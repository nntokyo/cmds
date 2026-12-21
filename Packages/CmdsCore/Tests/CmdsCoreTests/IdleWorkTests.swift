import XCTest
@testable import CmdsCore

/// #1158: the rules that let cmds skip work while nothing changed or nobody looks.
final class IdleWorkTests: XCTestCase {
    private typealias Reuse = ScreenReuse<Int>

    func testScreenReusedOnlyAfterTwoIdenticalSettledReads() {
        var reuse = Reuse()
        let output: TimeInterval = 100
        XCTAssertFalse(reuse.reuses(key: 1, outputAt: output, now: 101))
        reuse.noteRead(key: 1, outputAt: output, now: 101, sameAsLast: false)
        // One settled read is not enough.
        XCTAssertFalse(reuse.reuses(key: 1, outputAt: output, now: 101.5))
        reuse.noteRead(key: 1, outputAt: output, now: 101.5, sameAsLast: true)
        XCTAssertTrue(reuse.reuses(key: 1, outputAt: output, now: 102))
    }

    func testReadsWithinSettleDoNotCount() {
        var reuse = Reuse()
        let output: TimeInterval = 100
        reuse.noteRead(key: 1, outputAt: output, now: 100.1, sameAsLast: false)
        reuse.noteRead(key: 1, outputAt: output, now: 100.3, sameAsLast: true)
        XCTAssertFalse(reuse.reuses(key: 1, outputAt: output, now: 100.4))
        // The first read after settle still needs a second one like it.
        reuse.noteRead(key: 1, outputAt: output, now: 100.6, sameAsLast: true)
        XCTAssertFalse(reuse.reuses(key: 1, outputAt: output, now: 100.7))
        reuse.noteRead(key: 1, outputAt: output, now: 101.6, sameAsLast: true)
        XCTAssertTrue(reuse.reuses(key: 1, outputAt: output, now: 101.7))
    }

    func testDifferentReadsAreNotStable() {
        var reuse = Reuse()
        reuse.noteRead(key: 1, outputAt: 0, now: 10, sameAsLast: false)
        reuse.noteRead(key: 1, outputAt: 0, now: 11, sameAsLast: false)
        XCTAssertFalse(reuse.reuses(key: 1, outputAt: 0, now: 11.5))
    }

    func testMaxAgeClockBackwardsAndKeyChange() {
        var reuse = Reuse()
        reuse.noteRead(key: 1, outputAt: 0, now: 10, sameAsLast: false)
        reuse.noteRead(key: 1, outputAt: 0, now: 11, sameAsLast: true)
        XCTAssertTrue(reuse.reuses(key: 1, outputAt: 0, now: 12.9))
        XCTAssertFalse(reuse.reuses(key: 1, outputAt: 0, now: 11 + Reuse.maxAge))
        XCTAssertFalse(reuse.reuses(key: 1, outputAt: 0, now: 10.5), "the clock went back")
        XCTAssertFalse(reuse.reuses(key: 2, outputAt: 0, now: 11.5), "new output, grid or cursor")
        // A read under a new key starts over.
        reuse.noteRead(key: 2, outputAt: 0, now: 12, sameAsLast: true)
        XCTAssertFalse(reuse.reuses(key: 2, outputAt: 0, now: 12.5))
        reuse.noteRead(key: 2, outputAt: 0, now: 13, sameAsLast: true)
        XCTAssertTrue(reuse.reuses(key: 2, outputAt: 0, now: 13.5))
        reuse.reset()
        XCTAssertFalse(reuse.reuses(key: 2, outputAt: 0, now: 13.5))
    }

    func testScanPace() {
        XCTAssertTrue(ScanPace.due(watched: true, sinceLastScan: 0.5))
        XCTAssertFalse(ScanPace.due(watched: false, sinceLastScan: 2))
        XCTAssertFalse(ScanPace.due(watched: false, sinceLastScan: 4.9))
        // The third 2 s tick (timer slack allowed).
        XCTAssertTrue(ScanPace.due(watched: false, sinceLastScan: 5.6))
        XCTAssertTrue(ScanPace.due(watched: false, sinceLastScan: 6))
    }

    func testMemo() {
        var memo = Memo<Int, String>()
        var made = 0
        XCTAssertEqual(memo.value(for: 1) { made += 1; return "a" }, "a")
        XCTAssertEqual(memo.value(for: 1) { made += 1; return "b" }, "a")
        XCTAssertEqual(memo.value(for: 2) { made += 1; return "c" }, "c")
        XCTAssertEqual(made, 2)
    }

    func testLimitLinesClockChangesWithWhatIsShown() {
        let now = Date(timeIntervalSince1970: 1_793_250_000)
        let limit = UsageLimit(id: UsageLimit.fiveHour, usedPercent: 40, resetsAt: now.addingTimeInterval(3 * 3600 + 30),
                               windowMinutes: 300)
        let key = AgentFormat.limitLinesClock([limit], now: now)
        XCTAssertEqual(AgentFormat.limitLinesClock([limit], now: now.addingTimeInterval(20)), key, "same minute to the reset")
        XCTAssertNotEqual(AgentFormat.limitLinesClock([limit], now: now.addingTimeInterval(40)), key, "a minute less")
        let soon = UsageLimit(id: UsageLimit.fiveHour, usedPercent: 99, resetsAt: now.addingTimeInterval(42), windowMinutes: 300)
        XCTAssertNotEqual(AgentFormat.limitLinesClock([soon], now: now), AgentFormat.limitLinesClock([soon], now: now.addingTimeInterval(1)),
                          "seconds under a minute")
        // The lines themselves follow the key: equal keys, equal lines.
        XCTAssertEqual(AgentFormat.limitLines([limit], now: now), AgentFormat.limitLines([limit], now: now.addingTimeInterval(20)))
    }

    func testDateFormatterCacheKeepsLocalesAndZonesApart() {
        let date = Date(timeIntervalSince1970: 1_793_250_000) // a Friday
        func text(_ locale: String, _ zone: String) -> String {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: zone)!
            let strings = AgentFormat.Strings(locale: Locale(identifier: locale)) { $0.english }
            return AgentFormat.resetTime(date, now: date.addingTimeInterval(-3 * 86400), calendar: calendar, strings: strings)
        }
        let english = text("en_US", "UTC")
        let japanese = text("ja_JP", "Asia/Tokyo")
        XCTAssertNotEqual(english, japanese)
        XCTAssertEqual(text("en_US", "UTC"), english, "the first formatter again, not the last one used")
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        var tokyo = utc
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        XCTAssertNotEqual(DateFormatterCache.key(format: "HH:mm", locale: Locale(identifier: "en_US"), calendar: utc),
                          DateFormatterCache.key(format: "HH:mm", locale: Locale(identifier: "en_US"), calendar: tokyo))
        XCTAssertNotEqual(DateFormatterCache.key(format: "HH:mm", locale: Locale(identifier: "en_US"), calendar: utc),
                          DateFormatterCache.key(format: "HH:mm", locale: Locale(identifier: "ja_JP"), calendar: utc))
    }
}

/// #1158: Codex hook events parked until a metadata scan finds their pane.
final class CodexHookParkingTests: XCTestCase {
    private func hook(_ event: String, session: String? = "s1", cwd: String = "/w", at: TimeInterval) -> CodexHookParking.Parked {
        var input = ["hook_event_name": event, "cwd": cwd]
        if let session { input["session_id"] = session }
        let payload = CodexHook.payload(fromHookInput: try! JSONSerialization.data(withJSONObject: input))!
        return CodexHookParking.Parked(envPane: nil, payload: payload, at: at)
    }

    func testReplayKeepsTheLastEventPerPane() {
        var parking = CodexHookParking()
        parking.park(hook("PermissionRequest", at: 0))
        parking.park(hook("UserPromptSubmit", at: 1))
        parking.park(hook("Stop", session: "s2", cwd: "/v", at: 1.5))
        let applied = parking.replay(now: 2) { $0.payload.sessionID == "s1" ? "p1" : "p2" }
        XCTAssertEqual(applied.map(\.pane), ["p1", "p2"])
        XCTAssertEqual(applied.first?.hook.payload.event, .working, "the answered question is not raised")
        XCTAssertTrue(parking.parked.isEmpty)
    }

    func testUnmatchedSessionIsDroppedAfterTwoScansAndIgnoredForAWhile() {
        var parking = CodexHookParking()
        parking.park(hook("Stop", at: 0))
        XCTAssertTrue(parking.replay(now: 1) { _ in nil }.isEmpty)
        XCTAssertEqual(parking.parked.count, 1, "the scan in flight may predate its Codex")
        XCTAssertTrue(parking.replay(now: 3) { _ in nil }.isEmpty)
        XCTAssertTrue(parking.parked.isEmpty)
        // Later events of that session and folder: dropped, no scan.
        XCTAssertFalse(parking.park(hook("Stop", at: 4)))
        // Another session is parked as usual; the first one again after `life`.
        XCTAssertTrue(parking.park(hook("Stop", session: "s3", at: 5)))
        XCTAssertTrue(parking.park(hook("Stop", at: 3 + CodexHookParking.life + 0.1)))
    }

    func testParkedEventNeedsItsPaneForALoneFolderMatch() {
        let panes = [CodexHook.Pane(paneID: "new", cwd: "/w", sessionID: nil)]
        XCTAssertEqual(CodexHook.targetPane(sessionID: "s1", cwd: "/w", envPane: nil, panes: panes), "new")
        XCTAssertNil(CodexHook.targetPane(sessionID: "s1", cwd: "/w", envPane: nil, panes: panes, loneCandidate: false))
        XCTAssertEqual(CodexHook.targetPane(sessionID: "s1", cwd: "/w", envPane: "new", panes: panes, loneCandidate: false), "new")
    }
}
