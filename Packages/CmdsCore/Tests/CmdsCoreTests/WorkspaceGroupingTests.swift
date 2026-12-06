import CmdsCore
import XCTest

/// Named workspace groups (#525): contiguous members, sidebar rows, drops and Move to Group.
final class WorkspaceGroupingTests: XCTestCase {
    typealias G = WorkspaceGrouping

    func testNamesAreTrimmedAndChecked() throws {
        XCTAssertEqual(try G.validatedName("  Client A "), "Client A")
        XCTAssertThrowsError(try G.validatedName("  "))
        XCTAssertThrowsError(try G.validatedName(String(repeating: "x", count: 61)))
        XCTAssertThrowsError(try G.validatedName("a\nb"))
        XCTAssertThrowsError(try G.validatedName("a\u{202E}b"), "bidi override")
        XCTAssertThrowsError(try G.validatedName("a\u{2028}b"), "line separator")
        XCTAssertThrowsError(try G.validatedName("e" + String(repeating: "\u{0301}", count: 300)), "one character, 301 scalars")
        XCTAssertEqual(try G.validatedName(String(repeating: "あ", count: 60)).count, 60)
    }

    func testMembersAreGatheredAtTheirFirstPlace() {
        let groupOf = ["b": "G", "d": "G", "e": "H"]
        XCTAssertEqual(G.normalized(["a", "b", "c", "d", "e"], groupOf: groupOf), ["a", "b", "d", "c", "e"])
        XCTAssertEqual(G.normalized(["a", "c"], groupOf: [:]), ["a", "c"])
        let groups = G.groups(["a", "b", "c", "d", "e"], groupOf: groupOf)
        XCTAssertEqual(groups.map(\.name), ["G", "H"])
        XCTAssertEqual(groups.map(\.members), [["b", "d"], ["e"]])
    }

    func testEntriesHaveHeadersAndHideCollapsedMembers() {
        let order = ["a", "b", "c", "d"]
        let groupOf = ["b": "G", "c": "G"]
        XCTAssertEqual(G.entries(order, groupOf: groupOf, collapsed: []),
                       [.workspace("a"), .header("G"), .workspace("b"), .workspace("c"), .workspace("d")])
        XCTAssertEqual(G.entries(order, groupOf: groupOf, collapsed: ["G"]),
                       [.workspace("a"), .header("G"), .workspace("d")])
        // Two groups next to each other each get a header.
        XCTAssertEqual(G.entries(["x", "y"], groupOf: ["x": "G", "y": "H"], collapsed: []),
                       [.header("G"), .workspace("x"), .header("H"), .workspace("y")])
    }

    // Rows: 0 a | 1 [G] | 2 b | 3 c | 4 d   (b, c in G)
    private let order = ["a", "b", "c", "d"]
    private let groupOf = ["b": "G", "c": "G"]

    func testADropInsideAGroupJoinsIt() {
        // Between b and c.
        var result = G.drop(["d"], on: .gap(3), order: order, groupOf: groupOf, collapsed: [])
        XCTAssertEqual(result.order, ["a", "b", "d", "c"])
        XCTAssertEqual(result.groupOf["d"], "G")
        // Right after the header: first member.
        result = G.drop(["a"], on: .gap(2), order: order, groupOf: groupOf, collapsed: [])
        XCTAssertEqual(result.order, ["a", "b", "c", "d"])
        XCTAssertEqual(result.groupOf["a"], "G")
        // On the header: last member.
        result = G.drop(["a"], on: .header("G"), order: order, groupOf: groupOf, collapsed: [])
        XCTAssertEqual(result.order, ["b", "c", "a", "d"])
        XCTAssertEqual(result.groupOf["a"], "G")
    }

