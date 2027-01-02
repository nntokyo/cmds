import Foundation
import XCTest
@testable import CmdsCore

/// Which panes' Codex sessions are only guessed (#593): their chat is not shown, as it could be another pane's.
final class CodexSessionDoubtTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    private func pane(_ id: String, _ start: TimeInterval, _ cwd: String? = "/p", files: [String] = []) -> CodexSessionMatcher.Pane {
        .init(paneID: id, started: t0 + start, cwd: cwd, openFiles: files)
    }

    func testTwoInOneFolderAreInDoubt() {
        var doubt = CodexSessionDoubt()
        XCTAssertEqual(doubt.update(panes: [pane("a", 0)], daemon: true), [])
        XCTAssertEqual(doubt.update(panes: [pane("a", 0), pane("b", 60), pane("c", 90, "/other")], daemon: true), ["a", "b"])
    }

    /// The matcher then gives the new session of the older pane to the younger one: the case the doubt is for.
    func testTheMatcherMixesThemUp() {
        let panes = [pane("a", 0), pane("b", 60)]
        let new = CodexSessionMatcher.File(path: "/new-in-a", cwd: "/p", created: t0 + 120, modified: t0 + 130, hasUsage: true)
        XCTAssertEqual(CodexSessionMatcher.match(panes: panes, files: [new]), ["b": "/new-in-a"])
    }

    func testTheDoubtStaysWhenTheOtherEndsAndGoesWithANewCodex() {
        var doubt = CodexSessionDoubt()
        _ = doubt.update(panes: [pane("a", 0), pane("b", 60)], daemon: true)
        XCTAssertEqual(doubt.update(panes: [pane("a", 0)], daemon: true), ["a"], "the daemon may still hold b's file")
        XCTAssertEqual(doubt.update(panes: [pane("a", 200)], daemon: true), [], "started again, alone")
    }

    func testACodexInAnotherAppCounts() {
        var doubt = CodexSessionDoubt()
        XCTAssertEqual(doubt.update(panes: [pane("a", 0)], outside: ["/other"], daemon: true), [])
        XCTAssertEqual(doubt.update(panes: [pane("a", 0)], outside: ["/private/p", "/p"], daemon: true), ["a"])
    }

    func testAFileOfItsOwnOrNoDaemonLeavesNoDoubt() {
        var doubt = CodexSessionDoubt()
        XCTAssertEqual(doubt.update(panes: [pane("a", 0), pane("b", 60)], daemon: false), [])
        XCTAssertEqual(doubt.update(panes: [pane("a", 0), pane("b", 60)], daemon: true), ["a", "b"])
        XCTAssertEqual(doubt.update(panes: [pane("a", 0, files: ["/fa"]), pane("b", 60, files: ["/fb"])], daemon: true), [])
    }
}
