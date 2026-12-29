import XCTest
@testable import CmdsCore

final class LeftoverRowsTests: XCTestCase {
    private func process(_ pid: Int32, _ memory: UInt64, started: Double = 1) -> ProcessEntry {
        ProcessEntry(pid: pid, name: "proc\(pid)", command: nil, pane: nil, workspace: "w1", memoryBytes: memory, cpuPercent: nil,
                     started: started, leftover: true)
    }

    private func pids(_ rows: LeftoverRows) -> [Int32] { rows.rows.map(\.process.pid) }

    func testAnotherOrderByMemoryMovesNoRow() {
        var rows = LeftoverRows([process(1, 300), process(2, 200)])
        rows.update([process(2, 900), process(1, 300)], scan: 2, now: 2)
        XCTAssertEqual(pids(rows), [1, 2])
        XCTAssertEqual(rows.rows.map(\.process.memoryBytes), [300, 900])
        XCTAssertFalse(rows.leavesOut(of: 2))
    }

    func testAnEndedProcessKeepsItsPlaceAndANewOneWaits() {
        var rows = LeftoverRows([process(1, 300), process(2, 200)])
        rows.update([process(3, 900), process(2, 200)], scan: 2, now: 2)
        XCTAssertEqual(pids(rows), [1, 2])
        XCTAssertEqual(rows.rows.map(\.ended), [true, false])
        XCTAssertTrue(rows.leavesOut(of: 2))
        rows.update([process(1, 300), process(2, 200)], scan: 2, now: 2) // missed by one scan only
        XCTAssertEqual(rows.rows.map(\.ended), [false, false])
    }

    func testAProcessWhoseWorkspaceIsOpenAgainHasNotEnded() {
        var rows = LeftoverRows([process(1, 300), process(2, 200)])
        rows.update([process(2, 200)], scan: 2, now: 2) { pid, started in pid == 1 && started == 1 }
        XCTAssertEqual(rows.rows.map(\.ended), [false, false])
        XCTAssertEqual(rows.rows.map(\.inUse), [true, false])
        XCTAssertEqual(rows.rows.map(\.canStop), [false, true], "a program in use is not stopped from this list")
        XCTAssertTrue(rows.leavesOut(of: 2), "its row stands for no leftover")
        rows.update([process(2, 200)], scan: 3, now: 4)
        XCTAssertEqual(rows.rows.map(\.ended), [true, false])
        XCTAssertEqual(rows.rows.map(\.inUse), [false, false])
        rows.update([process(1, 300), process(2, 200)], scan: 4, now: 6) { _, _ in true }
        XCTAssertEqual(rows.rows.map(\.canStop), [true, true])
    }

    func testAPidGivenAgainIsAnotherProcess() {
        var rows = LeftoverRows([process(1, 300, started: 1)])
        rows.update([process(1, 500, started: 2)], scan: 2, now: 2)
        XCTAssertEqual(rows.rows.map(\.process.started), [1])
        XCTAssertEqual(rows.rows.map(\.ended), [true])
    }

    func testTheHeaviestAreShown() {
        let rows = LeftoverRows([process(1, 5), process(2, 4), process(3, 3)], limit: 2)
        XCTAssertEqual(pids(rows), [1, 2])
        XCTAssertTrue(rows.leavesOut(of: 3))
    }

    func testForceStopComesOnlyWhenTheProcessGoesOn() {
        var rows = LeftoverRows([process(1, 5), process(2, 4)])
        rows.signalled(pid: 1, started: 1, scan: 7, now: 100)
        // the same scan again, one that may have begun before the signal, two right after each other
        for (scan, now) in [(7, 100.1), (7, 105), (8, 105), (9, 101.9)] {
            rows.update([process(1, 5), process(2, 4)], scan: scan, now: now)
            XCTAssertEqual(rows.rows.map(\.canStop), [false, true], "\(scan) \(now)")
            XCTAssertEqual(rows.rows.map(\.force), [false, false], "\(scan) \(now)")
        }
        rows.update([process(1, 5), process(2, 4)], scan: 9, now: 102)
        XCTAssertEqual(rows.rows.map(\.canStop), [true, true])
        XCTAssertEqual(rows.rows.map(\.force), [true, false])
        rows.signalled(pid: 1, started: 1, scan: 9, now: 103)
        rows.update([process(1, 5), process(2, 4)], scan: 10, now: 110)
        XCTAssertEqual(rows.rows[0].canStop, false)
        rows.update([process(2, 4)], scan: 11, now: 112)
        XCTAssertEqual(rows.rows.map(\.ended), [true, false])
        XCTAssertEqual(rows.rows.map(\.canStop), [false, true])
    }
}