    func testADropAtAGroupsEdgeLeavesIt() {
        // After c, before d: the group's edge.
        var result = G.drop(["b"], on: .gap(4), order: order, groupOf: groupOf, collapsed: [])
        XCTAssertEqual(result.order, ["a", "c", "b", "d"])
        XCTAssertNil(result.groupOf["b"])
        // Before the header (after a).
        result = G.drop(["c"], on: .gap(1), order: order, groupOf: groupOf, collapsed: [])
        XCTAssertEqual(result.order, ["a", "c", "b", "d"])
        XCTAssertNil(result.groupOf["c"])
        XCTAssertEqual(result.groupOf["b"], "G")
        // To the very top and the end.
        XCTAssertEqual(G.drop(["d"], on: .gap(0), order: order, groupOf: groupOf, collapsed: []).order, ["d", "a", "b", "c"])
        result = G.drop(["b"], on: .gap(5), order: order, groupOf: groupOf, collapsed: [])
        XCTAssertEqual(result.order, ["a", "c", "d", "b"])
        XCTAssertNil(result.groupOf["b"])
    }

    func testBelowACollapsedGroupIsOutsideIt() {
        // Rows collapsed: 0 a | 1 [G] | 2 d
        let result = G.drop(["a"], on: .gap(2), order: order, groupOf: groupOf, collapsed: ["G"])
        XCTAssertEqual(result.order, ["b", "c", "a", "d"])
        XCTAssertNil(result.groupOf["a"])
    }

    func testAWholeGroupMovesAndKeepsItsName() {
        let order = ["a", "b", "c", "d", "e"]
        let groupOf = ["b": "G", "c": "G", "d": "H", "e": "H"]
        // Rows: 0 a | 1 [G] | 2 b | 3 c | 4 [H] | 5 d | 6 e ; drag G to the end.
        var result = G.drop(["b", "c"], on: .gap(7), order: order, groupOf: groupOf, collapsed: [], keepGroups: true)
        XCTAssertEqual(result.order, ["a", "d", "e", "b", "c"])
        XCTAssertEqual(result.groupOf, groupOf)
        // Into the middle of H: after H instead.
        result = G.drop(["b", "c"], on: .gap(6), order: order, groupOf: groupOf, collapsed: [], keepGroups: true)
        XCTAssertEqual(result.order, ["a", "d", "e", "b", "c"])
        // To the top.
        XCTAssertEqual(G.drop(["b", "c"], on: .gap(0), order: order, groupOf: groupOf, collapsed: [], keepGroups: true).order,
                       ["b", "c", "a", "d", "e"])
    }

    func testSetGroupMovesNextToTheMembersOrLeaves() {
        // Join an existing group: after its last member.
        var result = G.setGroup("G", for: ["d"], order: order, groupOf: groupOf)
        XCTAssertEqual(result.order, ["a", "b", "c", "d"])
        XCTAssertEqual(result.groupOf["d"], "G")
        result = G.setGroup("G", for: ["a"], order: order, groupOf: groupOf)
        XCTAssertEqual(result.order, ["b", "c", "a", "d"])
        // A new group from a and d: at a's place, together.
        result = G.setGroup("N", for: ["d", "a"], order: order, groupOf: groupOf)
        XCTAssertEqual(result.order, ["a", "d", "b", "c"])
        XCTAssertEqual(result.groupOf["a"], "N")
        XCTAssertEqual(result.groupOf["d"], "N")
        // Leaving a group: the first member stays just above it, one in the middle goes just below it.
        let three = ["a", "b", "c", "x", "d"], inG = ["b": "G", "c": "G", "x": "G"]
        result = G.setGroup(nil, for: ["b"], order: three, groupOf: inG)
        XCTAssertEqual(result.order, ["a", "b", "c", "x", "d"])
        XCTAssertNil(result.groupOf["b"])
        result = G.setGroup(nil, for: ["c"], order: three, groupOf: inG)
        XCTAssertEqual(result.order, ["a", "b", "x", "c", "d"])
        // Unknown ids change nothing.
        XCTAssertEqual(G.setGroup("G", for: ["zz"], order: order, groupOf: groupOf).order, order)
    }
}

