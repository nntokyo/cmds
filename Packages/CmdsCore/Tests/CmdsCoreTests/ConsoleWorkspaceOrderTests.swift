import CmdsCore
import XCTest

final class ConsoleWorkspaceOrderTests: XCTestCase {
    private struct Row: Equatable {
        var name: String
        var group: String?
    }

    func testWorkspacesRunByGroupInTheirOrder() {
        let rows = [Row(name: "a", group: nil), Row(name: "b", group: "X"), Row(name: "c", group: "X"),
                    Row(name: "d", group: nil), Row(name: "e", group: "Y")]
        let runs = ConsoleWorkspaceOrder.runs(rows, group: \.group)
        XCTAssertEqual(runs.map(\.group), [nil, "X", nil, "Y"])
        XCTAssertEqual(runs.map { $0.items.map(\.name) }, [["a"], ["b", "c"], ["d"], ["e"]])
    }

    func testAGroupApartGivesARunForEachPart() {
        let rows = [Row(name: "a", group: "X"), Row(name: "b", group: nil), Row(name: "c", group: "X")]
        let runs = ConsoleWorkspaceOrder.runs(rows, group: \.group)
        XCTAssertEqual(runs.map(\.group), ["X", nil, "X"])
        XCTAssertEqual(runs.map(\.items.count), [1, 1, 1])
        XCTAssertTrue(ConsoleWorkspaceOrder.runs([Row](), group: \.group).isEmpty)
    }

    func testAgentsThatNeedThePersonComeFirstLongestWaitingFirst() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let agents: [(name: String, state: MemberState, since: Date)] = [
            ("idle-old", .idle, now.addingTimeInterval(-600)),
            ("working", .working, now.addingTimeInterval(-60)),
            ("asks-new", .asks, now.addingTimeInterval(-5)),
            ("stopped", .stopped, now.addingTimeInterval(-900)),
            ("error-old", .error, now.addingTimeInterval(-300)),
            ("subagent", .background, now.addingTimeInterval(-120)),
            ("idle-new", .idle, now.addingTimeInterval(-10)),
        ]
        let ordered = ConsoleWorkspaceOrder.agents(agents, state: \.state, since: \.since).map(\.name)
        XCTAssertEqual(ordered, ["error-old", "asks-new", "subagent", "working", "idle-old", "idle-new", "stopped"])
    }

    func testAgentsInTheSameStateSinceTheSameTimeKeepTheirOrder() {
        let at = Date(timeIntervalSince1970: 5)
        let agents: [(name: String, state: MemberState, since: Date)] = [("b", .idle, at), ("a", .idle, at), ("c", .idle, at)]
        XCTAssertEqual(ConsoleWorkspaceOrder.agents(agents, state: \.state, since: \.since).map(\.name), ["b", "a", "c"])
    }

    func testEveryStateHasARank() {
        for state in MemberState.allCases {
            XCTAssertTrue((0...3).contains(ConsoleWorkspaceOrder.rank(state)), "\(state)")
        }
    }

    func testFoldersByTheirNameAndTheHomeFolderAsTilde() {
        let home = "/Users/someone"
        XCTAssertEqual(ConsoleWorkspaceOrder.folderName("/Users/someone", home: home), "~")
        XCTAssertEqual(ConsoleWorkspaceOrder.folderName("/Users/someone/", home: home), "~")
        XCTAssertEqual(ConsoleWorkspaceOrder.folderName("/Users/someone/src/../", home: home), "~")
        XCTAssertEqual(ConsoleWorkspaceOrder.folderName("/Users/someone/src/app", home: home), "app")
        XCTAssertEqual(ConsoleWorkspaceOrder.folderName("/Users/someone/src/app/", home: home), "app")
        XCTAssertEqual(ConsoleWorkspaceOrder.folderName("/Users/someoneelse", home: home), "someoneelse")
        XCTAssertEqual(ConsoleWorkspaceOrder.folderName("/", home: home), "/")
    }
}
