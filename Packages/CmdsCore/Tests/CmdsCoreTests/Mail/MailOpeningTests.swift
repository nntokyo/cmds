import XCTest
@testable import CmdsCore

/// A test per row of the table in docs/internals/architecture.md: the connection, and a mail whose text is missing (#1444).
final class MailOpeningTests: XCTestCase {
    private func at(_ state: MailBox.State, _ round: Int, readOnly: Bool = false, _ folder: String = "INBOX") -> MailBox.Snapshot {
        var snapshot = MailBox.Snapshot()
        (snapshot.state, snapshot.round, snapshot.isReadOnly) = (state, round, readOnly)
        (snapshot.folder, snapshot.uidValidity) = (MailFolder(raw: folder, delimiter: nil, flags: []), 7)
        return snapshot
    }

    // MARK: The text

    func testAMailOnItsWay() {
        var opening = MailOpening(at(.ready, 1))
        XCTAssertEqual(opening.shows(at(.ready, 1)), .waiting)
        opening.again()
        XCTAssertFalse(opening.next(at(.ready, 2)), "asked for twice")
    }

    func testChosenBeforeTheConnectionStands() {
        var opening = MailOpening(at(.connecting, 0))
        opening.failed(MailProblem.lost)
        XCTAssertEqual(opening.shows(at(.connecting, 0)), .waiting)
        XCTAssertFalse(opening.next(at(.connecting, 0)))
        XCTAssertTrue(opening.next(at(.ready, 1)))
        XCTAssertEqual(opening.shows(at(.ready, 1)), .waiting)
    }

    func testLostOrTimedOutIsAskedForWhenTheConnectionIsBack() {
        for problem in [MailProblem.lost, .timedOut, .hungUp("bye")] {
            var opening = MailOpening(at(.ready, 1))
            opening.failed(problem)
            XCTAssertEqual(opening.shows(at(.ready, 1)), .reason)
            XCTAssertFalse(opening.next(at(.ready, 1)), "the same connection")
            XCTAssertEqual(opening.shows(at(.offline(problem), 1)), .reason)
            XCTAssertFalse(opening.next(at(.offline(problem), 1)))
            XCTAssertEqual(opening.shows(at(.connecting, 1)), .waiting)
            XCTAssertTrue(opening.next(at(.ready, 2)))
            XCTAssertFalse(opening.next(at(.ready, 2)), "once for each connection")
        }
    }

    func testTheConnectionWasBackBeforeTheFailureWasKnown() {
        var opening = MailOpening(at(.ready, 1))
        XCTAssertFalse(opening.next(at(.ready, 2)))
        opening.failed(MailProblem.lost)
        XCTAssertTrue(opening.next(at(.ready, 2)))
    }

    func testAMailThatEndsEachConnectionIsGivenUp() {
        var opening = MailOpening(at(.ready, 0)), asked = 0
        for round in 1...10 {
            opening.failed(MailProblem.timedOut)
            if opening.next(at(.ready, round)) { asked += 1 } else { break }
        }
        XCTAssertEqual(asked, MailOpening.tries)
        XCTAssertEqual(opening.shows(at(.connecting, 9)), .reason, "a wait for nothing")
        opening.again()
        XCTAssertTrue(opening.next(at(.ready, 4)), "the person asks: also on the same connection")
    }

    func testRefusedIsAskedForByThePersonOnly() {
        for error in [MailProblem.refused("no"), .protocolError, .folderNotOpen] as [Error] + [CocoaError(.fileReadUnknown)] {
            var opening = MailOpening(at(.ready, 1))
            opening.failed(error)
            XCTAssertFalse(opening.next(at(.ready, 2)))
            XCTAssertEqual(opening.shows(at(.connecting, 1)), .reason)
            XCTAssertTrue(opening.canAskAgain)
            opening.again()
            XCTAssertFalse(opening.next(at(.offline(.lost), 1)))
            XCTAssertTrue(opening.next(at(.ready, 1)))
        }
    }

    func testAMailThatIsGoneIsNotAskedForAgain() {
        var opening = MailOpening(at(.ready, 1))
        opening.ended()
        XCTAssertFalse(opening.canAskAgain)
        opening.again()
        XCTAssertFalse(opening.next(at(.ready, 2)))
        XCTAssertEqual(opening.shows(at(.connecting, 2)), .reason)
    }

    // MARK: The mark as read

