import XCTest
@testable import CmdsCore

/// What repeats by itself ends (#1209; docs/internals/architecture.md "Loops, repeats and limits"): each test plays the
/// endless case and fails when the count has no bound.
final class LoopGuardTests: XCTestCase {
    private func at(_ seconds: Double) -> Date { Date(timeIntervalSince1970: seconds) }

    /// The reloads in a day of a server that writes a file into the watched folder `delay` after each reload.
    private func reloads(delay: Double) -> Int {
        var held = ReloadGuard(), now = 0.0, count = 0
        while now < 24 * 3600, held.reloads(at: at(now)) {
            count += 1
            now += delay + BrowserWatch.debounce
        }
        return count
    }

    func testReloadsThatSetThemselvesOffEnd() {
        XCTAssertEqual(reloads(delay: 0.1), ReloadGuard.maxInARow)
        XCTAssertEqual(reloads(delay: 1.5), ReloadGuard.maxInARow)
        XCTAssertEqual(reloads(delay: 3), ReloadGuard.maxPerWindow)
        XCTAssertEqual(reloads(delay: 15), ReloadGuard.maxPerWindow)
    }

    func testAHeldPageReloadsForTheNextEdit() {
        var held = ReloadGuard()
        for i in 0..<ReloadGuard.maxInARow { XCTAssertTrue(held.reloads(at: at(Double(i) * 0.4))) }
        XCTAssertFalse(held.reloads(at: at(2)))
        XCTAssertTrue(held.isHeld)
        XCTAssertTrue(held.reloads(at: at(60)))
        XCTAssertFalse(held.isHeld)
    }

    func testABuildThatWritesForLongKeepsReloading() {
        // The debounce's ceiling: a reload every 2 s and a bit, up to the second limit; then the first after a pause.
        var held = ReloadGuard()
        for i in 0..<ReloadGuard.maxPerWindow { XCTAssertTrue(held.reloads(at: at(Double(i) * 2.1)), "\(i)") }
        XCTAssertFalse(held.reloads(at: at(64)))
        XCTAssertFalse(held.reloads(at: at(73)))
        XCTAssertTrue(held.reloads(at: at(84)))
        XCTAssertFalse(held.isHeld)
    }

    func testEditsNowAndThenAlwaysReload() {
        var held = ReloadGuard()
        for i in 0..<200 { XCTAssertTrue(held.reloads(at: at(Double(i) * 25)), "\(i)") }
    }

    func testFramesThatRedirectEachOtherStop() {
        var bounce = FrameBounce(), loads = 0
        for i in 0..<1000 where bounce.follows(i % 2, at: at(Double(i) * 2)) { loads += 1 }
        XCTAssertEqual(loads, FrameBounce.maxInARow)
        XCTAssertTrue(bounce.isHeld)
        // Half a minute of rest.
        XCTAssertTrue(bounce.follows(0, at: at(2000 + FrameBounce.window)))
        XCTAssertFalse(bounce.isHeld)
    }

    func testBrowsingInOneFrameIsAlwaysFollowed() {
        var bounce = FrameBounce()
        for i in 0..<100 { XCTAssertTrue(bounce.follows(1, at: at(Double(i)))) }
        // Now and then in another one.
        XCTAssertTrue(bounce.follows(0, at: at(101)))
        XCTAssertTrue(bounce.follows(0, at: at(102)))
        XCTAssertTrue(bounce.follows(1, at: at(103)))
    }

    func testAPageThatCrashesIsReloadedOnceAMinute() {
        var crashes = CrashReloads()
        XCTAssertTrue(crashes.reloads(at: at(0)))
        for second in stride(from: 1.0, through: 60, by: 1) { XCTAssertFalse(crashes.reloads(at: at(second))) }
        XCTAssertTrue(crashes.reloads(at: at(61)))
    }

    /// The compactions of a week; `figure`: what the agent reports so many minutes after the start.
    private func compactions(_ figure: (Int) -> Double) -> Int {
        var crossing = ContextWatch.Crossing(), typed = 0
        let pane = ContextWatch.Pane(kind: .claude, idleFor: 3600, queued: 0, sinceTyping: nil, local: true, isNoticePane: false)
        for minute in 0..<(7 * 24 * 60) {
            let now = at(Double(minute) * 60)
            ContextWatch.advance(&crossing, percent: figure(minute), threshold: 80, sessionID: "s", own: true)
            guard ContextWatch.shouldCompact(crossing, pane: pane, now: now) else { continue }
            ContextWatch.attempted(&crossing, at: now)
            ContextWatch.delivered(&crossing, at: now)
            ContextWatch.compacted(&crossing)
            typed += 1
        }
        return typed
    }

    func testCompactionsThatDoNotHelpEnd() {
        XCTAssertEqual(compactions { _ in 88 }, ContextWatch.maxAttempts)
        // A little lower now and then, not below the threshold less the hysteresis.
        XCTAssertEqual(compactions { $0 % 240 < 120 ? 88 : 74 }, ContextWatch.maxAttempts)
        // Ones that help: again at the next crossing.
        XCTAssertEqual(compactions { $0 % 1440 < 60 ? 88 : 20 }, 7)
    }

    /// An outage of a week in which the error is gone for a minute in every five.
    func testCarryOnLinesInALongOutageEnd() {
        var track = Recovery.Track(), typed = 0
        let pane = Recovery.Pane(kind: .claude, local: true, queued: 0, sinceTyping: nil)
        func run(_ minutes: Range<Int>, typedAt: Date? = nil) {
            for minute in minutes {
                let now = at(Double(minute) * 60)
                Recovery.observe(&track, error: minute % 5 == 4 ? nil : .api, typedAt: typedAt, now: now)
                if Recovery.shouldAnswer(track, pane: pane, now: now) {
                    Recovery.answered(&track, at: now)
                    typed += 1
                }
            }
        }
        run(0..<(7 * 24 * 60))
        XCTAssertEqual(typed, Recovery.maxInARow)
        // A person typed since: again.
        run(20_000..<20_600, typedAt: at(19_999 * 60))
        XCTAssertEqual(typed, 2 * Recovery.maxInARow)
        // Half an hour without an error: again.
        for minute in 30_000...30_030 { Recovery.observe(&track, error: nil, now: at(Double(minute) * 60)) }
        XCTAssertEqual(track.inARow, 0)
    }
}
