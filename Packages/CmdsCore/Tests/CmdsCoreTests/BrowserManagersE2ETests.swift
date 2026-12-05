import Foundation
import XCTest
@testable import CmdsCore

/// The password manager and the login profile manager (Settings › Browser › Saved Passwords… and Login Profiles…)
/// end to end against an isolated DEBUG instance (docs/internals/testing.md "Sync against an isolated instance"): set
/// `CMDS_MANAGERS_E2E_PAIRING` to its `sync-test-pairing.txt` (only for the loopback check and the socket). Driven with
/// `debug.passwords` and `debug.profiles` (DEBUG builds only, without Touch ID). The instance's Keychain items have
/// their own namespace, so the live app's passwords are never touched; every item made here is deleted at the end.
/// Passwords never come back over the socket: the export file is how the test sees them.
final class BrowserManagersE2ETests: XCTestCase {
    private func passwords(_ instance: SyncE2EInstance, _ action: String, _ params: [String: JSONValue] = [:]) throws -> JSONValue {
        try instance.api.call("debug.passwords", params: .object(params.merging(["action": .string(action)]) { $1 }))
    }

    private func profiles(_ instance: SyncE2EInstance, _ action: String, _ params: [String: JSONValue] = [:]) throws -> JSONValue {
        try instance.api.call("debug.profiles", params: .object(params.merging(["action": .string(action)]) { $1 }))
    }

    func testPasswordManager() throws {
        let instance = try SyncE2EInstance(pairingVariable: "CMDS_MANAGERS_E2E_PAIRING")
        _ = try passwords(instance, "deleteAll")
        defer { _ = try? passwords(instance, "deleteAll") }

        XCTAssertEqual(try passwords(instance, "add", ["site": "https://alpha.example", "username": "ann", "password": "pw-one"])["ok"]?.boolValue, true)
        XCTAssertEqual(try passwords(instance, "add", ["site": "http://localhost:3000", "username": "dev", "password": "pw-two"])["ok"]?.boolValue, true)
        XCTAssertThrowsError(try passwords(instance, "add", ["site": "http://insecure.example", "username": "x", "password": "y"]),
                             "http on the internet is refused")
        XCTAssertEqual(try passwords(instance, "saved").arrayValue?.compactMap(\.stringValue),
                       ["https://alpha.example ann", "http://localhost:3000 dev"])
        XCTAssertEqual(try passwords(instance, "search", ["text": "ALPHA"]).arrayValue?.compactMap(\.stringValue),
                       ["https://alpha.example ann"], "search ignores case")
        XCTAssertEqual(try passwords(instance, "search", ["text": "dev"]).arrayValue?.count, 1)

        // Edit: another user name moves the item; the old one is gone.
        XCTAssertEqual(try passwords(instance, "edit", ["site": "https://alpha.example", "username": "ann", "newUsername": "anna",
                                                         "password": "pw-one-b"])["ok"]?.boolValue, true)
        XCTAssertEqual(try passwords(instance, "saved").arrayValue?.compactMap(\.stringValue),
                       ["https://alpha.example anna", "http://localhost:3000 dev"])

        // Import: new rows are saved; a changed password only with replace; insecure rows skipped.
        let csv = "name,url,username,password,note\nb,https://beta.example/login,bob,pw-three,\n"
            + "a,https://alpha.example,anna,pw-changed,\nc,http://plain.example,carl,z,\n"
        let kept = try passwords(instance, "import", ["csv": .string(csv)])
        XCTAssertEqual(kept["saved"]?.intValue, 1)
        XCTAssertEqual(kept["changed"]?.intValue, 1)
        XCTAssertEqual(kept["skipped"]?.intValue, 1)
        let replaced = try passwords(instance, "import", ["csv": .string(csv), "replace": true])
        XCTAssertEqual(replaced["saved"]?.intValue, 1, "the changed one replaced")
        XCTAssertEqual(replaced["same"]?.intValue, 1, "beta was saved already")

        // Export: 0600, Chrome's format, every password as saved.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cmds-managers-e2e-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("export.csv")
        XCTAssertEqual(try passwords(instance, "export", ["path": .string(file.path)])["count"]?.intValue, 3)
        let permissions = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(permissions?.intValue, 0o600, "only the user can read the export")
        let exported = try PasswordCSV.parse(String(contentsOf: file, encoding: .utf8)).records
        XCTAssertEqual(Set(exported.map { "\($0.site.origin) \($0.username) \($0.password)" }),
                       ["https://alpha.example anna pw-changed", "http://localhost:3000 dev pw-two", "https://beta.example bob pw-three"])
    }

