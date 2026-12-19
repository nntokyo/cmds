import XCTest
@testable import CmdsCore

final class ChatTurnClockTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    func testCountsFromThePromptOfATurnSeenMidway() {
        // A chat opened (or shown again) during a turn: from its prompt, not from when it was seen.
        let clock = ChatTurnClock()
        clock.sawWorking(at: at(600))
        XCTAssertEqual(clock.start(transcript: nil, trusted: false, prompt: at(0), now: at(600)), at(0))
    }

    func testAnotherViewGoesOnCounting() {
        // The pane keeps the clock: a view made again finds the same start.
        let clock = ChatTurnClock()
        clock.sawRest(at: at(-8))
        clock.sawRest(at: at(-5))
        clock.sawWorking(at: at(1))
        XCTAssertEqual(clock.start(transcript: nil, trusted: false, prompt: at(0), now: at(300)), at(0))
        clock.sawWorking(at: at(300))
        XCTAssertEqual(clock.start(transcript: nil, trusted: false, prompt: at(0), now: at(301)), at(0))
    }

    func testANewTurnBegunUnseenCountsFromItsPrompt() {
        // Turn A seen at 0, the window hidden while A ends and B is sent at 40 min: B counts from its prompt.
        let clock = ChatTurnClock()
        clock.sawRest(at: at(-4))
        clock.sawRest(at: at(-1))
        clock.sawWorking(at: at(0))
        XCTAssertEqual(clock.start(transcript: nil, trusted: false, prompt: at(2400), now: at(2520)), at(2400))
    }

    func testATurnWithoutAPromptCountsFromWhenItWasSeen() {
        // The prompt before the last rest belongs to an earlier turn.
        let clock = ChatTurnClock()
        for second in 96...100 { clock.sawRest(at: at(TimeInterval(second))) }
        clock.sawWorking(at: at(200))
        XCTAssertEqual(clock.start(transcript: nil, trusted: false, prompt: at(50), now: at(230)), at(200))
    }

    func testRestClearsTheTurnAndAPromptAheadOfNowIsNotUsed() {
        let clock = ChatTurnClock()
        clock.sawWorking(at: at(0))
        for second in 6...10 { clock.sawRest(at: at(TimeInterval(second))) }
        XCTAssertNil(clock.workingSeenAt)
        clock.sawWorking(at: at(20))
        XCTAssertEqual(clock.start(transcript: nil, trusted: false, prompt: at(500), now: at(30)), at(20))
        XCTAssertEqual(clock.start(transcript: nil, trusted: false, prompt: nil, now: at(30)), at(20))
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
        XCTAssertEqual(clock.start(transcript: nil, trusted: false, prompt: at(0), now: at(20)), at(0))
        // Long enough, it is rest.
        clock.sawRest(at: at(30))
        clock.sawRest(at: at(33))
        XCTAssertEqual(clock.restSeenAt, at(33))
    }

    func testRestAfterAGapWaitsAgain() {
        // No chat view looked from 1 to 100: the first sight of rest is not the end of the wait.
        let clock = ChatTurnClock()
        clock.sawWorking(at: at(0))
        clock.sawRest(at: at(1))
        clock.sawRest(at: at(100))
        XCTAssertNotNil(clock.workingSeenAt)
        XCTAssertGreaterThan(100 - 1, ChatTurnClock.gapTime)
        clock.sawRest(at: at(101))
        clock.sawRest(at: at(103))
        XCTAssertEqual(clock.restSeenAt, at(103))
    }

    func testTheNewestUsableStartWins() {
        // The transcript's turn start (a notification at 300) after an older prompt; neither after the last rest.
        let clock = ChatTurnClock()
        for second in 0...3 { clock.sawRest(at: at(TimeInterval(100 + second))) }
        clock.sawWorking(at: at(400))
        XCTAssertEqual(clock.start(transcript: at(300), trusted: false, prompt: at(50), now: at(420)), at(300))
        XCTAssertEqual(clock.start(transcript: at(80), trusted: false, prompt: at(50), now: at(420)), at(400))
        XCTAssertEqual(clock.start(transcript: nil, trusted: false, prompt: nil, now: at(420)), at(400))
        // A transcript that marks turn ends gives the running turn's own start, whatever was seen.
        XCTAssertEqual(clock.start(transcript: at(80), trusted: true, prompt: nil, now: at(420)), at(80))
    }

    func testAPromptJustBeforeTheLastRestCounts() {
        // Sent at 100.0; the view still saw rest at 100.5 (the screen had not shown the work yet).
        let clock = ChatTurnClock()
        for tick in 0...4 { clock.sawRest(at: at(96.5 + Double(tick))) }
        clock.sawWorking(at: at(102))
        XCTAssertEqual(clock.start(transcript: nil, trusted: false, prompt: at(100), now: at(200)), at(100))
    }

    func testALateTickIsNotAGap() {
        // 3.05 s between two looks (a busy main thread): still the same wait for rest.
        let clock = ChatTurnClock()
        clock.sawWorking(at: at(0))
        clock.sawRest(at: at(1))
        clock.sawRest(at: at(4.05))
        XCTAssertEqual(clock.restSeenAt, at(4.05))
    }

    func testTheTranscriptsEndIsRestAtOnce() {
        let clock = ChatTurnClock()
        clock.sawWorking(at: at(0))
        clock.sawTurnEnded(at: at(30))
        XCTAssertNil(clock.workingSeenAt)
        XCTAssertEqual(clock.restSeenAt, at(30))
    }
}
