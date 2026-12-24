import Foundation
import XCTest
@testable import CmdsCore

/// A page an agent works on keeps rendering while its workspace is not shown, also after the workspace was shown and
/// left again (#1270), against an isolated instance (docs/internals/testing.md "Sync against an isolated instance"):
/// set `CMDS_BROWSER_E2E_PAIRING` to its `sync-test-pairing.txt` (only for the loopback check and the socket).
final class BrowserAgentRenderingE2ETests: XCTestCase {
    func testPageIsHostedAgainAfterItsWorkspaceWasShownAndLeft() throws {
        let instance = try SyncE2EInstance(pairingVariable: "CMDS_BROWSER_E2E_PAIRING")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cmds-rendering-e2e-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let page = dir.appendingPathComponent("page.html")
        try """
            <!doctype html><title>e2e</title><script>
            window.seen = [];
            document.addEventListener("visibilitychange", () => seen.push(document.visibilityState));
            </script>
            """.write(to: page, atomically: true, encoding: .utf8)

        let (workspaceID, terminalID) = try instance.createWorkspace(title: "e2e-rendering")
        defer { instance.closeWorkspace(workspaceID) }
        let opened = try instance.api.call("browser.open", params: ["pane": .string(terminalID),
                                                                    "url": .string(page.absoluteString), "focus": false])
        let browserID = try XCTUnwrap(opened["pane"]?.stringValue ?? opened["id"]?.stringValue, "\(opened)")
        // A new workspace is selected, so the page's one is hidden from here on.
        let (otherID, _) = try instance.createWorkspace(title: "e2e-other")
        defer { instance.closeWorkspace(otherID) }

        func eval(_ script: String) throws -> JSONValue? {
            try instance.api.call("browser.eval", params: ["pane": .string(browserID), "script": .string(script),
                                                           "timeout": 5])["value"]
        }
        /// Selects a workspace and gives WebKit time to notice that the page's window changed.
        func show(_ id: String) throws {
            _ = try instance.api.call("workspace.select", params: ["id": .string(id)])
            Thread.sleep(forTimeInterval: 1)
        }

        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(try eval("document.visibilityState")?.stringValue, "visible", "hosted off screen")

        try show(workspaceID)
        XCTAssertEqual(try eval("(seen.length = 0, document.visibilityState)")?.stringValue, "visible", "shown")

        try show(otherID)  // well within the 20 s the page is kept rendering
        XCTAssertEqual(try eval("document.visibilityState")?.stringValue, "visible", "hosted again")
        XCTAssertEqual(try eval("seen")?.arrayValue?.compactMap(\.stringValue), ["hidden", "visible"],
                       "leaving hid the page, the script brought it back")
        XCTAssertEqual(try eval("new Promise((done) => requestAnimationFrame(() => done(true)))")?.boolValue, true,
                       "the page draws")
    }
}
