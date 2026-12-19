import CmdsCore
import XCTest

final class ClosedWorkspacesTests: XCTestCase {
    private func record(_ list: inout ClosedWorkspaces<String>, _ name: String, at seconds: Double = 0) -> Int {
        list.record(workspaceID: "w-\(name)", title: name, place: nil, group: nil, panes: 1, agents: 0,
                    at: Date(timeIntervalSince1970: seconds), state: "state of \(name)")
    }

    func testNewestFirstWithIDsNeverGivenTwice() {
        var list = ClosedWorkspaces<String>()
        let a = record(&list, "a"), b = record(&list, "b")
        XCTAssertEqual(list.entries.map(\.title), ["b", "a"])
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(list.take(b)?.state, "state of b")
        let c = record(&list, "c")
        XCTAssertFalse([a, b].contains(c), "an id taken is not given again")
    }

    func testTakeTheNewestOrOneByIDOnce() {
        var list = ClosedWorkspaces<String>()
        let a = record(&list, "a")
        _ = record(&list, "b")
        XCTAssertEqual(list.take()?.title, "b")
        XCTAssertEqual(list.take(a)?.title, "a")
        XCTAssertNil(list.take(a))
        XCTAssertNil(list.take())
        XCTAssertNil(list.take(99))
        XCTAssertTrue(list.entries.isEmpty)
    }

    func testOnlyTheMostRecentAreKept() {
        var list = ClosedWorkspaces<String>()
        for index in 0..<(ClosedWorkspaces<String>.capacity + 3) { _ = record(&list, "w\(index)", at: Double(index)) }
        XCTAssertEqual(list.entries.count, ClosedWorkspaces<String>.capacity)
        XCTAssertEqual(list.entries.first?.title, "w\(ClosedWorkspaces<String>.capacity + 2)")
        XCTAssertEqual(list.entries.last?.title, "w3")
    }

    func testForgetDropsAWorkspacesClosings() {
        var list = ClosedWorkspaces<String>()
        _ = record(&list, "a")
        _ = record(&list, "b")
        list.forget(workspaceID: "w-a")
        XCTAssertEqual(list.entries.map(\.title), ["b"])
        list.forget(workspaceID: "w-none")
        XCTAssertEqual(list.entries.count, 1)
    }
}
