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
        for _ in 0..<2 { _ = doubt.update(panes: [pane("a", 0), pane("b", 60)], daemon: true) }
        XCTAssertEqual(doubt.update(panes: [pane("a", 0)], daemon: true), ["a"], "the daemon may still hold b's file")
        XCTAssertEqual(doubt.update(panes: [pane("a", 200)], daemon: true), [], "started again, alone")
    }

    /// The daemon goes on with the turn of a Codex that was closed; the next one in the folder is not its.
    func testASessionWithoutATurnSinceTheStartIsNotThisCodexs() {
        let id = "01a2d472-3fd2-7900-b19e-8dbb14c79b54"
        func file(created: TimeInterval, turn: TimeInterval?) -> CodexSessionMatcher.File {
            .init(path: "/s/rollout-2027-01-02T12-30-46-\(id).jsonl", cwd: "/p", created: t0 + created, modified: t0 + 130, hasUsage: true,
                  turnStarted: turn.map { t0 + $0 })
        }
        let new = pane("a", 100)
        XCTAssertEqual(CodexSessionMatcher.match(panes: [new], files: [file(created: 0, turn: 50)]), ["a": file(created: 0, turn: 50).path])
        XCTAssertTrue(CodexSessionDoubt.isOlder(file(created: 0, turn: 50), than: new))
        XCTAssertTrue(CodexSessionDoubt.isOlder(file(created: 0, turn: nil), than: new))
        XCTAssertFalse(CodexSessionDoubt.isOlder(file(created: 0, turn: 120), than: new), "resumed, and a message sent")
        XCTAssertFalse(CodexSessionDoubt.isOlder(file(created: 110, turn: nil), than: new), "begun in it")
        var resumed = new
        resumed.resumed = AgentProcessClassifier.codexResumed(arguments: ["/opt/bin/codex", "resume", "--model", "x", id.uppercased()])
        XCTAssertFalse(CodexSessionDoubt.isOlder(file(created: 0, turn: 50), than: resumed))
        var untouched = file(created: 0, turn: 50)
        untouched.modified = t0 + 60
        XCTAssertEqual(CodexSessionMatcher.match(panes: [resumed], files: [untouched]), ["a": untouched.path], "before its first new message")
        XCTAssertEqual(CodexSessionMatcher.match(panes: [new], files: [untouched]), [:])
        XCTAssertNil(AgentProcessClassifier.codexResumed(arguments: ["codex", "resume", "--last"]))
        XCTAssertNil(AgentProcessClassifier.codexResumed(arguments: ["codex", id]))
        XCTAssertNil(AgentProcessClassifier.codexResumed(arguments: ["codex", "resume the work of \(id)"]), "a prompt")
    }

    /// After `/resume` of an older session the pane's earlier one must not come back in its place: the older one is picked, and not shown.
    func testAnOlderSessionWrittenLastIsPickedOverThePanesOwn() {
        let own = CodexSessionMatcher.File(path: "/own", cwd: "/p", created: t0 + 110, modified: t0 + 150, hasUsage: true, turnStarted: t0 + 120)
        let old = CodexSessionMatcher.File(path: "/old", cwd: "/p", created: t0, modified: t0 + 200, hasUsage: true, turnStarted: t0 + 50)
        XCTAssertEqual(CodexSessionMatcher.match(panes: [pane("a", 100)], files: [own, old]), ["a": "/old"])
        XCTAssertTrue(CodexSessionDoubt.isOlder(old, than: pane("a", 100)))
    }

    /// `codex resume <id>` in another folder than the session's, where another pane's Codex runs.
    func testANamedSessionGoesToNoOtherPane() {
        let id = "01a2d472-3fd2-7900-b19e-8dbb14c79b54"
        let named = CodexSessionMatcher.File(path: "/s/rollout-2027-01-02T12-30-46-\(id).jsonl", cwd: "/p", created: t0, modified: t0 + 200,
                                             hasUsage: true, turnStarted: t0 + 190)
        var a = pane("a", 100, "/q")
        let b = pane("b", 90)
        XCTAssertEqual(CodexSessionMatcher.match(panes: [a, b], files: [named]), ["b": named.path])
        a.resumed = id
        XCTAssertEqual(CodexSessionMatcher.match(panes: [a, b], files: [named]), ["a": named.path])
    }

    func testTheStartOfTheLastTurnIsKeptWhenItEnds() {
        let lines = [#"{"timestamp":"2027-01-02T03:30:50.590Z","type":"event_msg","payload":{"type":"task_started"}}"#,
                     #"{"timestamp":"2027-01-02T03:31:30.000Z","type":"event_msg","payload":{"type":"task_complete"}}"#]
        var snapshot = CodexRollout.parse(Data((lines[0] + "\n").utf8)).snapshot
        snapshot.merge(CodexRollout.parse(Data((lines[1] + "\n").utf8)).snapshot)
        XCTAssertEqual(snapshot.turnStarted, FlexibleDate.date(from: "2027-01-02T03:30:50.590Z"))
        XCTAssertNotEqual(snapshot.turnDate, snapshot.turnStarted)
    }

    /// A `codex exec` between its start and its file.
    func testOneSeenOnceLeavesNoDoubtBehind() {
        var doubt = CodexSessionDoubt()
        for _ in 0..<3 {
            XCTAssertEqual(doubt.update(panes: [pane("a", 0), pane("b", 60)], daemon: true), ["a", "b"])
            XCTAssertEqual(doubt.update(panes: [pane("a", 0)], daemon: true), [])
        }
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