    func testLoginProfileManager() throws {
        let instance = try SyncE2EInstance(pairingVariable: "CMDS_MANAGERS_E2E_PAIRING")
        let suffix = String(Int.random(in: 1000...9999))
        let first = "e2e-a-\(suffix)", second = "e2e-b-\(suffix)"
        defer {
            _ = try? profiles(instance, "remove", ["profile": .string(first)])
            _ = try? profiles(instance, "remove", ["profile": .string(second)])
        }
        func rows() throws -> [String] { try profiles(instance, "state")["profiles"]?.arrayValue?.compactMap(\.stringValue) ?? [] }

        _ = try profiles(instance, "create", ["profile": .string(first)])
        let created = try rows()
        XCTAssertTrue(created.contains("\(first): —"), "\(created)")
        XCTAssertThrowsError(try profiles(instance, "create", ["profile": .string(first)]), "the name is taken")

        _ = try profiles(instance, "rename", ["profile": .string(first), "name": .string(second)])
        XCTAssertFalse(try rows().contains { $0.hasPrefix(first + ":") })
        XCTAssertTrue(try rows().contains { $0.hasPrefix(second + ":") })

        // A workspace that chose the profile: its new browser pane opens in it; the profile cannot be removed then.
        let (workspaceID, terminalID) = try instance.createWorkspace(title: "e2e-profiles")
        defer { instance.closeWorkspace(workspaceID) }
        let chosen = try profiles(instance, "choose", ["workspace": .string(workspaceID), "profile": .string(second)])
        XCTAssertEqual(chosen["workspaces"]?[workspaceID]?.stringValue, second)
        let opened = try instance.api.call("browser.open", params: ["pane": .string(terminalID), "url": "about:blank", "focus": false])
        let browserID = try XCTUnwrap(opened["pane"]?.stringValue ?? opened["id"]?.stringValue, "\(opened)")
        let state = try instance.api.call("browser.profile", params: ["pane": .string(browserID)])
        XCTAssertEqual(state["profile"]?.stringValue, second)
        let used = try rows()
        // The usage text is in the instance's language: "1 panes · default of 1 workspaces" / "1 ペイン · …".
        XCTAssertTrue(used.contains { $0.hasPrefix("\(second): 1 ") && $0.contains(" · ") }, "\(used)")
        XCTAssertThrowsError(try profiles(instance, "remove", ["profile": .string(second)]), "in use")

        // Renaming a profile in use: the pane follows without reloading.
        _ = try profiles(instance, "rename", ["profile": .string(second), "name": .string(first)])
        XCTAssertEqual(try instance.api.call("browser.profile", params: ["pane": .string(browserID)])["profile"]?.stringValue, first)
        XCTAssertEqual(try profiles(instance, "state")["workspaces"]?[workspaceID]?.stringValue, first)

        // Website data of the profile can be listed (empty for about:blank) and cleared.
        XCTAssertNotNil(try profiles(instance, "sites", ["profile": .string(first)]).arrayValue)
        _ = try profiles(instance, "clearSites", ["profile": .string(first), "sites": ["example.com"]])

        // Back to automatic; once the pane is closed the profile can be removed.
        XCTAssertEqual(try profiles(instance, "choose", ["workspace": .string(workspaceID)])["workspaces"]?[workspaceID], .null)
        _ = try instance.api.call("pane.close", params: ["pane": .string(browserID)])
        _ = try profiles(instance, "remove", ["profile": .string(first)])
        XCTAssertFalse(try rows().contains { $0.hasPrefix(first + ":") })
    }
}
