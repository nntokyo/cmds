@testable import CmdsCore
import XCTest

final class SyncDrawBudgetTests: XCTestCase {
    func testFourDrawsInOneTurn() {
        var budget = SyncDrawBudget()
        for _ in 0..<4 { XCTAssertTrue(budget.take(now: 1, load: 5, cores: 8)); budget.spent(0.001, now: 1) }
        XCTAssertFalse(budget.take(now: 1, load: 5, cores: 8))
        budget.nextTurn()
        XCTAssertTrue(budget.take(now: 1, load: 5, cores: 8))
    }

    func testTheTimeOfOneTurn() {
        var budget = SyncDrawBudget()
        XCTAssertTrue(budget.take(now: 1, load: 5, cores: 8))
        budget.spent(0.013, now: 1)
        XCTAssertFalse(budget.take(now: 1, load: 5, cores: 8))
        budget.nextTurn()
        XCTAssertTrue(budget.take(now: 1, load: 5, cores: 8), "13 ms is no reason for a pause")
    }

    /// #1155: a draw on a Mac at a load of 568 held the main thread for 17 s.
    func testNoneOnAVeryBusyMac() {
        var budget = SyncDrawBudget()
        XCTAssertFalse(budget.take(now: 1, load: 568, cores: 8))
        XCTAssertFalse(budget.take(now: 1, load: 200, cores: 8))
        XCTAssertTrue(budget.take(now: 1, load: 199, cores: 8))
        XCTAssertTrue(budget.take(now: 1, load: 200, cores: 10), "per core")
        XCTAssertFalse(budget.take(now: 1, load: 25, cores: 0))
    }

    func testAPauseAfterASlowDrawOutlastsTheTurn() {
        var budget = SyncDrawBudget()
        XCTAssertTrue(budget.take(now: 100, load: 5, cores: 8))
        budget.spent(0.099, now: 100)
        budget.nextTurn()
        XCTAssertTrue(budget.take(now: 100, load: 5, cores: 8), "not slow enough for a pause")
        budget.spent(0.1, now: 100)
        budget.nextTurn()
        XCTAssertFalse(budget.take(now: 159, load: 5, cores: 8))
        XCTAssertTrue(budget.take(now: 160, load: 5, cores: 8))
    }
}