    func testKeptMailsAreMarkedWhenTheConnectionIsBack() throws {
        var marks = MailMarks()
        let place = try XCTUnwrap(at(.ready, 0).place)
        for uid in [5, 3, 5] as [UInt32] { marks.opened(uid, in: place, isSameConnection: true) }
        XCTAssertEqual(marks.next(at(.offline(.lost), 3)), [])
        XCTAssertEqual(marks.next(at(.connecting, 3)), [], "not known yet whether the folder can be written")
        XCTAssertEqual(marks.next(at(.ready, 4, "Trash")), [], "the same numbers are other mails there")
        XCTAssertEqual(marks.next(at(.ready, 5)), [3, 5], "also the one that is not open any more")
        XCTAssertEqual(marks.next(at(.ready, 5)), [], "once for each connection")
        marks.ended([3, 5], in: place)
        XCTAssertEqual(marks.next(at(.ready, 6)), [])
    }

    func testAReadOnlyFolderIsNotMarked() throws {
        var marks = MailMarks()
        marks.opened(5, in: try XCTUnwrap(at(.ready, 0).place), isSameConnection: true)
        XCTAssertEqual(marks.next(at(.connecting, 1, readOnly: true)), [])
        XCTAssertEqual(marks.next(at(.ready, 2)), [5], "the folder before this one was read-only, this one is not")
        marks.opened(6, in: try XCTUnwrap(at(.ready, 0).place), isSameConnection: true)
        XCTAssertEqual(marks.next(at(.ready, 3, readOnly: true)), [])
        XCTAssertEqual(marks.next(at(.ready, 4)), [])
    }

    func testAMarkWaitsForItsFolderAndAnotherBox() throws {
        var marks = MailMarks()
        let place = try XCTUnwrap(at(.ready, 0).place)
        marks.opened(5, in: place, isSameConnection: true)
        XCTAssertEqual(marks.next(at(.ready, 1)), [5])
        XCTAssertFalse(marks.failed([5], in: place, MailProblem.folderNotOpen), "another folder was opened meanwhile: nobody is told")
        XCTAssertEqual(marks.next(at(.ready, 1)), [])
        marks.startsAnew()
        XCTAssertEqual(marks.next(at(.ready, 1)), [5], "the first round of the next box, after the account was changed and back")
        for tries in (1..<MailOpening.tries).reversed() {
            XCTAssertFalse(marks.failed([5], in: place, MailProblem.lost))
            marks.startsAnew()
            XCTAssertEqual(marks.next(at(.ready, 1)), [5], "\(tries) left")
        }
        XCTAssertTrue(marks.failed([5], in: place, MailProblem.lost), "another box does not start the count anew")
    }

    /// Without numbers for good, the same number may be another mail after the connection was lost.
    func testWhereNumbersAreNotForGood() throws {
        var snapshot = at(.ready, 1)
        snapshot.uidValidity = nil
        var marks = MailMarks(), opening = MailOpening(snapshot)
        let place = try XCTUnwrap(snapshot.place)
        marks.opened(5, in: place, isSameConnection: true)
        XCTAssertEqual(marks.next(snapshot), [5])
        XCTAssertTrue(marks.failed([5], in: place, MailProblem.lost))
        opening.failed(MailProblem.lost)
        snapshot.round = 2
        XCTAssertEqual(marks.next(snapshot), [])
        XCTAssertFalse(opening.next(snapshot))
        XCTAssertTrue(opening.canAskAgain)
        // Lost while its text was being read: the mark was never sent.
        marks.opened(6, in: place, isSameConnection: false)
        XCTAssertEqual(marks.next(snapshot), [])
        marks.opened(7, in: try XCTUnwrap(at(.ready, 2).place), isSameConnection: false)
        XCTAssertEqual(marks.next(at(.ready, 2)), [7], "with numbers for good it waits")
    }

    func testAMarkThatFails() throws {
        var marks = MailMarks()
        let place = try XCTUnwrap(at(.ready, 0).place)
        marks.opened(5, in: place, isSameConnection: true)
        var asked = 0
        for round in 1...10 {
            guard marks.next(at(.ready, round)) == [5] else { break }
            asked += 1
            XCTAssertEqual(marks.failed([5], in: place, MailProblem.lost), asked == MailOpening.tries + 1, "told when it is given up")
        }
        XCTAssertEqual(asked, MailOpening.tries + 1)
        marks.opened(6, in: place, isSameConnection: true)
        XCTAssertEqual(marks.next(at(.ready, 20)), [6])
        XCTAssertTrue(marks.failed([6], in: place, MailProblem.refused("no")))
        XCTAssertEqual(marks.next(at(.ready, 21)), [])
    }
}
