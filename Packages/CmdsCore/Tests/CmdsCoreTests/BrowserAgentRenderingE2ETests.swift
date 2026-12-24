import Foundation
import XCTest
@testable import CmdsCore

/// A page an agent works on keeps rendering while its workspace is not shown (#1270), against an isolated instance
/// (docs/internals/testing.md "Sync against an isolated instance"): set `CMDS_BROWSER_E2E_PAIRING` to its
/// `sync-test-pairing.txt` (only for the loopback check and the socket).
final class BrowserAgentRenderingE2ETests: XCTestCase {
    /// Also after the workspace was shown and left again.
    func testPageIsHostedAgainAfterItsWorkspaceWasShownAndLeft() throws {
        let instance = try SyncE2EInstance(pairingVariable: "CMDS_BROWSER_E2E_PAIRING")
        let page = try writePage()
        let (workspaceID, terminalID) = try instance.createWorkspace(title: "e2e-rendering")
        defer { instance.closeWorkspace(workspaceID) }
        let browserID = try open(page, beside: terminalID, instance)
        // A new workspace is selected, so the page's one is hidden from here on.
        let (otherID, _) = try instance.createWorkspace(title: "e2e-other")
        defer { instance.closeWorkspace(otherID) }

        /// Selects a workspace and gives WebKit time to notice that the page's window changed.
        func show(_ id: String) throws {
            _ = try instance.api.call("workspace.select", params: ["id": .string(id)])
            Thread.sleep(forTimeInterval: 1)
        }

        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(try eval("document.visibilityState", in: browserID, instance)?.stringValue, "visible", "hosted off screen")

        try show(workspaceID)
        XCTAssertEqual(try eval("document.visibilityState", in: browserID, instance)?.stringValue, "visible", "shown")

        try show(otherID)  // well within the 20 s the page is kept rendering
        XCTAssertEqual(try eval("document.visibilityState", in: browserID, instance)?.stringValue, "visible", "hosted again")
        XCTAssertEqual(try eval("new Promise((done) => requestAnimationFrame(() => done(true)))", in: browserID, instance)?.boolValue,
                       true, "the page draws")

        try show(workspaceID)
        _ = try instance.api.call("workspace.select", params: ["id": .string(otherID)])
        XCTAssertEqual(try eval("document.visibilityState", in: browserID, instance)?.stringValue, "visible", "right after leaving")
    }

    /// The workspace is shown and left while a script runs, then once more after it (#1273): no other call helps the page.
    func testAPageKeepsDrawingWhenItsWorkspaceIsLeftDuringACall() throws {
        let instance = try SyncE2EInstance(pairingVariable: "CMDS_BROWSER_E2E_PAIRING")
        let page = try writePage()
        let (workspaceID, terminalID) = try instance.createWorkspace(title: "e2e-during")
        defer { instance.closeWorkspace(workspaceID) }
        let browserID = try open(page, beside: terminalID, instance)
        let (otherID, _) = try instance.createWorkspace(title: "e2e-other")
        defer { instance.closeWorkspace(otherID) }
        Thread.sleep(forTimeInterval: 1)
        _ = try eval("""
            (window.frames_ = [], window.tick = () => { frames_.push(performance.now()); requestAnimationFrame(tick) }, tick(), true)
            """, in: browserID, instance)
        /// Frames of the page's last second.
        let lastSecond = "frames_.filter((t) => t > performance.now() - 1000).length"

        final class Answer: @unchecked Sendable { var frames: Int? }  // written before `answered` is signalled
        let answer = Answer(), answered = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            let agent = try? SyncE2EInstance(pairingVariable: "CMDS_BROWSER_E2E_PAIRING")  // its own connection: a call blocks one
            let result = try? agent?.api.call("browser.eval", params: [
                "pane": .string(browserID), "timeout": 15,
                "script": .string("new Promise((done) => setTimeout(() => done(\(lastSecond)), 5000))"),
            ])
            answer.frames = result?["value"]?.intValue
            answered.signal()
        }
        func showAndLeave() throws {
            _ = try instance.api.call("workspace.select", params: ["id": .string(workspaceID)])
            Thread.sleep(forTimeInterval: 1)
            _ = try instance.api.call("workspace.select", params: ["id": .string(otherID)])
        }
        Thread.sleep(forTimeInterval: 1)
        try showAndLeave()
        XCTAssertEqual(answered.wait(timeout: .now()), .timedOut, "the script was still running when the workspace was left")
        XCTAssertEqual(answered.wait(timeout: .now() + 15), .success, "the script answers")
        XCTAssertGreaterThan(try XCTUnwrap(answer.frames, "no answer"), 10, "frames in the script's last second")

