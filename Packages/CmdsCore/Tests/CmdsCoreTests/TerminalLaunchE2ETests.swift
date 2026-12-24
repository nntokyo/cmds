import Foundation
import XCTest
@testable import CmdsCore

/// A new terminal gets its command and cmds' variables, whatever themes the Ghostty config names (#1288), against an
/// isolated instance (docs/internals/testing.md): set `CMDS_TERMINAL_E2E_PAIRING` to its `sync-test-pairing.txt`.
final class TerminalLaunchE2ETests: XCTestCase {
    func testANewTerminalGetsItsCommandAndVariables() throws {
        let instance = try SyncE2EInstance(pairingVariable: "CMDS_TERMINAL_E2E_PAIRING")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cmds-launch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let ran = folder.appendingPathComponent("ran")
        let command = try instance.api.call("workspace.create", params: [
            "title": "e2e-command", "cwd": "/tmp", "command": .string("/bin/sh -c 'echo $CMDS_PANE_ID > \(ran.path); sleep 30'"),
        ])
        let commandID = try XCTUnwrap(command["id"]?.stringValue)
        defer { instance.closeWorkspace(commandID) }
        let commandPaneID = try XCTUnwrap(command["panes"]?.arrayValue?.first?["id"]?.stringValue)
        XCTAssertEqual(text(of: ran), commandPaneID, "the command ran, in its pane")

        let (shellID, paneID) = try instance.createWorkspace(title: "e2e-shell")
        defer { instance.closeWorkspace(shellID) }
        let answer = folder.appendingPathComponent("answer")
        try instance.type("echo $CMDS_PANE_ID > \(answer.path)\n", into: paneID)
        XCTAssertEqual(text(of: answer), paneID, "the shell knows its pane")
    }

    /// The line a program writes to `file`, within 15 s.
    private func text(of file: URL) -> String? {
        let end = Date(timeIntervalSinceNow: 15)
        while Date() < end {
            if let text = try? String(contentsOf: file, encoding: .utf8), text.hasSuffix("\n") {
                return text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return nil
    }
}
