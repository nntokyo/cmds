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
        XCTAssertEqual(try eval("(seen.length = 0, document.visibilityState)", in: browserID, instance)?.stringValue, "visible", "shown")

        try show(otherID)  // well within the 20 s the page is kept rendering
        XCTAssertEqual(try eval("document.visibilityState", in: browserID, instance)?.stringValue, "visible", "hosted again")
        XCTAssertEqual(try seen(in: browserID, instance), ["hidden", "visible"], "leaving hid the page, the script brought it back")
        XCTAssertEqual(try eval("new Promise((done) => requestAnimationFrame(() => done(true)))", in: browserID, instance)?.boolValue,
                       true, "the page draws")
    }

    /// Two pages of one hidden workspace are in one off-screen window: the second stays there when the 20 seconds of
    /// the first end.
    func testAPageStaysWhenTheOtherPagesTimeEnds() throws {
        let instance = try SyncE2EInstance(pairingVariable: "CMDS_BROWSER_E2E_PAIRING")
        let page = try writePage()
        let (workspaceID, terminalID) = try instance.createWorkspace(title: "e2e-two-pages")
        defer { instance.closeWorkspace(workspaceID) }
        let first = try open(page, beside: terminalID, instance), second = try open(page, beside: terminalID, instance)
        let (otherID, _) = try instance.createWorkspace(title: "e2e-other")
        defer { instance.closeWorkspace(otherID) }
        Thread.sleep(forTimeInterval: 1)

        XCTAssertEqual(try eval("document.visibilityState", in: first, instance)?.stringValue, "visible")
        Thread.sleep(forTimeInterval: 12)
        XCTAssertEqual(try eval("(seen.length = 0, document.visibilityState)", in: second, instance)?.stringValue, "visible")
        Thread.sleep(forTimeInterval: 11)  // 23 s after the first page's call, 11 s after the second's
        XCTAssertEqual(try seen(in: second, instance), [], "never hidden meanwhile")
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