        try showAndLeave()  // within the 20 s after the call
        Thread.sleep(forTimeInterval: 2)
        // Only frames from before this script: it would host the page itself, and wait half a second for it to paint.
        let earlier = "frames_.filter((t) => t > performance.now() - 1500 && t < performance.now() - 700).length"
        XCTAssertGreaterThan(try XCTUnwrap(eval(earlier, in: browserID, instance)?.intValue), 10, "frames after the call")
    }

    /// The picture of a page for the phone hosts the page in an off-screen window while it is taken. An agent that starts
    /// on the page meanwhile shares that window, so the page is not hidden when the picture is done.
    func testAPageStaysWhenAPictureOfItIsDone() throws {
        let instance = try SyncE2EInstance(pairingVariable: "CMDS_BROWSER_E2E_PAIRING")
        let page = try writePage()
        let (workspaceID, terminalID) = try instance.createWorkspace(title: "e2e-picture")
        defer { instance.closeWorkspace(workspaceID) }
        let browserID = try open(page, beside: terminalID, instance)
        let (otherID, _) = try instance.createWorkspace(title: "e2e-other")
        defer { instance.closeWorkspace(otherID) }
        Thread.sleep(forTimeInterval: 1)

        let taken = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            let phone = try? SyncE2EInstance(pairingVariable: "CMDS_BROWSER_E2E_PAIRING")  // its own connection: a call blocks one
            let picture = try? phone?.api.call("debug.page_snapshot", params: ["pane": .string(browserID)])
            if picture?["png_base64"]?.stringValue?.isEmpty == false { taken.signal() }
        }
        Thread.sleep(forTimeInterval: 0.2)  // the picture gives the page half a second to paint
        let started = Date()
        let first = try eval("(seen.push('agent'), document.visibilityState)", in: browserID, instance)?.stringValue
        // A page in no window is hosted for the agent and gets a whole half second: the picture would have come second.
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.5, "the picture had put the page into its window")
        XCTAssertEqual(first, "visible", "the script waited for what was left of that half second (#1274)")
        XCTAssertEqual(taken.wait(timeout: .now() + 10), .success, "the picture is taken")
        Thread.sleep(forTimeInterval: 1)
        let events = try XCTUnwrap(seen(in: browserID, instance))
        let agent = try XCTUnwrap(events.firstIndex(of: "agent"), "the page was loaded again: \(events)")
        XCTAssertFalse(events[agent...].contains("hidden"), "hidden when the picture was done: \(events)")
    }

    /// The terminal beside a page an agent works on takes its full width again after the tiled view was left (#1274).
    func testATerminalBesideThePageLosesTheTilesWidth() throws {
        let instance = try SyncE2EInstance(pairingVariable: "CMDS_BROWSER_E2E_PAIRING")
        let page = try writePage()
        let (workspaceID, terminalID) = try instance.createWorkspace(title: "e2e-tiled")
        defer { instance.closeWorkspace(workspaceID) }
        let browserID = try open(page, beside: terminalID, instance)
        let (otherID, _) = try instance.createWorkspace(title: "e2e-other")
        defer { instance.closeWorkspace(otherID) }
        let sizes = FileManager.default.temporaryDirectory.appendingPathComponent("cmds-rendering-e2e-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: sizes) }
        func columns() throws -> Int {
            try? FileManager.default.removeItem(at: sizes)
            _ = try instance.api.call("pane.send_text", params: ["pane": .string(terminalID), "text": .string("stty size > \(sizes.path)\n")])
            Thread.sleep(forTimeInterval: 1)
            let text = try String(contentsOf: sizes, encoding: .utf8)
            return try XCTUnwrap(text.split(whereSeparator: \.isWhitespace).last.flatMap { Int($0) }, text)
        }
        Thread.sleep(forTimeInterval: 2)
        let full = try columns()
        _ = try instance.api.call("view.tile", params: ["workspaces": [.string(workspaceID), .string(otherID)]])
        Thread.sleep(forTimeInterval: 1)
        let tiled = try columns()
        XCTAssertLessThan(tiled, full, "a tile is narrower")
        _ = try eval("1", in: browserID, instance)
        _ = try instance.api.call("view.tile", params: ["off": true])
        _ = try instance.api.call("workspace.select", params: ["id": .string(otherID)])
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(try columns(), tiled, "still in the page's window")
        Thread.sleep(forTimeInterval: 21)  // the page is let go 20 s after the call
        XCTAssertEqual(try columns(), full, "its width when shown")
    }

    // MARK: Helpers

    /// A page that notes each change of its visibility in `seen`, in a folder removed after the test.
    private func writePage() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cmds-rendering-e2e-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let page = dir.appendingPathComponent("page.html")
        try """
            <!doctype html><title>e2e</title><script>
            window.seen = [];
            document.addEventListener("visibilitychange", () => seen.push(document.visibilityState));
            </script>
            """.write(to: page, atomically: true, encoding: .utf8)
        return page
    }

    private func open(_ page: URL, beside terminalID: String, _ instance: SyncE2EInstance) throws -> String {
        let opened = try instance.api.call("browser.open", params: ["pane": .string(terminalID), "url": .string(page.absoluteString),
                                                                    "focus": false, "tab": false])
        return try XCTUnwrap(opened["pane"]?.stringValue ?? opened["id"]?.stringValue, "\(opened)")
    }

    private func eval(_ script: String, in browserID: String, _ instance: SyncE2EInstance) throws -> JSONValue? {
        try instance.api.call("browser.eval", params: ["pane": .string(browserID), "script": .string(script), "timeout": 5])["value"]
    }

    private func seen(in browserID: String, _ instance: SyncE2EInstance) throws -> [String]? {
        try eval("seen", in: browserID, instance)?.arrayValue?.compactMap(\.stringValue)
    }
}
