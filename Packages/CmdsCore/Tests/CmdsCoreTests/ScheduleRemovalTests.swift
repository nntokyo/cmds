import XCTest
@testable import CmdsCore

/// #1056: 42 schedules were removed with one Return after Select All. Removing several must not be the default.
final class ScheduleRemovalTests: XCTestCase {
    func testOneScheduleKeepsRemoveAsDefault() {
        let question = ScheduleRemovalQuestion(names: ["Backup"], onCount: 1)
        XCTAssertTrue(question.removeIsDefault)
    }

    func testSeveralSchedulesMakeCancelTheDefault() {
        let question = ScheduleRemovalQuestion(names: ["a", "b"], onCount: 0)
        XCTAssertFalse(question.removeIsDefault)
    }

    func testTheWholeListIsNeverRemovedByReturn() {
        let names = (1...42).map { "schedule \($0)" }
        let question = ScheduleRemovalQuestion(names: names, onCount: 9)
        XCTAssertFalse(question.removeIsDefault)
        XCTAssertEqual(question.shownNames, Array(names.prefix(5)))
        XCTAssertEqual(question.more, 37)
        XCTAssertEqual(question.onCount, 9)
    }

    func testNamesUpToTheLimitAreAllShown() {
        let names = ["a", "b", "c", "d", "e"]
        let question = ScheduleRemovalQuestion(names: names, onCount: 2)
        XCTAssertEqual(question.shownNames, names)
        XCTAssertEqual(question.more, 0)
    }
}
