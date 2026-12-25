import XCTest
@testable import CmdsCore

final class InputBoxWaitTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    func testToldOnceAfterTheDelay() {
        var wait = InputBoxWait()
        XCTAssertEqual(wait.step(missing: true, at: at(0)), .nothing)
        XCTAssertEqual(wait.step(missing: true, at: at(InputBoxWait.delay - 1)), .nothing)
        XCTAssertEqual(wait.step(missing: true, at: at(InputBoxWait.delay)), .tell)
        XCTAssertEqual(wait.step(missing: true, at: at(InputBoxWait.delay + 2)), .show)
    }

    func testABoxInBetweenStartsTheDelayAgain() {
        var wait = InputBoxWait()
        _ = wait.step(missing: true, at: at(0))
        XCTAssertEqual(wait.step(missing: false, at: at(100)), .nothing)
        XCTAssertEqual(wait.step(missing: true, at: at(InputBoxWait.delay)), .nothing)
        XCTAssertEqual(wait.step(missing: true, at: at(2 * InputBoxWait.delay)), .tell)
    }

    /// The endless case: a box that comes and goes for hours is told once.
    func testComingAndGoingIsNotToldAgain() {
        var wait = InputBoxWait(), told = 0
        for second in stride(from: 0.0, to: 6 * 3600, by: 2) {
            let missing = Int(second / 600) % 2 == 0
            if wait.step(missing: missing, at: at(second)) == .tell { told += 1 }
        }
        XCTAssertEqual(told, 1)
    }

    func testTheBarGoesWithTheBoxAndStaysAwayOnceClosed() {
        var wait = InputBoxWait()
        _ = wait.step(missing: true, at: at(0))
        _ = wait.step(missing: true, at: at(InputBoxWait.delay))
        XCTAssertEqual(wait.step(missing: false, at: at(200)), .hide)
        XCTAssertEqual(wait.step(missing: true, at: at(202)), .show)
        wait.dismiss()
        XCTAssertEqual(wait.step(missing: true, at: at(204)), .nothing)
    }

    func testAWaitDaysLaterIsNewAlsoAfterDismiss() {
        var wait = InputBoxWait()
        _ = wait.step(missing: true, at: at(0))
        _ = wait.step(missing: true, at: at(200))
        wait.dismiss()
        XCTAssertEqual(wait.step(missing: false, at: at(202)), .hide)
        XCTAssertEqual(wait.step(missing: true, at: at(200 + InputBoxWait.forgottenAfter - 1)), .nothing)
        _ = wait.step(missing: false, at: at(201 + InputBoxWait.forgottenAfter))
        let later = 200 + 2 * InputBoxWait.forgottenAfter
        XCTAssertEqual(wait.step(missing: true, at: at(later)), .nothing)
        XCTAssertEqual(wait.step(missing: true, at: at(later + InputBoxWait.delay)), .tell)
    }

    /// The Mac slept through a wait: the same one, whose bar still goes away.
    func testALongSleepDuringAWait() {
        var wait = InputBoxWait()
        _ = wait.step(missing: true, at: at(0))
        _ = wait.step(missing: true, at: at(200))
        XCTAssertEqual(wait.step(missing: true, at: at(200 + InputBoxWait.forgottenAfter)), .show)
        XCTAssertEqual(wait.step(missing: false, at: at(202 + InputBoxWait.forgottenAfter)), .hide)
    }

    func testAWaitOfDaysIsToldOnce() {
        var wait = InputBoxWait()
        let told = stride(from: 0.0, to: 5 * 86400, by: 60).filter { wait.step(missing: true, at: at($0)) == .tell }.count
        XCTAssertEqual(told, 1)
    }

    func testAClockSetBack() {
        var wait = InputBoxWait()
        _ = wait.step(missing: true, at: at(1000))
        XCTAssertEqual(wait.step(missing: true, at: at(0)), .nothing)
        XCTAssertEqual(wait.step(missing: true, at: at(InputBoxWait.delay)), .tell)
    }

    // MARK: Every pane

    /// The panes told about while `waiter`'s text comes and goes every ten minutes, as cmds' own lines do.
    func testTextPutInAgainAndAgainIsToldOnceUntilSomeIsTyped() {
        var waits = InputBoxWaits(), told = 0
        for second in stride(from: 0.0, to: 6 * 3600, by: 2) {
            let panes: Set<String> = Int(second / 600) % 2 == 0 ? ["p1"] : []
            told += waits.step(missing: panes, for: .queue, at: at(second)) { _ in true }.filter { $0.step == .tell }.count
        }
        XCTAssertEqual(told, 1)
        XCTAssertTrue(waits.typed("p1"))
        XCTAssertFalse(waits.typed("p1"))
        _ = waits.step(missing: ["p1"], for: .queue, at: at(30000)) { _ in true }
        XCTAssertEqual(waits.step(missing: ["p1"], for: .queue, at: at(30000 + InputBoxWait.delay)) { _ in true }.map(\.step), [.tell])
    }

    func testTheBarStaysWhileOneOfTheTwoWaits() {
        var waits = InputBoxWaits()
        _ = waits.step(missing: ["p1"], for: .queue, at: at(0)) { _ in true }
        _ = waits.step(missing: ["p1"], for: .schedule, at: at(0)) { _ in true }
        XCTAssertEqual(waits.step(missing: ["p1"], for: .queue, at: at(200)) { _ in true }.map(\.step), [.tell])
        XCTAssertEqual(waits.step(missing: [], for: .queue, at: at(202)) { _ in true }.map(\.step), [.show])
        XCTAssertFalse(waits.waits(.queue, for: "p1"))
        XCTAssertTrue(waits.waits(.schedule, for: "p1"))
        XCTAssertEqual(waits.step(missing: [], for: .schedule, at: at(204)) { _ in true }.map(\.step), [.hide])
        XCTAssertTrue(waits.step(missing: [], for: .schedule, at: at(206)) { _ in true }.isEmpty)
    }

    func testAClosedPaneIsForgotten() {
        var waits = InputBoxWaits()
        _ = waits.step(missing: ["p1"], for: .queue, at: at(0)) { _ in true }
        XCTAssertTrue(waits.step(missing: ["p1"], for: .queue, at: at(200)) { _ in false }.isEmpty)
        XCTAssertFalse(waits.typed("p1"))
    }

    func testOneLook() {
        var o = ScheduleRunTiming.Observation()
        o.foreground = .agent
        o.agent = .claude
        o.inputBoxMissing = true
        XCTAssertTrue(InputBoxWait.isMissing(o, before: false))
        var other = o
        other.paneAccountLimited = true
        XCTAssertFalse(InputBoxWait.isMissing(other, before: true), "the limit keeps it back")
        other = o
        other.activity = .needsInput
        XCTAssertFalse(InputBoxWait.isMissing(other, before: true), "the agent has asked the person itself")
        other = o
        other.activity = .busy
        XCTAssertFalse(InputBoxWait.isMissing(other, before: true))
        other = o
        other.inputBoxMissing = false
        XCTAssertFalse(InputBoxWait.isMissing(other, before: true))
        other.foreground = .unknown
        other.lateFor = 1
        XCTAssertTrue(InputBoxWait.isMissing(other, before: true), "a late look tells nothing")
        XCTAssertFalse(InputBoxWait.isMissing(other, before: false))
        other.paneExists = false
        XCTAssertFalse(InputBoxWait.isMissing(other, before: true))
    }
}
