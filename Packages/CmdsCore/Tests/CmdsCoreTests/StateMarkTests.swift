import XCTest
@testable import CmdsCore

/// One mark for a state, everywhere (#1364).
final class StateMarkTests: XCTestCase {
    func testOrangeIsOnlyForAQuestion() {
        XCTAssertEqual(StateMark.allCases.filter { $0.ink == .orange }, [.question])
        XCTAssertEqual(StateMark.allCases.filter { $0.ink == .red }, [.failure])
    }

    func testEachStateHasItsOwnShape() {
        XCTAssertEqual(Set(StateMark.allCases.map(\.symbol)).count, StateMark.allCases.count)
    }

    func testTheMarkOfAWorkspace() {
        XCTAssertNil(StateMark.of(calls: [], activity: nil))
        XCTAssertEqual(StateMark.of(calls: [], activity: .asks), .question)
        XCTAssertEqual(StateMark.of(calls: [.finished], activity: .asks), .question)
        XCTAssertEqual(StateMark.of(calls: [.finished, .question], activity: .working), .question)
        XCTAssertEqual(StateMark.of(calls: [.notice, .failure], activity: .idle), .failure)
        XCTAssertEqual(StateMark.of(calls: [.finished], activity: .idle), .finished)
        // Something finished beside a working agent is still to be seen.
        XCTAssertEqual(StateMark.of(calls: [.finished], activity: .working), .finished)
        XCTAssertEqual(StateMark.of(calls: [.notice], activity: nil), .notice)
        XCTAssertEqual(StateMark.of(calls: [], activity: .working), .working)
        XCTAssertEqual(StateMark.of(calls: [], activity: .failing), .failure)
        XCTAssertEqual(StateMark.of(calls: [], activity: .idle), .idle)
        XCTAssertEqual(StateMark.of(calls: [], activity: .stopped), .stopped)
    }

    func testOnlyAQuestionNeedsThePerson() {
        for mark in StateMark.allCases {
            let summary = MenuBarSummary([MenuBarSummary.Entry(id: "w", mark: mark)])
            XCTAssertEqual(summary.needingUserCount, mark == .question ? 1 : 0, "\(mark)")
            XCTAssertEqual(summary.workingCount, mark == .working ? 1 : 0, "\(mark)")
            XCTAssertEqual(summary.entries.count, 1)
        }
    }

    func testAWidgetKeepsTheNewStates() throws {
        for state in MenuBarSummary.State.allCases {
            XCTAssertEqual(try JSONDecoder().decode([MenuBarSummary.State].self, from: JSONEncoder().encode([state])), [state])
        }
    }
}
