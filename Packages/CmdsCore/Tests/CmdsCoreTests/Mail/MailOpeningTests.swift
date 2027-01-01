import XCTest
@testable import CmdsCore

/// A test per row of the table in docs/internals/architecture.md: the connection, and what the open mail lacks (#1444).
final class MailOpeningTests: XCTestCase {
    private func at(_ state: MailBox.State, _ round: Int) -> MailBox.Snapshot {
        var snapshot = MailBox.Snapshot()
        (snapshot.state, snapshot.round) = (state, round)
        return snapshot
    }

    func testAMailOnItsWay() {
        var opening = MailOpening(at(.ready, 1))
        XCTAssertEqual(opening.shows(at(.ready, 1)), .waiting)
        XCTAssertNil(opening.next(at(.ready, 1)))
        XCTAssertNil(opening.next(at(.ready, 2)), "asked for twice")
    }

    func testChosenBeforeTheConnectionStands() {
        var opening = MailOpening(at(.connecting, 0))
        XCTAssertFalse(opening.failed(.mail, MailProblem.lost, at(.connecting, 0)), "no line: it comes by itself")
        XCTAssertEqual(opening.shows(at(.connecting, 0)), .waiting)
        XCTAssertNil(opening.next(at(.connecting, 0)))
        XCTAssertEqual(opening.next(at(.ready, 1)), .mail)
        XCTAssertEqual(opening.shows(at(.ready, 1)), .waiting)
    }

    func testLostOrTimedOutIsAskedForWhenTheConnectionIsBack() {
        for problem in [MailProblem.lost, .timedOut, .hungUp("bye")] {
            var opening = MailOpening(at(.ready, 1))
            XCTAssertTrue(opening.failed(.mail, problem, at(.ready, 1)))
            XCTAssertEqual(opening.shows(at(.ready, 1)), .nothing)
            XCTAssertNil(opening.next(at(.ready, 1)), "the same connection")
            XCTAssertEqual(opening.shows(at(.offline(problem), 1)), .nothing)
            XCTAssertNil(opening.next(at(.offline(problem), 1)))
            XCTAssertTrue(opening.keepsProblem)
            XCTAssertEqual(opening.shows(at(.connecting, 1)), .waiting)
            XCTAssertEqual(opening.next(at(.ready, 2)), .mail)
            XCTAssertFalse(opening.keepsProblem)
            XCTAssertNil(opening.next(at(.ready, 2)), "once for each connection")
        }
    }

    func testTheConnectionWasBackBeforeTheFailureWasKnown() {
        var opening = MailOpening(at(.ready, 1))
        _ = opening.failed(.mail, MailProblem.lost, at(.ready, 2))
        XCTAssertEqual(opening.next(at(.ready, 2)), .mail)
    }

    func testAMailThatEndsEachConnectionIsGivenUp() {
        var opening = MailOpening(at(.ready, 0)), asked = 0
        for round in 1...10 {
            _ = opening.failed(.mail, MailProblem.timedOut, at(.ready, round - 1))
            if opening.next(at(.ready, round)) != nil { asked += 1 } else { break }
        }
        XCTAssertEqual(asked, MailOpening.tries)
        XCTAssertTrue(opening.keepsProblem)
        XCTAssertEqual(opening.shows(at(.connecting, 9)), .nothing, "a wait for nothing")
        opening.again()
        XCTAssertEqual(opening.next(at(.ready, 9)), .mail, "the person asks: also on the same connection")
    }

    func testRefusedIsAskedForByThePersonOnly() {
        for error in [MailProblem.refused("no"), .protocolError, .folderNotOpen] as [Error] + [CocoaError(.fileReadUnknown)] {
            var opening = MailOpening(at(.ready, 1))
            XCTAssertTrue(opening.failed(.mail, error, at(.ready, 1)))
            XCTAssertNil(opening.next(at(.ready, 2)))
            XCTAssertEqual(opening.shows(at(.connecting, 1)), .nothing)
            opening.again()
            XCTAssertNil(opening.next(at(.offline(.lost), 1)))
            XCTAssertEqual(opening.next(at(.ready, 1)), .mail)
        }
    }

    func testAMailThatIsGoneIsNotAskedForAgain() {
        var opening = MailOpening(at(.ready, 1))
        opening.ended()
        opening.again()
        XCTAssertNil(opening.next(at(.ready, 2)))
        XCTAssertEqual(opening.shows(at(.ready, 2)), .nothing)
        XCTAssertFalse(opening.keepsProblem)
    }

    func testAKeptMailIsMarkedWhenTheConnectionIsBack() {
        var opening = MailOpening(at(.offline(.lost), 3))
        opening.ended()
        XCTAssertFalse(opening.failed(.mark, MailProblem.lost, at(.offline(.lost), 3)), "the person reads: no line")
        XCTAssertFalse(opening.keepsProblem)
        XCTAssertNil(opening.next(at(.connecting, 3)), "not known yet whether the folder can be written")
        XCTAssertEqual(opening.next(at(.ready, 4)), .mark)
        XCTAssertTrue(opening.failed(.mark, MailProblem.refused("no"), at(.ready, 4)))
    }
}
