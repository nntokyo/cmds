import XCTest
@testable import CmdsCore

/// A test per row of the tables of moves in docs/internals/architecture.md, "Mail" (#1472).
final class MailMovesTests: XCTestCase {
    private let inbox = MailFolder(raw: "INBOX", delimiter: "/", flags: []), trash = MailFolder(raw: "Trash", delimiter: "/", flags: ["\\Trash"])
    private let account = UUID()
    private func place(_ folder: MailFolder? = nil, _ validity: UInt32? = 7, connection: UUID? = nil) -> MailBox.Place { .init(account: account, folder: folder ?? inbox, uidValidity: validity, connection: connection) }

    /// Conversations of these numbers.
    private func list(_ rows: [[UInt32]], in place: MailBox.Place) -> [MailConversation] {
        rows.map { row in
            let entries = row.map { uid -> MailEntry in
                var mail = MailFetched([])
                (mail.uid, mail.flags, mail.sections) = (uid, [], ["HEADER": Data("Subject: \(uid)\r\n\r\n".utf8)])
                return MailEntry(mail)!
            }
            var out = MailConversation(entries[0], in: place)
            out.entries = entries
            return out
        }
    }
    private func numbers(_ list: [MailConversation]) -> [[UInt32]] { list.map { $0.entries.map(\.uid) } }

    func testAMoveWaitsAndGoesOnce() throws {
        var moves = MailMoves()
        let (goes, waits) = try XCTUnwrap(moves.choose([1, 2], in: place(), to: trash))
        XCTAssertNil(goes)
        XCTAssertFalse(moves.isGoing, "the server hears of nothing yet")
        XCTAssertEqual(numbers(moves.rest(of: list([[1, 2], [3]], in: place()))), [[3]])
        XCTAssertEqual(moves.due(waits.id), waits)
        XCTAssertEqual(waits.uids, [1, 2])
        XCTAssertTrue(moves.isGoing)
        XCTAssertNil(moves.due(waits.id), "once")
        XCTAssertNil(moves.waiting, "no Undo for what the server was told")
    }

    func testUndoDropsIt() throws {
        var moves = MailMoves()
        let waits = try XCTUnwrap(moves.choose([1], in: place(), to: trash)).waits
        moves.undo(waits.id)
        XCTAssertNil(moves.due(waits.id))
        XCTAssertNil(moves.leave())
        XCTAssertEqual(numbers(moves.rest(of: list([[1]], in: place()))), [[1]])
    }

    func testAnotherMoveSendsTheFirst() throws {
        var moves = MailMoves()
        let first = try XCTUnwrap(moves.choose([1], in: place(), to: trash)).waits
        let (goes, second) = try XCTUnwrap(moves.choose([2], in: place(), to: trash))
        XCTAssertEqual(goes, first)
        XCTAssertNil(moves.due(first.id), "its own time changes nothing any more")
        XCTAssertEqual(moves.waiting, second)
        // The button that was drawn for the first.
        moves.undo(first.id)
        XCTAssertEqual(moves.waiting, second)
        moves.undo(second.id)
        XCTAssertEqual(numbers(moves.rest(of: list([[1], [2]], in: place()))), [[2]])
    }

    func testWhatIsOnItsWayIsNotMovedTwice() throws {
        var moves = MailMoves()
        let first = try XCTUnwrap(moves.choose([1, 2], in: place(), to: trash)).waits
        XCTAssertNil(moves.choose([1], in: place(), to: trash))
        XCTAssertEqual(moves.waiting, first)
        XCTAssertEqual(moves.choose([2, 3], in: place(), to: trash)?.waits.uids, [3])
    }

    func testNotToTheFolderItIsIn() {
        var moves = MailMoves()
        XCTAssertNil(moves.choose([1], in: place(), to: inbox))
        XCTAssertNil(moves.choose([], in: place(), to: trash))
        XCTAssertNil(moves.waiting)
    }

    func testAnotherFolderSendsItAndTheEndOfThePaneDoesNot() throws {
        var moves = MailMoves()
        let waits = try XCTUnwrap(moves.choose([1], in: place(), to: trash)).waits
        XCTAssertEqual(moves.leave(), waits)
        XCTAssertNil(moves.due(waits.id))

        var closed = MailMoves()
        let other = try XCTUnwrap(closed.choose([1], in: place(), to: trash)).waits
        closed.drop()
        XCTAssertNil(closed.due(other.id))
        XCTAssertEqual(numbers(closed.rest(of: list([[1]], in: place()))), [[1]])
    }

    func testWhatDidNotMoveIsInTheListAgain() throws {
        var moves = MailMoves()
        let waits = try XCTUnwrap(moves.choose([1], in: place(), to: trash)).waits
        XCTAssertNotNil(moves.due(waits.id))
        XCTAssertEqual(numbers(moves.rest(of: list([[1]], in: place()))), [])
        moves.ended(waits, moved: false)
        XCTAssertFalse(moves.isGoing)
        XCTAssertEqual(numbers(moves.rest(of: list([[1]], in: place()))), [[1]])
    }

    /// A list that was read before the move ended comes late.
    func testWhatMovedDoesNotComeBackWithAnOldList() throws {
        var moves = MailMoves()
        let waits = try XCTUnwrap(moves.choose([1], in: place(), to: trash)).waits
        _ = moves.due(waits.id)
        moves.ended(waits, moved: true)
        XCTAssertEqual(numbers(moves.rest(of: list([[1], [2]], in: place()))), [[2]])
        // Without numbers for good the next connection may give it to another mail.
        var loose = MailMoves()
        let now = UUID()
        let other = try XCTUnwrap(loose.choose([1], in: place(nil, nil, connection: now), to: trash)).waits
        _ = loose.due(other.id)
        loose.ended(other, moved: true)
        XCTAssertEqual(numbers(loose.rest(of: list([[1]], in: place(nil, nil, connection: now)))), [])
        XCTAssertEqual(numbers(loose.rest(of: list([[1]], in: place(nil, nil, connection: UUID())))), [[1]])
    }

    /// The same numbers in another folder, or after the folder was numbered anew, are other mails.
    func testOnlyInItsPlace() throws {
        var moves = MailMoves()
        _ = try XCTUnwrap(moves.choose([1], in: place(), to: trash))
        XCTAssertEqual(numbers(moves.rest(of: list([[1]], in: place(trash)))), [[1]])
        XCTAssertEqual(numbers(moves.rest(of: list([[1]], in: place(nil, 8)))), [[1]])
        XCTAssertEqual(numbers(moves.rest(of: list([[1, 2]], in: place()))), [[2]], "the other mail of the conversation stays")
    }

    /// A mail that was drawn before the connection was lost: on the next one its number may be another mail. An action gets what was drawn, and
    /// is refused by the pane (`isIn`) and by the box.
    func testWithoutNumbersForGoodAPlaceEndsWithItsConnection() {
        var then = MailBox.Snapshot()
        then.folder = inbox
        let drawn = list([[1]], in: then.place!)[0]
        XCTAssertTrue(drawn.isIn(then.place))
        // Another connection, of this box or of another one for the same account.
        var now = MailBox.Snapshot()
        now.folder = inbox
        XCTAssertFalse(drawn.isIn(now.place))
        // With numbers for good the mail is the same one.
        (then.uidValidity, now.uidValidity) = (7, 7)
        XCTAssertTrue(list([[1]], in: then.place!)[0].isIn(now.place))
    }
}