extension WorkspaceGroupingTests {
    func testStepSwapsLeavesAGroupAndStepsOverOne() throws {
        // a | G: b c | d
        let order = ["a", "b", "c", "d"], groupOf = ["b": "G", "c": "G"]
        XCTAssertEqual(try XCTUnwrap(G.step("c", by: -1, order: order, groupOf: groupOf)).order, ["a", "c", "b", "d"])
        // b at the top of G moves up: out of G, above it.
        var result = try XCTUnwrap(G.step("b", by: -1, order: order, groupOf: groupOf))
        XCTAssertEqual(result.order, ["a", "b", "c", "d"])
        XCTAssertNil(result.groupOf["b"])
        // c at the bottom moves down: out of G, below it.
        result = try XCTUnwrap(G.step("c", by: 1, order: order, groupOf: groupOf))
        XCTAssertEqual(result.order, ["a", "b", "c", "d"])
        XCTAssertNil(result.groupOf["c"])
        // a moves down over the whole group; d moves up over it.
        XCTAssertEqual(try XCTUnwrap(G.step("a", by: 1, order: order, groupOf: groupOf)).order, ["b", "c", "a", "d"])
        XCTAssertEqual(try XCTUnwrap(G.step("d", by: -1, order: order, groupOf: groupOf)).order, ["a", "d", "b", "c"])
        XCTAssertEqual(try XCTUnwrap(G.step("a", by: 1, order: ["a", "x"], groupOf: [:])).order, ["x", "a"])
        // Nothing further.
        XCTAssertNil(G.step("a", by: -1, order: order, groupOf: groupOf))
        XCTAssertNil(G.step("d", by: 1, order: order, groupOf: groupOf))
        XCTAssertNil(G.step("zz", by: 1, order: order, groupOf: groupOf))
    }

    func testStepGroupMovesTheWholeGroup() {
        // a | G: b c | H: d e | f
        let order = ["a", "b", "c", "d", "e", "f"], groupOf = ["b": "G", "c": "G", "d": "H", "e": "H"]
        XCTAssertEqual(G.stepGroup("G", by: -1, order: order, groupOf: groupOf), ["b", "c", "a", "d", "e", "f"])
        XCTAssertEqual(G.stepGroup("G", by: 1, order: order, groupOf: groupOf), ["a", "d", "e", "b", "c", "f"])
        XCTAssertEqual(G.stepGroup("H", by: 1, order: order, groupOf: groupOf), ["a", "b", "c", "f", "d", "e"])
        XCTAssertNil(G.stepGroup("H", by: 1, order: ["b", "d"], groupOf: ["b": "G", "d": "H"]))
        XCTAssertNil(G.stepGroup("nope", by: 1, order: order, groupOf: groupOf))
    }
}

