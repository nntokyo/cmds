import Foundation
import XCTest
@testable import CmdsCore

/// Asking the assistant from a phone (`SyncFeature.assistant`, #243 P3a) end to end against an isolated DEBUG instance
/// on macOS 26+ (docs/internals/testing.md "Sync against an isolated instance"): set `CMDS_ASSISTANT_E2E_PAIRING` to
/// its `sync-test-pairing.txt`. The assistant is driven with `debug.assistant` muted and off screen, without a
/// microphone (`on` never starts one). Checks: off → refused; on → an answer, not spoken on the Mac and shown as from
/// the phone; paused → answered and paused again; empty → invalid; a request that would start a session → `onMac`, and
/// while that card waits a "yes" from the phone does not confirm it. Turns the assistant off at the end.
final class SyncAssistantE2ETests: XCTestCase {
    private func updates(_ phone: SyncE2EPhone, id: String, timeout: TimeInterval = 60) throws -> [ServerMessage.AssistantUpdate] {
        var seen: [ServerMessage.AssistantUpdate] = []
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if case .assistantUpdate(let update) = try phone.next(timeout: max(0.1, deadline.timeIntervalSinceNow)),
               update.id == id {
                seen.append(update)
                if update.isFinal { return seen }
            }
        }
        throw SyncE2EFailure("no final assistantUpdate for \(id); got \(seen)")
    }

    private func ask(_ phone: SyncE2EPhone, _ text: String, id: String = UUID().uuidString) throws -> [ServerMessage.AssistantUpdate] {
        try phone.send(.assistantAsk(.init(id: id, text: text, spoken: true)))
        return try updates(phone, id: id)
    }

    private func state(_ instance: SyncE2EInstance) throws -> JSONValue {
        try instance.api.call("debug.assistant", params: ["action": "state"])
    }

    func testPhoneAsksTheAssistant() throws {
        let instance = try SyncE2EInstance(pairingVariable: "CMDS_ASSISTANT_E2E_PAIRING")
        let phone = try SyncE2EPhone(instance, hello: .init(deviceName: "Assistant Phone", deviceID: "assistant-test",
                                                            features: [SyncFeature.assistant],
                                                            pairingCode: instance.payload.code))
        guard phone.welcome.features?.contains(SyncFeature.assistant) == true else {
            throw XCTSkip("this Mac has no assistant (macOS 26+)")
        }
        defer { _ = try? instance.api.call("debug.assistant", params: ["action": "off"]) }

        _ = try instance.api.call("debug.assistant", params: ["action": "off"])
        let off = try ask(phone, "status")
        XCTAssertEqual(off.first?.state, .thinking)
        XCTAssertEqual(off.last?.state, .refused)
        XCTAssertEqual(off.last?.refusal, .off)

        _ = try instance.api.call("debug.assistant", params: ["action": "on", "mute": false, "offscreen": true,
                                                              "web": false, "interpreter": false, "showWhileWaiting": false])
        let empty = try ask(phone, "   ")
        XCTAssertEqual(empty.map(\.state), [.refused])
        XCTAssertEqual(empty.last?.refusal, .invalid)

        let status = try ask(phone, "status")
        XCTAssertEqual(status.last?.state, .answer, "\(status)")
        XCTAssertFalse(status.last?.text?.isEmpty ?? true)
        let afterStatus = try state(instance)
        // Not spoken on the Mac even with the assistant's voice on (the phone speaks it).
        XCTAssertEqual(afterStatus["voiceActive"]?.boolValue, false)
        XCTAssertEqual(afterStatus["hud"]?["transcript"]?.stringValue?.contains("Assistant Phone"), true,
                       "\(String(describing: afterStatus["hud"]))")

        // Paused (the Mac's microphone): still answered, and paused again afterwards.
        _ = try instance.api.call("debug.assistant", params: ["action": "pause"])
        let paused = try ask(phone, "status")
        XCTAssertEqual(paused.last?.state, .answer, "\(paused)")
        let deadline = Date().addingTimeInterval(10)
        var phase = ""
        while Date() < deadline {
            phase = try state(instance)["phase"]?.stringValue ?? ""
            if phase == "paused" { break }
            Thread.sleep(forTimeInterval: 0.3)
        }
        XCTAssertEqual(phase, "paused")
        _ = try instance.api.call("debug.assistant", params: ["action": "resume"])

        // Something it would do: the card waits on the Mac, and a "yes" from the phone does not confirm it.
        let (workspaceID, _) = try instance.createWorkspace(title: "e2eassist")
        defer { instance.closeWorkspace(workspaceID) }
        let start = try ask(phone, "start claude in e2eassist")
        XCTAssertEqual(start.last?.state, .onMac, "\(start)")
        XCTAssertNotNil(try state(instance)["pending"].flatMap { $0 == .null ? nil : $0 })
        let yes = try ask(phone, "yes")
        XCTAssertEqual(yes.last?.state, .onMac)
        XCTAssertNotNil(try state(instance)["pending"].flatMap { $0 == .null ? nil : $0 }, "the phone's yes confirmed the Mac's card")
        _ = try instance.api.call("debug.assistant", params: ["action": "key", "key": "cancel"])
    }
}
