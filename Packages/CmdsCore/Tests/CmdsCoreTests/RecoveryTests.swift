@testable import CmdsCore
import XCTest

/// The carry-on recovery rule (#838 phase 3, #904).
final class RecoveryTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000_000)
    private let claude = Recovery.Pane(kind: .claude, local: true, queued: 0, sinceTyping: nil)

    func testAnswersAnApiOrNetworkErrorOnceAfterThreeMinutes() {
        var track = Recovery.Track()
        Recovery.observe(&track, error: .network, now: start)
        XCTAssertFalse(Recovery.shouldAnswer(track, pane: claude, now: start.addingTimeInterval(179)))
        let due = start.addingTimeInterval(180)
        Recovery.observe(&track, error: .network, now: due)
        XCTAssertTrue(Recovery.shouldAnswer(track, pane: claude, now: due))
        Recovery.answered(&track, at: due)
        // The same error: not again.
        Recovery.observe(&track, error: .network, now: due.addingTimeInterval(600))
        XCTAssertFalse(Recovery.shouldAnswer(track, pane: claude, now: due.addingTimeInterval(600)))
        // It cleared (the agent went on), then a new error: answered again after its own three minutes.
        Recovery.observe(&track, error: nil, now: due.addingTimeInterval(700))
        Recovery.observe(&track, error: .api, now: due.addingTimeInterval(800))
        XCTAssertFalse(Recovery.shouldAnswer(track, pane: claude, now: due.addingTimeInterval(900)))
        XCTAssertTrue(Recovery.shouldAnswer(track, pane: claude, now: due.addingTimeInterval(980)))
    }

    func testAnotherAgentProcessIsAnotherError() {
        var track = Recovery.Track()
        Recovery.observe(&track, error: .api, process: 10, now: start)
        let due = start.addingTimeInterval(200)
        Recovery.observe(&track, error: .api, process: 10, now: due)
        Recovery.answered(&track, at: due)
        Recovery.observe(&track, error: .api, process: 11, now: due.addingTimeInterval(30))
        XCTAssertFalse(track.answered)
        XCTAssertEqual(track.errorSince, due.addingTimeInterval(30))
    }

    func testOldScreensAndFreshProcessesAreNotAnswered() {
        XCTAssertNil(Recovery.errorOnScreen(.api, inputBox: .missing), "scrolled back: the rows are history")
        XCTAssertEqual(Recovery.errorOnScreen(.api, inputBox: .empty), .api)
        XCTAssertNil(Recovery.errorOnScreen(.network, inputBox: .empty, working: true), "it repeats the request itself (#1481)")
        var track = Recovery.Track()
        Recovery.observe(&track, error: .network, now: start)
        var pane = claude
        pane.workedSinceStart = false
        XCTAssertFalse(Recovery.shouldAnswer(track, pane: pane, now: start.addingTimeInterval(600)))
    }

    func testLoginLimitAndExitAreNotAnswered() {
        for kind in [TurnError.Kind.login, .limit, .exit] {
            var track = Recovery.Track()
            Recovery.observe(&track, error: kind, now: start)
            XCTAssertNil(track.errorSince, kind.rawValue)
            XCTAssertFalse(Recovery.shouldAnswer(track, pane: claude, now: start.addingTimeInterval(3600)))
        }
        XCTAssertTrue(Recovery.answers(.api))
        XCTAssertTrue(Recovery.answers(.network))
    }

    func testOnlyLocalClaudePanesWithNothingQueuedAndNoRecentTyping() {
        var track = Recovery.Track()
        Recovery.observe(&track, error: .api, now: start)
        let now = start.addingTimeInterval(300)
        XCTAssertTrue(Recovery.shouldAnswer(track, pane: claude, now: now))
        var pane = claude
        pane.kind = .codex
        XCTAssertFalse(Recovery.shouldAnswer(track, pane: pane, now: now))
        pane = claude
        pane.local = false
        XCTAssertFalse(Recovery.shouldAnswer(track, pane: pane, now: now))
        pane = claude
        pane.queued = 1
        XCTAssertFalse(Recovery.shouldAnswer(track, pane: pane, now: now))
        pane = claude
        pane.sinceTyping = 60
        XCTAssertFalse(Recovery.shouldAnswer(track, pane: pane, now: now))
        pane.sinceTyping = 180
        XCTAssertTrue(Recovery.shouldAnswer(track, pane: pane, now: now))
    }

    func testAtMostThreeLinesAnHour() {
        var track = Recovery.Track()
        var now = start
        for _ in 0..<3 {
            Recovery.observe(&track, error: .network, now: now)
            now = now.addingTimeInterval(180)
            Recovery.observe(&track, error: .network, now: now)
            XCTAssertTrue(Recovery.shouldAnswer(track, pane: claude, now: now))
            Recovery.answered(&track, at: now)
            now = now.addingTimeInterval(60)
            Recovery.observe(&track, error: nil, now: now)
        }
        Recovery.observe(&track, error: .network, now: now)
        now = now.addingTimeInterval(180)
        Recovery.observe(&track, error: .network, now: now)
        XCTAssertFalse(Recovery.shouldAnswer(track, pane: claude, now: now))
        // An hour after the first line, one may go again.
        let later = start.addingTimeInterval(180 + 3600)
        Recovery.observe(&track, error: .network, now: later)
        XCTAssertTrue(Recovery.shouldAnswer(track, pane: claude, now: later))
    }
}
