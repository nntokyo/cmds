import XCTest
@testable import CmdsCore

/// The menu bar item's workspace list and badge counts (#95).
final class MenuBarSummaryTests: XCTestCase {
    private func entry(_ id: String, needsUser: Bool = false, _ activity: MenuBarSummary.State? = nil) -> MenuBarSummary.Entry {
        MenuBarSummary.Entry(id: id, needsUser: needsUser, activity: activity)
    }

    func testWorkspacesWithoutAnAgentAreLeftOut() {
        let summary = MenuBarSummary([entry("w1"), entry("w2", .idle)])
        XCTAssertEqual(summary.entries.map(\.id), ["w2"])
        XCTAssertEqual(summary.needingUserCount, 0)
        XCTAssertEqual(summary.workingCount, 0)
    }

    func testMenuOrderIsByStateThenSidebarOrder() {
        let summary = MenuBarSummary([
            entry("w1", .working), entry("w2", needsUser: true, .idle), entry("w3", .stopped), entry("w4", .working),
            entry("w5", .done), entry("w6", needsUser: true), entry("w7", .idle),
        ])
        XCTAssertEqual(summary.entries.map(\.id), ["w2", "w6", "w1", "w4", "w5", "w7", "w3"])
        XCTAssertEqual(summary.needingUserCount, 2)
        XCTAssertEqual(summary.workingCount, 2)
    }

    func testNeedingTheUserWinsOverWorking() {
        let summary = MenuBarSummary([entry("w1", needsUser: true, .working)])
        XCTAssertEqual(summary.entries.map(\.state), [.needsUser])
        XCTAssertEqual(summary.workingCount, 0)
    }

    // MARK: Groups (#543)

    func testWithoutGroupsOneSectionInStateOrder() {
        let summary = MenuBarSummary([entry("w1", .working), entry("w2", needsUser: true)])
        let sections = summary.sections(groups: [])
        XCTAssertEqual(sections.map(\.group), [nil])
        XCTAssertEqual(sections[0].entries.map(\.id), ["w2", "w1"])
        XCTAssertEqual(MenuBarSummary([]).sections(groups: []), [])
    }

    func testSectionsByGroupMostUrgentFirst() {
        let summary = MenuBarSummary([
            entry("a1", .done), entry("a2", .working), entry("b1", .idle), entry("b2", needsUser: true),
            entry("x", .working), entry("c1"),
        ])
        let groups = [(name: "A", members: ["a1", "a2"]), (name: "B", members: ["b1", "b2"]), (name: "C", members: ["c1"])]
        let sections = summary.sections(groups: groups)
        // B needs the user; A and the ungrouped one are working (A first: sidebar order, no group last); C has no agent.
        XCTAssertEqual(sections.map(\.group), ["B", "A", nil])
        XCTAssertEqual(sections.map { $0.entries.map(\.id) }, [["b2", "b1"], ["a2", "a1"], ["x"]])
    }
}
