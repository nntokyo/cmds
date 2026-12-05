import Foundation
import XCTest
@testable import CmdsCore

/// Asking the assistant from a phone (`SyncFeature.assistant`, #243 P3a) end to end against an isolated DEBUG instance
/// on macOS 26+ (docs/internals/testing.md "Sync against an isolated instance"): set `CMDS_ASSISTANT_E2E_PAIRING` to
/// its `sync-test-pairing.txt`. The assistant is driven with `debug.assistant` muted and off screen, without a
/// microphone (`on` never starts one). Checks: off → refused; on → an answer, not spoken on the Mac and shown as from
/// the phone; paused → answered and paused again; empty → invalid. Cards (P3b): the phone's request that would type
/// into a pane gets a `card`; Cancel on the phone drops it (also a card that needs a click on the Mac), Confirm types
/// the text, Return on the Mac answers it too; a card made on the Mac gets `onMac` and a "yes" from the phone does not
/// confirm it. A spoken answer (P3c) confirms a card without cautions and not one that needs a tap. Turns the
/// assistant off at the end.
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

    /// Asks and waits for the request's card.
    private func card(_ phone: SyncE2EPhone, _ text: String) throws -> (id: String, update: ServerMessage.AssistantUpdate) {
        let id = UUID().uuidString
        try phone.send(.assistantAsk(.init(id: id, text: text, spoken: false)))
        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline {
            if case .assistantUpdate(let update) = try phone.next(timeout: max(0.1, deadline.timeIntervalSinceNow)), update.id == id {
                if update.state == .card { return (id, update) }
                if update.isFinal { throw SyncE2EFailure("no card for \(text): \(update)") }
            }
        }
        throw SyncE2EFailure("no card for \(text)")
    }

    private func paneText(_ instance: SyncE2EInstance, _ paneID: String) throws -> String {
        try instance.api.call("pane.read_text", params: ["pane": .string(paneID), "scrollback": .number(10_000)])["text"]?.stringValue ?? ""
    }

    private func state(_ instance: SyncE2EInstance) throws -> JSONValue {
        try instance.api.call("debug.assistant", params: ["action": "state"])
    }

    /// A card waits on the Mac.
    private func hasCard(_ instance: SyncE2EInstance) throws -> Bool {
        guard let pending = try state(instance)["pending"] else { return false }
        return pending != .null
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

        let (workspaceID, paneID) = try instance.createWorkspace(title: "e2eassist")
        defer { instance.closeWorkspace(workspaceID) }

        // A card the phone made: Cancel on the phone drops it, even one that needs a click on the Mac.
        let risky = try card(phone, "send rm -rf e2e-phone-card to e2eassist")
        XCTAssertEqual(risky.update.card?.items.first?.text, "rm -rf e2e-phone-card")
        XCTAssertEqual(risky.update.card?.items.first?.workspace, "e2eassist")
        XCTAssertEqual(risky.update.card?.reasons.contains("destructive"), true)
        XCTAssertTrue(try hasCard(instance))
        // A spoken yes on the phone does not confirm it (#243 P3c): it needs a tap.
        try phone.send(.assistantCard(.init(id: risky.id, confirm: true, spoken: true)))
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertTrue(try hasCard(instance), "a spoken yes confirmed a card that needs a tap")
        try phone.send(.assistantCard(.init(id: risky.id, confirm: false)))
        let cancelled = try updates(phone, id: risky.id)
        XCTAssertEqual(cancelled.last?.state, .answer, "\(cancelled)")
        XCTAssertFalse(try hasCard(instance))
        XCTAssertFalse(try paneText(instance, paneID).contains("e2e-phone-card"))

        // Confirm on the phone: the text is typed into the pane, and nothing is spoken on the Mac.
        let marker = "phonecard\(Int.random(in: 1000...9999))"
        let send = try card(phone, "send echo \(marker) to e2eassist")
        XCTAssertEqual(send.update.card?.reasons, [])
        // The question has no "Confirm by voice or press Return." (the phone has buttons).
        XCTAssertFalse(send.update.text?.isEmpty ?? true)
        XCTAssertFalse(send.update.text?.contains("Return") ?? true, send.update.text ?? "")
        try phone.send(.assistantCard(.init(id: send.id, confirm: true)))
        let sent = try updates(phone, id: send.id)
        XCTAssertEqual(sent.last?.state, .answer, "\(sent)")
        XCTAssertEqual(try state(instance)["voiceActive"]?.boolValue, false)
        var typed = false
        let typedBy = Date().addingTimeInterval(10)
        while Date() < typedBy, !typed {
            typed = try paneText(instance, paneID).components(separatedBy: marker).count >= 3 // the command and its output
            if !typed { Thread.sleep(forTimeInterval: 0.3) }
        }
        XCTAssertTrue(typed, "the confirmed text did not run in the pane")

        // Return on the Mac answers the phone's card too; the phone gets the outcome.
        let onMacKey = try card(phone, "send echo mac-key-\(marker) to e2eassist")
        _ = try instance.api.call("debug.assistant", params: ["action": "key", "key": "confirm"])
        XCTAssertEqual(try updates(phone, id: onMacKey.id).last?.state, .answer)
        // A late tap on the phone changes nothing.
        try phone.send(.assistantCard(.init(id: onMacKey.id, confirm: false)))

        // A spoken yes on the phone confirms a card without cautions (#243 P3c).
        let byVoice = try card(phone, "send echo voice-\(marker) to e2eassist")
        XCTAssertEqual(byVoice.update.card?.reasons, [])
        try phone.send(.assistantCard(.init(id: byVoice.id, confirm: true, spoken: true)))
        XCTAssertEqual(try updates(phone, id: byVoice.id).last?.state, .answer)
        var spokenTyped = false
        let spokenBy = Date().addingTimeInterval(10)
        while Date() < spokenBy, !spokenTyped {
            spokenTyped = try paneText(instance, paneID).contains("voice-\(marker)")
            if !spokenTyped { Thread.sleep(forTimeInterval: 0.3) }
        }
        XCTAssertTrue(spokenTyped, "the card confirmed by voice did not run in the pane")

        // A card made on the Mac waits there, and a "yes" from the phone does not confirm it.
        _ = try instance.api.call("debug.assistant", params: ["action": "hotkey"])
        _ = try instance.api.call("debug.assistant", params: ["action": "hear", "text": "send echo from-the-mac to e2eassist"])
        let macCardBy = Date().addingTimeInterval(20)
        while Date() < macCardBy, try !hasCard(instance) {
            Thread.sleep(forTimeInterval: 0.3)
        }
        XCTAssertTrue(try hasCard(instance), "no card from the Mac's request")
        let yes = try ask(phone, "yes")
        XCTAssertEqual(yes.last?.state, .onMac)
        XCTAssertTrue(try hasCard(instance), "the phone's yes confirmed the Mac's card")
        _ = try instance.api.call("debug.assistant", params: ["action": "key", "key": "cancel"])
    }
}
