import XCTest
@testable import CmdsCore

final class ClosedPanesTests: XCTestCase {
    func testClosedBrowserPane() {
        var closed = ClosedPanes()
        let at = Date(timeIntervalSince1970: 1_000)
        closed.record(id: "p12", kind: .browser, detail: "play.google.com", at: at)
        let text = closed.notFound("p12", now: at.addingTimeInterval(190))
        XCTAssertEqual(text, "pane not found: p12: this browser pane (play.google.com) was closed 3 min ago; "
            + "open the page again with browser_open (`cmds browser open URL`)")
    }

    func testUnknownPane() {
        let text = ClosedPanes().notFound("p9")
        XCTAssertTrue(text.hasPrefix("pane not found: p9 (no pane has this id now; pane ids change when cmds restarts"))
    }

    func testTerminalWithoutDetail() {
        var closed = ClosedPanes()
        let at = Date(timeIntervalSince1970: 0)
        closed.record(id: "p3", kind: .terminal, detail: nil, at: at)
        XCTAssertEqual(closed.notFound("p3", now: at.addingTimeInterval(5)),
                       "pane not found: p3: this terminal pane was closed 5 s ago; list_panes or `cmds panes` shows the open panes")
    }

    func testCapacity() {
        var closed = ClosedPanes()
        for n in 0..<(ClosedPanes.capacity + 5) { closed.record(id: "p\(n)", kind: .files, detail: nil) }
        XCTAssertNil(closed.entry("p0"))
        XCTAssertNil(closed.entry("p4"))
        XCTAssertNotNil(closed.entry("p5"))
        XCTAssertNotNil(closed.entry("p\(ClosedPanes.capacity + 4)"))
    }

    // #835: `exit 3` closes the pane before `cmds wait` arrives; the wait still learns that the shell ended.
    func testShellExitOfAClosedPane() {
        var closed = ClosedPanes()
        let exit = FinishedCommand(seq: 4, exitCode: nil, seconds: 0, finishedAt: Date(), shellExited: true)
        closed.record(id: "p5", kind: .terminal, detail: nil, shellExit: exit, openedBy: "p1")
        XCTAssertEqual(closed.shellExit("p5", after: 3, openedBy: "p1"), exit)
        XCTAssertEqual(closed.shellExit("p5", after: nil, openedBy: nil), exit)
        XCTAssertNil(closed.shellExit("p5", after: 4, openedBy: nil), "not after the command waited past")
        XCTAssertNil(closed.shellExit("p5", after: 3, openedBy: "p2"), "only to the pane that opened it")
        closed.record(id: "p6", kind: .terminal, detail: nil)
        XCTAssertNil(closed.shellExit("p6", after: nil, openedBy: nil), "closed by the user: no exit to tell")
        XCTAssertEqual(exit.summary, "the shell ended and the pane closed (its exit code is not known)")
    }
}
