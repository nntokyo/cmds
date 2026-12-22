import XCTest
@testable import CmdsCore

final class VTLinkHitTests: XCTestCase {
    private func pt(_ column: Int, _ row: Int) -> VTSelection.Point { VTSelection.Point(row: row, column: column) }

    func testOSC8LinkIsTheURIAndItsCells() {
        var terminal = VTTerminal(rows: 3, columns: 30, scrollbackLimit: 10)
        _ = terminal.feed(Array("see \u{1B}]8;;https://example.com/a\u{1B}\\docs\u{1B}]8;;\u{1B}\\ here".utf8))
        let hit = terminal.link(at: pt(5, 0))
        XCTAssertEqual(hit, VTLinkHit(text: "https://example.com/a", osc8: true, selection: VTSelection(start: pt(4, 0), end: pt(7, 0))))
        XCTAssertNil(terminal.link(at: pt(1, 0)), "plain text")
    }

    func testDetectedURLCoversItsCells() {
        var terminal = VTTerminal(rows: 3, columns: 40, scrollbackLimit: 10)
        _ = terminal.feed(Array("open https://cmds.example/x now".utf8))
        let hit = terminal.link(at: pt(10, 0))
        XCTAssertEqual(hit?.text, "https://cmds.example/x")
        XCTAssertEqual(hit?.osc8, false)
        XCTAssertEqual(hit?.selection, VTSelection(start: pt(5, 0), end: pt(26, 0)))
    }

    func testDetectedLinkAcrossAWrappedRowAndInTheHistory() {
        var terminal = VTTerminal(rows: 2, columns: 10, scrollbackLimit: 10)
        // "x https://a.example/long" wraps over three rows; two more lines push it into the history.
        _ = terminal.feed(Array("x https://a.example/long\r\nnext\r\nlast".utf8))
        XCTAssertGreaterThan(terminal.screen.historyRowCount, 0)
        let hit = terminal.link(at: pt(3, 1))
        XCTAssertEqual(hit?.text, "https://a.example/long")
        XCTAssertEqual(hit?.selection.start, pt(2, 0))
        XCTAssertEqual(hit?.selection.end, pt(3, 2))
    }

    func testOSC8LinkRunCrossesAWrap() {
        var terminal = VTTerminal(rows: 3, columns: 6, scrollbackLimit: 10)
        _ = terminal.feed(Array("ab \u{1B}]8;;https://e.example\u{1B}\\linktext\u{1B}]8;;\u{1B}\\.".utf8))
        let hit = terminal.link(at: pt(1, 1))
        XCTAssertEqual(hit?.selection, VTSelection(start: pt(3, 0), end: pt(4, 1)))
    }

    func testOutsideTheScreenIsNothing() {
        let terminal = VTTerminal(rows: 2, columns: 10, scrollbackLimit: 10)
        XCTAssertNil(terminal.link(at: pt(0, 5)))
        XCTAssertNil(terminal.link(at: pt(20, 0)))
        XCTAssertNil(terminal.link(at: pt(0, -1)))
    }
}

#if os(macOS)
final class VTSessionLinkHighlightTests: XCTestCase {
    func testHighlightRowsAreViewportRows() throws {
        // "x https://a.example/long" wraps over three rows; with "next" below, two are on screen.
        let output = "x https://a.example/long\r\nnext"
        let pty = try VTPTY(executable: "/bin/sh", arguments: ["sh", "-c", "printf '%s' \"$1\"; sleep 2", "sh", output],
                            environment: ["PATH=/usr/bin:/bin"], workingDirectory: nil,
                            size: VTPTYSize(rows: 2, columns: 10))
        let session = VTSession(pty: pty, rows: 2, columns: 10, delegateQueue: DispatchQueue(label: "test.linkhover"))
        session.start()
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline, !session.visibleText().contains("next") { usleep(20_000) }
        defer { session.close() }

        func underlined(_ row: Int, _ column: Int) -> [ClosedRange<Int>?]? {
            session.screenContents(pointer: VTSelection.Point(row: row, column: column), composing: "")?.rows.map(\.link)
        }
        XCTAssertEqual(session.link(atViewport: VTSelection.Point(row: 0, column: 2))?.text, "https://a.example/long")
        XCTAssertEqual(underlined(0, 2), [0...3, nil], "only the rows on screen")
        XCTAssertEqual(underlined(1, 1), [nil, nil])
        XCTAssertEqual(underlined(2, 1), [nil, nil])
    }
}
#endif
