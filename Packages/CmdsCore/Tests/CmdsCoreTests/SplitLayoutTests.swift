import XCTest
@testable import CmdsCore

/// Pane frames of a split tree (#1175): what the split and tab views lay out, computed without views.
final class SplitLayoutTests: XCTestCase {
    private let bounds = CGRect(x: 0, y: 0, width: 1001, height: 700)

    func testSingleLeafFillsTheBounds() {
        let frames = SplitLayout.paneFrames(SplitNode(paneID: "a"), in: bounds, gap: 1, tabBarHeight: 28)
        XCTAssertEqual(frames, ["a": bounds])
    }

    func testSplitsRoundTheFirstChildAndGiveTheRestAfterTheGap() {
        let right = SplitNode(axis: .vertical, ratio: 0.3, first: SplitNode(paneID: "b"),
                              second: SplitNode(paneID: "c"))
        let root = SplitNode(axis: .horizontal, ratio: 0.333, first: SplitNode(paneID: "a"), second: right)
        let frames = SplitLayout.paneFrames(root, in: bounds, gap: 1, tabBarHeight: 28)
        // 1000 × 0.333 = 333; the second side 667 wide from x 334. 699 × 0.3 = 209.7 → 210; 489 from y 211.
        XCTAssertEqual(frames["a"], CGRect(x: 0, y: 0, width: 333, height: 700))
        XCTAssertEqual(frames["b"], CGRect(x: 334, y: 0, width: 667, height: 210))
        XCTAssertEqual(frames["c"], CGRect(x: 334, y: 211, width: 667, height: 489))
    }

    func testBackgroundTabsTakeThePlaceUnderTheBar() {
        let root = SplitNode(axis: .horizontal, ratio: 0.5, first: SplitNode(tabs: ["a", "b"], selected: "b"),
                             second: SplitNode(paneID: "c"))
        let frames = SplitLayout.paneFrames(root, in: bounds, gap: 1, tabBarHeight: 28)
        XCTAssertEqual(frames["a"], CGRect(x: 0, y: 28, width: 500, height: 672))
        XCTAssertEqual(frames["b"], frames["a"])
        XCTAssertEqual(frames["c"], CGRect(x: 501, y: 0, width: 500, height: 700))
    }

    func testZoomedPaneFillsTheBoundsAndTheOthersKeepTheirPlace() {
        let root = SplitNode(axis: .horizontal, ratio: 0.5, first: SplitNode(tabs: ["a", "b"], selected: "a"),
                             second: SplitNode(paneID: "c"))
        let frames = SplitLayout.paneFrames(root, in: bounds, zoomedPaneID: "c", gap: 1, tabBarHeight: 28)
        XCTAssertEqual(frames["c"], bounds)
        XCTAssertEqual(frames["a"], CGRect(x: 0, y: 28, width: 500, height: 672))
        let unknown = SplitLayout.paneFrames(root, in: bounds, zoomedPaneID: "x", gap: 1, tabBarHeight: 28)
        XCTAssertEqual(unknown["c"], CGRect(x: 501, y: 0, width: 500, height: 700), "a zoomed pane not in the tree")
    }

    func testTooSmallBoundsNeverGoNegative() {
        let root = SplitNode(axis: .vertical, ratio: 0.5, first: SplitNode(tabs: ["a", "b"], selected: "a"),
                             second: SplitNode(paneID: "c"))
        let frames = SplitLayout.paneFrames(root, in: CGRect(x: 0, y: 0, width: 10, height: 0), gap: 1,
                                            tabBarHeight: 28)
        XCTAssertEqual(frames["a"]?.height, 0)
        XCTAssertEqual(frames["c"]?.height, 0)
    }
}