extension WorkspaceGroupingTests {
    /// Exports carry the group; bundles and workspace lists from before groups still decode (no group).
    func testGroupsInBundlesAndWorkspaceInfoStayCompatible() throws {
        let pane = WorkspaceBundle.Node.pane(WorkspaceBundle.Pane(kind: .terminal))
        let bundle = WorkspaceBundle(workspaces: [WorkspaceBundle.Workspace(title: "a", layout: pane, group: "Client A"),
                                                  WorkspaceBundle.Workspace(title: "b", layout: pane)])
        let decoded = try JSONDecoder().decode(WorkspaceBundle.self, from: JSONEncoder().encode(bundle))
        XCTAssertEqual(decoded.workspaces.map(\.group), ["Client A", nil])

        let old = #"{"id":"w1","title":"t","selected":true,"ports":[],"attention":false,"panes":[]}"#
        let info = try JSONDecoder().decode(WorkspaceInfo.self, from: Data(old.utf8))
        XCTAssertNil(info.group)
        XCTAssertNil(info.groupCollapsed)
        let grouped = WorkspaceInfo(id: "w2", title: "t", selected: false, group: "G", groupCollapsed: true)
        let json = String(decoding: try JSONEncoder().encode(grouped), as: UTF8.self)
        XCTAssertTrue(json.contains(#""group":"G""#))
    }
}

/// Cases from the adversarial review: headers left empty by the drag, index moves, no-op Move to Group.
extension WorkspaceGroupingTests {
    func testASoleMemberLeavesInPlaceAndStaysUnderItsHeader() {
        // 0 a | 1 [G] | 2 b | 3 c
        let order = ["a", "b", "c"], groupOf = ["b": "G"]
        var result = G.drop(["b"], on: .gap(3), order: order, groupOf: groupOf, collapsed: [])
        XCTAssertEqual(result.order, ["a", "b", "c"])
        XCTAssertNil(result.groupOf["b"], "below itself: out of G, in place")
        result = G.drop(["b"], on: .gap(2), order: order, groupOf: groupOf, collapsed: [])
        XCTAssertEqual(result.order, order)
        XCTAssertEqual(result.groupOf["b"], "G", "right under its own header: unchanged")
        result = G.drop(["b"], on: .header("G"), order: order, groupOf: groupOf, collapsed: [])
        XCTAssertEqual(result.order, order)
        XCTAssertEqual(result.groupOf["b"], "G")
    }

    func testAGroupDroppedOnItselfStaysPut() {
        let order = ["a", "b", "c", "d"], groupOf = ["b": "G", "c": "G"]
        for gap in [1, 2, 3, 4] {
            XCTAssertEqual(G.drop(["b", "c"], on: .gap(gap), order: order, groupOf: groupOf, collapsed: [], keepGroups: true).order,
                           order, "gap \(gap)")
        }
        // Collapsed: 0 a | 1 [G] | 2 d
        XCTAssertEqual(G.drop(["b", "c"], on: .gap(2), order: order, groupOf: groupOf, collapsed: ["G"], keepGroups: true).order, order)
        XCTAssertEqual(G.drop(["b", "c"], on: .gap(3), order: order, groupOf: groupOf, collapsed: ["G"], keepGroups: true).order,
                       ["a", "d", "b", "c"])
    }

    func testIndexMovesAreSymmetricAndKeepGroupsTogether() {
        // a | G: b c | d
        let order = ["a", "b", "c", "d"], groupOf = ["b": "G", "c": "G"]
        var result = G.move("c", to: 0, order: order, groupOf: groupOf)
        XCTAssertEqual(result.order, ["c", "a", "b", "d"])
        XCTAssertNil(result.groupOf["c"], "away from its group: it leaves")
        result = G.move("b", to: 3, order: order, groupOf: groupOf)
        XCTAssertEqual(result.order, ["a", "c", "d", "b"])
        XCTAssertNil(result.groupOf["b"])
        result = G.move("a", to: 1, order: order, groupOf: groupOf)  // between b and c
        XCTAssertEqual(result.order, ["b", "a", "c", "d"])
        XCTAssertEqual(result.groupOf["a"], "G")
        result = G.move("b", to: 2, order: order, groupOf: groupOf)  // after c (index in the new order), still beside G
        XCTAssertEqual(result.order, ["a", "c", "b", "d"])
        XCTAssertEqual(result.groupOf["b"], "G")
    }

    func testMoveToTheGroupItIsInChangesNothing() {
        let order = ["a", "b", "c"], groupOf = ["a": "G", "b": "G"]
        XCTAssertEqual(G.setGroup("G", for: ["a"], order: order, groupOf: groupOf).order, order)
    }
}

extension WorkspaceGroupingTests {
    /// The phone's sections (#529): runs of the Mac's order.
    func testSectionsFollowTheMacsOrder() {
        func info(_ id: String, _ group: String?) -> WorkspaceInfo { WorkspaceInfo(id: id, title: id, selected: false, group: group) }
        let sections = G.sections([info("a", nil), info("b", "G"), info("c", "G"), info("d", nil), info("e", nil), info("f", "H")])
        XCTAssertEqual(sections.map(\.group), [nil, "G", nil, "H"])
        XCTAssertEqual(sections.map { $0.workspaces.map(\.id) }, [["a"], ["b", "c"], ["d", "e"], ["f"]])
        XCTAssertTrue(G.sections([]).isEmpty)
        XCTAssertEqual(Set(sections.map(\.id)).count, sections.count, "ids are unique")
        XCTAssertEqual(G.sections([info("a", " "), info("b", nil)]).map(\.group), [nil], "a blank name is no group")
    }
}
