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

    func testNestedSplitsKeepTheirOriginAndHalfPointsRoundAwayFromZero() {
        let bottom = SplitNode(axis: .horizontal, ratio: 0.5, first: SplitNode(paneID: "b"),
                               second: SplitNode(paneID: "c"))
        let root = SplitNode(axis: .vertical, ratio: 0.5, first: SplitNode(paneID: "a"), second: bottom)
        let frames = SplitLayout.paneFrames(root, in: bounds, gap: 1, tabBarHeight: 28)
        // 699 × 0.5 = 349.5 → 350, as `rounded()` in the split view; the second row starts at y 351.
        XCTAssertEqual(frames["a"], CGRect(x: 0, y: 0, width: 1001, height: 350))
        XCTAssertEqual(frames["b"], CGRect(x: 0, y: 351, width: 500, height: 349))
        XCTAssertEqual(frames["c"], CGRect(x: 501, y: 351, width: 500, height: 349))
    }

    func testTabGroupInTheSecondChildOfASplit() {
        let root = SplitNode(axis: .horizontal, ratio: 0.5, first: SplitNode(paneID: "a"),
                             second: SplitNode(tabs: ["b", "c"], selected: "c"))
        let frames = SplitLayout.paneFrames(root, in: bounds, gap: 1, tabBarHeight: 28)
        XCTAssertEqual(frames["b"], CGRect(x: 501, y: 28, width: 500, height: 672))
        XCTAssertEqual(frames["c"], frames["b"])
        XCTAssertEqual(SplitLayout.tabGroup(CGRect(x: 501, y: 0, width: 500, height: 700), barHeight: 28).bar,
                       CGRect(x: 501, y: 0, width: 500, height: 28))
    }

    func testRatiosZeroAndOneGiveOneSideEverything() {
        let none = SplitLayout.split(bounds, axis: .horizontal, ratio: 0, gap: 1)
        XCTAssertEqual(none.first, CGRect(x: 0, y: 0, width: 0, height: 700))
        XCTAssertEqual(none.second, CGRect(x: 1, y: 0, width: 1000, height: 700))
        let all = SplitLayout.split(bounds, axis: .vertical, ratio: 1, gap: 1)
        XCTAssertEqual(all.first, CGRect(x: 0, y: 0, width: 1001, height: 699))
        XCTAssertEqual(all.second, CGRect(x: 0, y: 700, width: 1001, height: 0))
    }

    func testZoomedBackgroundTabFillsTheBounds() {
        let root = SplitNode(axis: .horizontal, ratio: 0.5, first: SplitNode(tabs: ["a", "b"], selected: "a"),
                             second: SplitNode(paneID: "c"))
        let frames = SplitLayout.paneFrames(root, in: bounds, zoomedPaneID: "b", gap: 1, tabBarHeight: 28)
        XCTAssertEqual(frames["b"], bounds)
        XCTAssertEqual(frames["a"], CGRect(x: 0, y: 28, width: 500, height: 672))
        XCTAssertEqual(frames["c"], CGRect(x: 501, y: 0, width: 500, height: 700))
    }

    func testTooSmallBoundsNeverGoNegative() {
        let root = SplitNode(axis: .vertical, ratio: 0.5, first: SplitNode(tabs: ["a", "b"], selected: "a"),
                             second: SplitNode(paneID: "c"))
        let frames = SplitLayout.paneFrames(root, in: CGRect(x: 0, y: 0, width: 10, height: 0), gap: 1,
                                            tabBarHeight: 28)
        XCTAssertEqual(frames["a"]?.height, 0)
        XCTAssertEqual(frames["c"]?.height, 0)
    }

    // MARK: - Inputs (#1182)

    private func inputs(_ root: SplitNode, wide: String? = nil) -> [SplitLayout.Input] {
        var inputs: [SplitLayout.Input] = []
        SplitLayout.appendInputs(of: root, to: &inputs) { id in
            (CGSize(width: id == wide ? 200 : 100, height: 50), CGSize(width: 90, height: 40))
        }
        return inputs
    }

    private func tree(ratio: Double = 0.3, axis: SplitAxis = .horizontal, shown: String = "b",
                      tabs: [String] = ["b", "c"]) -> SplitNode {
        SplitNode(axis: axis, ratio: ratio, first: SplitNode(paneID: "a"),
                  second: SplitNode(tabs: tabs, selected: shown))
    }

    func testInputsAreEqualForEqualTreesAndDifferForEveryChange() {
        let size = CGSize(width: 100, height: 50), terminal = CGSize(width: 90, height: 40)
        let before = inputs(tree())
        XCTAssertEqual(before, [.split(.horizontal, ratio: 0.3), .leaf(shown: "a", tabs: 1),
                                .pane(id: "a", size: size, terminal: terminal), .leaf(shown: "b", tabs: 2),
                                .pane(id: "b", size: size, terminal: terminal),
                                .pane(id: "c", size: size, terminal: terminal)])
        XCTAssertEqual(before, inputs(tree()))
        XCTAssertNotEqual(before, inputs(tree(ratio: 0.31)))
        XCTAssertNotEqual(before, inputs(tree(axis: .vertical)))
        XCTAssertNotEqual(before, inputs(tree(shown: "c")))
        XCTAssertNotEqual(before, inputs(tree(tabs: ["b"])))
        XCTAssertNotEqual(before, inputs(tree(tabs: ["c", "b"])))
        XCTAssertNotEqual(before, inputs(tree(), wide: "c"))
    }

    func testInputsTellNestingsOfTheSamePanesApart() {
        func split(_ first: SplitNode, _ second: SplitNode) -> SplitNode {
            SplitNode(axis: .horizontal, ratio: 0.5, first: first, second: second)
        }
        let left = split(split(SplitNode(paneID: "a"), SplitNode(paneID: "b")), SplitNode(paneID: "c"))
        let right = split(SplitNode(paneID: "a"), split(SplitNode(paneID: "b"), SplitNode(paneID: "c")))
        XCTAssertNotEqual(inputs(left), inputs(right))
    }
}
