import Foundation
import XCTest
@testable import CmdsCore

/// The saved passwords and login profiles on the phone (`SyncFeature.signIns`) end to end against an isolated DEBUG
/// instance (docs/internals/testing.md "Sync against an isolated instance"): set `CMDS_SIGNINS_E2E_PAIRING` to its
/// `sync-test-pairing.txt`. Passwords are made with `debug.passwords` in the instance's own Keychain namespace (never
/// the live app's) and all deleted at the end. Checks that no message to the phone carries a password, that Remove
/// deletes exactly one, and that a profile made on the phone can be chosen for a workspace.
final class SyncSignInsE2ETests: XCTestCase {
    private func passwords(_ instance: SyncE2EInstance, _ action: String, _ params: [String: JSONValue] = [:]) throws -> JSONValue {
        try instance.api.call("debug.passwords", params: .object(params.merging(["action": .string(action)]) { $1 }))
    }

    private func profiles(_ instance: SyncE2EInstance, _ action: String, _ params: [String: JSONValue] = [:]) throws -> JSONValue {
        try instance.api.call("debug.profiles", params: .object(params.merging(["action": .string(action)]) { $1 }))
    }

    /// The `signIns` answering `id`, with the frame it came in.
    private func signIns(_ phone: SyncE2EPhone, id: String) throws -> (ServerMessage.SignIns, String) {
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if case .signIns(let list) = try phone.next(timeout: max(0.1, deadline.timeIntervalSinceNow)), list.id == id {
                return (list, String(decoding: phone.lastFrame, as: UTF8.self))
            }
        }
        throw SyncE2EFailure("no signIns for \(id)")
    }

    /// Sends `signInAction` and returns its result and the `signIns` after it.
    private func act(_ phone: SyncE2EPhone, _ action: SyncSignIns.Action, site: String? = nil, username: String? = nil,
                     profile: String? = nil, workspace: String? = nil) throws
        -> (ServerMessage.SignInActionResult, ServerMessage.SignIns) {
        // The Mac takes at most 5 sign-ins messages a second from one phone.
        Thread.sleep(forTimeInterval: 0.25)
        let id = UUID().uuidString
        try phone.send(.signInAction(.init(id: id, action: action.rawValue, site: site, username: username,
                                           profile: profile, workspace: workspace)))
        var result: ServerMessage.SignInActionResult?
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            switch try phone.next(timeout: max(0.1, deadline.timeIntervalSinceNow)) {
            case .signInActionResult(let answer) where answer.id == id:
                result = answer
            case .signIns(let list) where list.id == id:
                guard let result else { throw SyncE2EFailure("signIns before the result") }
                return (result, list)
            default:
                continue
            }
        }
        throw SyncE2EFailure("no answer to \(action)")
    }

    func testSignInsOnThePhone() throws {
        let instance = try SyncE2EInstance(pairingVariable: "CMDS_SIGNINS_E2E_PAIRING")
        let suffix = String(Int.random(in: 1000...9999))
        let secret = "SECRETPW\(UUID().uuidString.prefix(8))"
        let profile = "e2e-phone-\(suffix)"
        _ = try passwords(instance, "deleteAll")
        defer {
            _ = try? passwords(instance, "deleteAll")
            _ = try? profiles(instance, "remove", ["profile": .string(profile)])
        }
        _ = try passwords(instance, "add", ["site": "https://alpha.example", "username": "ann", "password": .string(secret + "a")])
        _ = try passwords(instance, "add", ["site": "http://localhost:3000", "username": "dev", "password": .string(secret + "b")])

        let phone = try SyncE2EPhone(instance, hello: .init(deviceName: "sign-ins test", deviceID: "signins-test",
                                                            features: [SyncFeature.signIns],
                                                            pairingCode: instance.payload.code))
        XCTAssertEqual(phone.welcome.features?.contains(SyncFeature.signIns), true)

        // The list: sites and user names, never a password.
        try phone.send(.requestSignIns(.init(id: "first")))
        let (list, frame) = try signIns(phone, id: "first")
        XCTAssertEqual(Set(list.passwords.map { "\($0.site) \($0.username)" }), ["https://alpha.example ann", "http://localhost:3000 dev"])
        XCTAssertTrue(list.passwords.allSatisfy { $0.modified != nil })
        XCTAssertFalse(frame.contains(secret), "a password reached the phone")
        XCTAssertNil(list.profiles.first?.name, "the shared data first")

        // Remove one: exactly that one is gone, on the Mac too.
        let (removed, afterRemove) = try act(phone, .deletePassword, site: "https://alpha.example", username: "ann")
        XCTAssertTrue(removed.ok, removed.message ?? "")
        XCTAssertEqual(afterRemove.passwords.map(\.username), ["dev"])
        XCTAssertEqual(try passwords(instance, "saved").arrayValue?.compactMap(\.stringValue), ["http://localhost:3000 dev"])
        let (missing, _) = try act(phone, .deletePassword, site: "https://alpha.example", username: "ann")
        XCTAssertFalse(missing.ok, "already gone")

        // A profile made on the phone, chosen for a workspace, then back to automatic.
        let (created, afterCreate) = try act(phone, .createProfile, profile: profile)
        XCTAssertTrue(created.ok, created.message ?? "")
        XCTAssertTrue(afterCreate.profiles.contains { $0.name == profile && $0.panes.isEmpty && $0.chosenBy == 0 })
        XCTAssertFalse(try act(phone, .createProfile, profile: profile).0.ok, "the name is taken")

        let (workspaceID, _) = try instance.createWorkspace(title: "e2e-signins")
        defer { instance.closeWorkspace(workspaceID) }
        let (chosen, afterChoose) = try act(phone, .chooseProfile, profile: profile, workspace: workspaceID)
        XCTAssertTrue(chosen.ok, chosen.message ?? "")
        XCTAssertEqual(afterChoose.workspaces.first { $0.id == workspaceID }?.choice, profile)
        XCTAssertEqual(afterChoose.profiles.first { $0.name == profile }?.chosenBy, 1)
        XCTAssertEqual(try profiles(instance, "state")["workspaces"]?[workspaceID]?.stringValue, profile)

        XCTAssertFalse(try act(phone, .chooseProfile, profile: "no-such-\(suffix)", workspace: workspaceID).0.ok)
        XCTAssertFalse(try act(phone, .chooseProfile, profile: profile, workspace: "no-such-workspace").0.ok)
        let (shared, afterShared) = try act(phone, .chooseProfile, profile: "", workspace: workspaceID)
        XCTAssertTrue(shared.ok)
        XCTAssertEqual(afterShared.workspaces.first { $0.id == workspaceID }?.choice, "")
        let (automatic, afterAutomatic) = try act(phone, .chooseProfile, workspace: workspaceID)
        XCTAssertTrue(automatic.ok)
        XCTAssertNil(afterAutomatic.workspaces.first { $0.id == workspaceID }?.choice)

        // Anything else is refused: the phone cannot show, add or edit passwords or rename profiles.
        for action in ["showPassword", "addPassword", "renameProfile", "removeProfile", "export"] {
            Thread.sleep(forTimeInterval: 0.25)
            let id = UUID().uuidString
            try phone.send(.signInAction(.init(id: id, action: action, site: "https://alpha.example", username: "ann",
                                               profile: profile)))
            var answer: ServerMessage.SignInActionResult?
            while answer == nil {
                if case .signInActionResult(let result) = try phone.next(), result.id == id { answer = result }
            }
            XCTAssertEqual(answer?.ok, false, action)
        }
        XCTAssertTrue(try profiles(instance, "state")["profiles"]?.arrayValue?.contains { $0.stringValue?.hasPrefix(profile + ":") == true } == true)
    }

    /// A phone that did not announce the feature is refused; a burst of requests is limited.
    func testSignInsNeedTheFeatureAndArePaced() throws {
        let instance = try SyncE2EInstance(pairingVariable: "CMDS_SIGNINS_E2E_PAIRING")
        let plain = try SyncE2EPhone(instance, hello: .init(deviceName: "sign-ins old test", deviceID: "signins-old-test",
                                                            pairingCode: instance.payload.code))
        try plain.send(.requestSignIns(.init(id: "old")))
        XCTAssertEqual(try plain.nextError(), .badRequest)

        Thread.sleep(forTimeInterval: 1)
        let phone = try SyncE2EPhone(instance, hello: .init(deviceName: "sign-ins burst test", deviceID: "signins-burst-test",
                                                            features: [SyncFeature.signIns], token: plain.welcome.token))
        for index in 0..<8 { try phone.send(.requestSignIns(.init(id: "burst-\(index)"))) }
        var answered = 0, limited = 0
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, answered + limited < 8 {
            switch try phone.next(timeout: max(0.1, deadline.timeIntervalSinceNow)) {
            case .signIns: answered += 1
            case .error(let info) where info.code == .rateLimited: limited += 1
            default: continue
            }
        }
        XCTAssertEqual(answered, 5)
        XCTAssertEqual(limited, 3)
    }
}
