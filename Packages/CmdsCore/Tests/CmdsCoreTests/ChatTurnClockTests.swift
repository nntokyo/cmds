import XCTest
@testable import CmdsCore

final class ChatTurnClockTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    func testCountsFromThePromptOfATurnSeenMidway() {
        // A chat opened (or shown again) during a turn: from its prompt, not from when it was seen.
        let clock = ChatTurnClock()
        clock.sawWorking(at: at(600))
        XCTAssertEqual(clock.start(newestPrompt: at(0), now: at(600)), at(0))
    }

    func testAnotherViewGoesOnCounting() {
        // The pane keeps the clock: a view made again finds the same start.
        let clock = ChatTurnClock()
        clock.sawRest(at: at(-8))
        clock.sawRest(at: at(-5))
        clock.sawWorking(at: at(1))
        XCTAssertEqual(clock.start(newestPrompt: at(0), now: at(300)), at(0))
        clock.sawWorking(at: at(300))
        XCTAssertEqual(clock.start(newestPrompt: at(0), now: at(301)), at(0))
    }

    func testANewTurnBegunUnseenCountsFromItsPrompt() {
        // Turn A seen at 0, the window hidden while A ends and B is sent at 40 min: B counts from its prompt.
        let clock = ChatTurnClock()
        clock.sawRest(at: at(-4))
        clock.sawRest(at: at(-1))
        clock.sawWorking(at: at(0))
        XCTAssertEqual(clock.start(newestPrompt: at(2400), now: at(2520)), at(2400))
    }

    func testATurnWithoutAPromptCountsFromWhenItWasSeen() {
        // The prompt before the last rest belongs to an earlier turn.
        let clock = ChatTurnClock()
        clock.sawRest(at: at(96))
        clock.sawRest(at: at(100))
        clock.sawWorking(at: at(200))
        XCTAssertEqual(clock.start(newestPrompt: at(50), now: at(230)), at(200))
    }

    func testRestClearsTheTurnAndAPromptAheadOfNowIsNotUsed() {
        let clock = ChatTurnClock()
        clock.sawWorking(at: at(0))
        clock.sawRest(at: at(6))
        clock.sawRest(at: at(10))
        XCTAssertNil(clock.workingSeenAt)
        clock.sawWorking(at: at(20))
        XCTAssertEqual(clock.start(newestPrompt: at(500), now: at(30)), at(20))
        XCTAssertEqual(clock.start(newestPrompt: nil, now: at(30)), at(20))
    }

    func testAMomentWithoutTheWorkingLineIsNotRest() {
        // Mid-turn the working line is missing for a second (or a new view has not applied the state yet): the turn
        // goes on counting from its prompt.
        let clock = ChatTurnClock()
        clock.sawWorking(at: at(1))
        clock.sawRest(at: at(10))
        clock.sawRest(at: at(11))
        clock.sawWorking(at: at(12))
        XCTAssertNil(clock.restSeenAt)
        XCTAssertEqual(clock.start(newestPrompt: at(0), now: at(20)), at(0))
        // Long enough, it is rest.
        clock.sawRest(at: at(30))
        clock.sawRest(at: at(33))
        XCTAssertEqual(clock.restSeenAt, at(33))
    }
}
