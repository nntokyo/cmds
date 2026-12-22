import XCTest
@testable import CmdsCore

/// #1170: state changes reach the sidebar once per run-loop turn, only for the rows that changed, and only while seen.
final class SidebarRefreshTests: XCTestCase {
    func testDirtyRowsCollectIDsUntilEverything() {
        var rows = SidebarDirtyRows()
        XCTAssertTrue(rows.isEmpty)
        rows.note("w1")
        rows.note("w2")
        rows.note("w1")
        XCTAssertEqual(rows.ids, ["w1", "w2"])
        XCTAssertFalse(rows.all)
        XCTAssertTrue(rows.contains("w1"))
        XCTAssertFalse(rows.contains("w3"))
        rows.note(nil)
        XCTAssertTrue(rows.all)
        XCTAssertTrue(rows.ids.isEmpty)
        // Every row stays every row.
        rows.note("w4")
        XCTAssertTrue(rows.all)
        XCTAssertTrue(rows.contains("w3"))
        XCTAssertEqual(rows, .everything)
    }

    func testTakeEmpties() {
        var rows = SidebarDirtyRows()
        rows.note("w1")
        let taken = rows.take()
        XCTAssertEqual(taken.ids, ["w1"])
        XCTAssertTrue(rows.isEmpty)
    }

    func testOneRefreshScheduledPerTurn() {
        var gate = SidebarRefreshGate()
        XCTAssertTrue(gate.note("w1"))
        XCTAssertFalse(gate.note("w2"))
        XCTAssertFalse(gate.note("w1"))
        var expected = SidebarDirtyRows()
        expected.note("w1")
        expected.note("w2")
        XCTAssertEqual(gate.run(seen: true, structural: false), .apply(expected))
        XCTAssertFalse(gate.scheduled)
        XCTAssertTrue(gate.pending.isEmpty)
        // The next change schedules again.
        XCTAssertTrue(gate.note("w3"))
    }

    func testUnseenWaitsAndSeenAgainApplies() {
        var gate = SidebarRefreshGate()
        _ = gate.note("w1")
        XCTAssertEqual(gate.run(seen: false, structural: false), .wait)
        XCTAssertFalse(gate.scheduled)
        // More changes while covered pile up (each run waits again).
        XCTAssertTrue(gate.note("w2"))
        XCTAssertEqual(gate.run(seen: false, structural: false), .wait)
        var expected = SidebarDirtyRows()
        expected.note("w1")
        expected.note("w2")
        XCTAssertEqual(gate.flush(seen: true), .apply(expected))
        // Nothing left after.
        XCTAssertEqual(gate.flush(seen: true), SidebarRefreshGate.Action.idle)
    }

    func testStructuralChangeAppliesEvenUnseen() {
        var gate = SidebarRefreshGate()
        _ = gate.note("w1")
        XCTAssertEqual(gate.run(seen: false, structural: true), .apply(.everything))
        XCTAssertTrue(gate.pending.isEmpty)
    }

    func testListChangeRefreshesEveryRow() {
        var gate = SidebarRefreshGate()
        _ = gate.note("w1")
        _ = gate.note(nil)
        XCTAssertEqual(gate.run(seen: true, structural: false), .apply(.everything))
    }

    func testNothingPendingDoesNothing() {
        var gate = SidebarRefreshGate()
        XCTAssertEqual(gate.flush(seen: true), SidebarRefreshGate.Action.idle)
        XCTAssertEqual(gate.flush(seen: false), SidebarRefreshGate.Action.idle)
    }
}
