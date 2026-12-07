import XCTest
@testable import CmdsCore

final class AssistantSpeechGateTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func at(_ seconds: Double) -> Date { t0.addingTimeInterval(seconds) }

    func testOpensWhenSpeechBeginsAndClosesAfterTheHangover() {
        var gate = AssistantSpeechGate()
        XCTAssertNil(gate.update(began: false, active: true, now: t0))  // loud, but speech has not begun
        XCTAssertFalse(gate.isOpen)
        XCTAssertEqual(gate.update(began: true, active: true, now: t0), .open)
        XCTAssertTrue(gate.isOpen)
        // Still speaking, then the quiet after it: open until the hangover has passed.
        XCTAssertNil(gate.update(began: false, active: true, now: at(2)))
        XCTAssertNil(gate.update(began: false, active: false, now: at(3.5)))
        XCTAssertEqual(gate.update(began: false, active: false, now: at(3.7)), .close)
        XCTAssertFalse(gate.isOpen)
        XCTAssertNil(gate.update(began: false, active: true, now: at(5)))
    }

    func testANewUtteranceInsideTheHangoverKeepsItOpen() {
        var gate = AssistantSpeechGate()
        _ = gate.update(began: true, active: true, now: t0)
        XCTAssertNil(gate.update(began: true, active: true, now: at(1)))
        XCTAssertNil(gate.update(began: false, active: false, now: at(2.5)))
        XCTAssertEqual(gate.update(began: false, active: false, now: at(2.7)), .close)
    }

    func testSoftSpeechAfterAFinalKeepsItOpen() {
        var gate = AssistantSpeechGate()
        _ = gate.update(began: true, active: true, now: t0)
        // A final came at 1 s; softer speech goes on (above the continue level, below the begin level) until 4 s.
        for tenth in stride(from: 10, through: 40, by: 5) {
            XCTAssertNil(gate.update(began: false, active: true, now: at(Double(tenth) / 10)))
        }
        XCTAssertNil(gate.update(began: false, active: false, now: at(5.5)))
        XCTAssertEqual(gate.update(began: false, active: false, now: at(5.7)), .close)
    }

    func testHangoverOutlastsTheEndOfAnUtterance() {
        XCTAssertGreaterThan(AssistantSpeechGate.hangover, AssistantEndpoint.quiet + 0.5)
        XCTAssertGreaterThan(AssistantSpeechGate.preRoll, Double(AssistantEndpoint.sustain) * 0.043 + 0.2)
    }

    func testResetAndShare() {
        var gate = AssistantSpeechGate()
        _ = gate.update(began: true, active: true, now: t0)
        gate.reset()
        XCTAssertFalse(gate.isOpen)
        XCTAssertEqual(AssistantSpeechGate.share(fed: 3, heard: 12), 0.25)
        XCTAssertEqual(AssistantSpeechGate.share(fed: 3, heard: 0), 0)
        XCTAssertEqual(AssistantSpeechGate.share(fed: 13, heard: 12), 1)
    }
}
