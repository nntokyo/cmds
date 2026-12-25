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

    func testAClockSetBack() {
        var wait = InputBoxWait()
        _ = wait.step(missing: true, at: at(1000))
        XCTAssertEqual(wait.step(missing: true, at: at(0)), .nothing)
        XCTAssertEqual(wait.step(missing: true, at: at(InputBoxWait.delay)), .tell)
    }
}
