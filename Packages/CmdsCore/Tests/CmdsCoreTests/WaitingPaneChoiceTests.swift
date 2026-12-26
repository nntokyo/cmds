import XCTest
@testable import CmdsCore

/// Where a click on a workspace goes (#1355).
final class WaitingPaneChoiceTests: XCTestCase {
    private func pane(_ id: String, asks: Bool = true, since: TimeInterval? = nil) -> WaitingPaneChoice.Pane {
        .init(id: id, asks: asks, since: since.map { Date(timeIntervalSince1970: $0) })
    }

    func testThePaneThatAsks() {
        XCTAssertNil(WaitingPaneChoice.pane(of: [], focused: nil))
        XCTAssertNil(WaitingPaneChoice.pane(of: [pane("a", asks: false, since: 1), pane("b", asks: false)], focused: "b"), "finished is no question")
        XCTAssertEqual(WaitingPaneChoice.pane(of: [pane("a", asks: false, since: 1), pane("b")], focused: "a"), "b")
        XCTAssertEqual(WaitingPaneChoice.pane(of: [pane("a"), pane("b", since: 20), pane("c", since: 10)], focused: "x"), "c", "the longest wait")
        XCTAssertEqual(WaitingPaneChoice.pane(of: [pane("a"), pane("b")], focused: nil), "a")
        XCTAssertNil(WaitingPaneChoice.pane(of: [pane("a", since: 1), pane("b")], focused: "b"), "already at one that asks")
    }

    func testTheFirstPressOfANumberNeverGoesToAQuestion() {
        XCTAssertEqual(WaitingPaneChoice.numberPressed(isSelected: false, isRepeat: false), .select)
        XCTAssertEqual(WaitingPaneChoice.numberPressed(isSelected: true, isRepeat: false), .goToWaiting)
        XCTAssertEqual(WaitingPaneChoice.numberPressed(isSelected: true, isRepeat: true), .nothing, "⌘2 held down")
    }
}
