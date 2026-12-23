@testable import CmdsCore
import Foundation
import XCTest
#if os(macOS)

/// The text side of a session (#1047 stage 4) in the forms the app reads from libghostty's surface.
final class VTSessionReadingTests: XCTestCase {
    private func session(_ output: String, rows: Int = 4, columns: Int = 10, scrollback: Int = 100) throws -> VTSession {
        let script = "printf '%s' \"$1\"; sleep 2"
        let pty = try VTPTY(executable: "/bin/sh", arguments: ["sh", "-c", script, "sh", output],
                            environment: ["PATH=/usr/bin:/bin"], workingDirectory: nil,
                            size: VTPTYSize(rows: UInt16(rows), columns: UInt16(columns)))
        let session = VTSession(pty: pty, rows: rows, columns: columns, scrollbackLimit: scrollback,
                                delegateQueue: DispatchQueue(label: "test.reading"))
        session.start()
        return session
    }

    private func waitFor(_ session: VTSession, _ text: String) {
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline, !session.scrollbackText(maxLines: 1000).contains(text) { usleep(20_000) }
    }

    func testViewportHistoryAndScrollbar() throws {
        let session = try session((1...6).map { "line \($0)" }.joined(separator: "\r\n") + "\r\nend")
        waitFor(session, "end")
        XCTAssertEqual(session.visibleText(), "line 4\nline 5\nline 6\nend")
        XCTAssertTrue(session.gridSize == (4, 10))
        XCTAssertTrue(session.cursorPosition == (3, 3))
        XCTAssertEqual(session.historyRows(maxRows: 2), ["line 2", "line 3"])
        XCTAssertEqual(session.historyStyledRows(maxRows: 10).map(\.text), ["line 1", "line 2", "line 3"])
        XCTAssertEqual(session.scrollbar(), TerminalScrollbar(total: 7, offset: 3, rows: 4, pruned: 0))
        XCTAssertEqual(session.screenRows(0..<2), ["line 1", "line 2"])
        XCTAssertNil(session.screenRows(5..<8), "past the screen")
        XCTAssertEqual(session.scrollbackText(maxLines: 2), "line 6\nend")
        XCTAssertNotNil(session.foregroundProcessGroupID)
        session.close()
    }

    func testSoftWrapsJoinAndPrunedRowsCount() throws {
        let session = try session("abcdefghijKLM\r\n1\r\n2\r\n3\r\n4\r\nend", scrollback: 2)
        waitFor(session, "end")
        // abcdefghij wrapped onto KLM; 7 rows in all, 4 shown, 2 kept: 1 pruned.
        XCTAssertEqual(session.scrollbar(), TerminalScrollbar(total: 6, offset: 2, rows: 4, pruned: 1))
        XCTAssertEqual(session.scrollbackText(maxLines: 10), "KLM\n1\n2\n3\n4\nend", "the wrapped head was pruned")
        let wrapped = try self.session("abcdefghijKLM\r\nend")
        waitFor(wrapped, "end")
        XCTAssertEqual(wrapped.screenText(0...1), "abcdefghijKLM")
        XCTAssertEqual(wrapped.scrollbackText(maxLines: 10), "abcdefghijKLM\nend")
        XCTAssertEqual(wrapped.visibleText(), "abcdefghij\nKLM\nend\n", "the viewport is not joined")
        session.close()
        wrapped.close()
    }

    func testAlternateScreenHasNoHistory() throws {
        let session = try session("1\r\n2\r\n3\r\n4\r\n5\u{1B}[?1049h\u{1B}[Hfull screen app")
        waitFor(session, "full screen app")
        XCTAssertEqual(session.scrollbar().offset, 0)
        XCTAssertEqual(session.historyRows(maxRows: 10), [])
        XCTAssertEqual(session.visibleText(), "full scree\nn app\n\n")
        session.close()
    }

    func testReviewEdges() throws {
        // A wide character that did not fit leaves a blank at the edge that is not part of the line; a printed space
        // there is.
        var screen = VTScreen(rows: 3, columns: 4)
        "abc漢".unicodeScalars.forEach { screen.printScalar($0) }
        XCTAssertEqual(VTSession.joined(0..<screen.screenRowCount, of: screen), "abc漢\n")
        screen = VTScreen(rows: 3, columns: 4)
        "abc 漢".unicodeScalars.forEach { screen.printScalar($0) }
        XCTAssertEqual(VTSession.joined(0..<screen.screenRowCount, of: screen), "abc 漢\n")
        // Only blanks: no text at all.
        let blanks = try session("     ", rows: 4, columns: 4)
        usleep(300_000)
        XCTAssertEqual(blanks.scrollbackText(maxLines: 10), "")
        blanks.close()
        // With no scrollback rows still count as pruned; the alternate screen reports none.
        let none = try session("1\r\n2\r\n3\r\n4\r\n5\r\nend", scrollback: 0)
        waitFor(none, "end")
        XCTAssertEqual(none.scrollbar(), TerminalScrollbar(total: 4, offset: 0, rows: 4, pruned: 2))
        none.close()
        let alternate = try session("1\r\n2\r\n3\r\n4\r\n5\r\n6\u{1B}[?1049h\u{1B}[Hfull", scrollback: 1)
        waitFor(alternate, "full")
        XCTAssertEqual(alternate.scrollbar().pruned, 0)
        alternate.close()
    }

    func testJoinedKeepsBlanksOfWrappedRows() {
        var screen = VTScreen(rows: 2, columns: 4)
        "ab  cd".unicodeScalars.forEach { screen.printScalar($0) }
        XCTAssertEqual(VTSession.joined(0..<screen.screenRowCount, of: screen), "ab  cd")
    }
}
#endif
