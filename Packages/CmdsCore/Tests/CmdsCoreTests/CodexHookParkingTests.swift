import XCTest
@testable import CmdsCore

/// Codex hook events that arrive before cmds knows their pane (#1162).
final class CodexHookParkingTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    private func hook(_ name: String, session: String? = "s1", cwd: String? = "/w", env: String? = nil,
                      at seconds: TimeInterval) -> CodexHookParking.Hook {
        var input: [String: JSONValue] = ["hook_event_name": .string(name)]
        if let session { input["session_id"] = .string(session) }
        if let cwd { input["cwd"] = .string(cwd) }
        if name == "PermissionRequest" { input["message"] = .string("rm -rf build") }
        let payload = CodexHook.payload(fromForwarded: .object(input))!
        return .init(payload: payload, envPane: env, arrivedAt: t0.addingTimeInterval(seconds))
    }

    private func pane(_ id: String, cwd: String? = "/w", session: String? = nil, started seconds: TimeInterval) -> CodexHook.Pane {
        .init(paneID: id, cwd: cwd, sessionID: session, started: t0.addingTimeInterval(seconds))
    }

    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    func testEventBeforeTheFirstScanReachesTheNewPane() {
        var parking = CodexHookParking()
        // Codex started at -1 s; its first PermissionRequest comes before any scan has listed the pane.
        parking.park(hook("PermissionRequest", session: "new", at: 0))
        // A scan that has not seen it yet: it waits.
        XCTAssertTrue(parking.replay(panes: [], lastHookAt: [:], now: at(0.5)).isEmpty)
        XCTAssertEqual(parking.parked.count, 1)
        // The next scan lists the pane (no session known yet: no usage in its session file).
        let deliveries = parking.replay(panes: [pane("p1", started: -1)], lastHookAt: [:], now: at(2))
        XCTAssertEqual(deliveries.map(\.paneID), ["p1"])
        XCTAssertEqual(deliveries.first?.hook.arrivedAt, at(0), "applied with its own time")
        XCTAssertEqual(deliveries.first?.hook.payload.eventName, "PermissionRequest")
        XCTAssertTrue(parking.parked.isEmpty)
    }

    func testPrefersThePaneWithoutASessionOverAnOlderOneInTheFolder() {
        var parking = CodexHookParking()
        parking.park(hook("Stop", session: "fresh", at: 0))
        let panes = [pane("old", session: "s-old", started: -900), pane("new", started: -2)]
        XCTAssertEqual(parking.replay(panes: panes, lastHookAt: [:], now: at(2)).map(\.paneID), ["new"])
    }

    func testNotDeliveredToACodexStartedAfterTheEvent() {
        var parking = CodexHookParking()
        // An event from a Codex in no pane of ours (a TUI elsewhere sharing the daemon) in /w; then a Codex starts in
        // a pane in /w.
        parking.park(hook("PermissionRequest", session: "elsewhere", at: 0))
        XCTAssertTrue(parking.replay(panes: [pane("p2", started: 1)], lastHookAt: [:], now: at(2)).isEmpty)
        XCTAssertTrue(parking.replay(panes: [pane("p2", started: 1)], lastHookAt: [:], now: at(4)).isEmpty)
        // Gone after `maxAge`.
        XCTAssertTrue(parking.replay(panes: [pane("p2", started: 1)], lastHookAt: [:],
                                     now: at(CodexHookParking.maxAge + 0.1)).isEmpty)
        XCTAssertTrue(parking.parked.isEmpty)
    }

    func testAnsweredPermissionRequestDoesNotNotify() {
        var parking = CodexHookParking()
        parking.park(hook("PermissionRequest", session: "new", at: 0))
        parking.park(hook("PreToolUse", session: "new", at: 1))
        let deliveries = parking.replay(panes: [pane("p1", started: -1)], lastHookAt: [:], now: at(2))
        XCTAssertEqual(deliveries.map(\.hook.payload.eventName), ["PreToolUse"])
        XCTAssertNil(deliveries.first?.hook.payload.event.notification)
        XCTAssertTrue(parking.parked.isEmpty)
    }

    func testPermissionRequestThenUserPromptSubmitWithoutSessionIDs() {
        // Same pane, no session ids: the later event on the pane wins.
        var parking = CodexHookParking()
        parking.park(hook("Stop", session: nil, at: 0))
        parking.park(hook("UserPromptSubmit", session: nil, at: 0.4))
        let deliveries = parking.replay(panes: [pane("p1", started: -5)], lastHookAt: [:], now: at(2))
        XCTAssertEqual(deliveries.map(\.hook.payload.eventName), ["UserPromptSubmit"])
    }

    func testLaterEventAppliedDirectlySupersedesAParkedOne() {
        var parking = CodexHookParking()
        parking.park(hook("PermissionRequest", session: "s1", at: 0))
        parking.park(hook("Stop", session: "s2", at: 0.2))
        // A later event of s1 found its pane at once: the parked one of s1 no longer holds.
        parking.noteApplied(sessionID: "s1", at: at(1))
        XCTAssertEqual(parking.parked.map(\.payload.sessionID), ["s2"])
        // The pane had a later event applied than the parked one (another session of the same pane).
        XCTAssertTrue(parking.replay(panes: [pane("p1", started: -5)], lastHookAt: ["p1": at(0.5)], now: at(2)).isEmpty)
        XCTAssertTrue(parking.parked.isEmpty)
    }

    func testAppliedEventKeepsAParkedOneOfAnotherSessionAndAnOlderPaneHook() {
        var parking = CodexHookParking()
        parking.park(hook("Stop", session: "s2", at: 1))
        parking.noteApplied(sessionID: "s1", at: at(1.5))
        let deliveries = parking.replay(panes: [pane("p1", started: -5)], lastHookAt: ["p1": at(0.5)], now: at(2))
        XCTAssertEqual(deliveries.map(\.hook.payload.eventName), ["Stop"])
    }

    func testReplayedSessionSupersedesAnOlderParkedEventWaitingLonger() {
        var parking = CodexHookParking()
        // Delivered once: a parked event of that session older than it is not applied later.
        parking.park(hook("UserPromptSubmit", session: "s1", cwd: "/w", at: 0))
        XCTAssertEqual(parking.replay(panes: [pane("p1", started: -5)], lastHookAt: [:], now: at(2)).count, 1)
        parking.park(hook("PermissionRequest", session: "s1", cwd: "/w", at: -0.5)) // arrived earlier, parked late
        XCTAssertTrue(parking.replay(panes: [pane("p1", started: -5)], lastHookAt: [:], now: at(3)).isEmpty)
    }

    func testAmbiguousFolderWaitsForTheSession() {
        var parking = CodexHookParking()
        parking.park(hook("Stop", session: "s9", at: 0))
        let both = [pane("a", started: -30), pane("b", started: -20)]
        XCTAssertTrue(parking.replay(panes: both, lastHookAt: [:], now: at(2)).isEmpty)
        XCTAssertEqual(parking.parked.count, 1)
        // The next scan matched s9's session file to b.
        let known = [pane("a", started: -30), pane("b", session: "s9", started: -20)]
        XCTAssertEqual(parking.replay(panes: known, lastHookAt: [:], now: at(4)).map(\.paneID), ["b"])
    }

    func testNeverMatchingStreamStaysBoundedAndDoesNotKeepOutALaterMatch() {
        var parking = CodexHookParking()
        // A TUI elsewhere sends many events in a folder with no Codex pane; 2 scans per second of them.
        for i in 0..<200 {
            let seconds = Double(i) * 0.1
            parking.park(hook("PreToolUse", session: "external", cwd: "/elsewhere", at: seconds))
            XCTAssertLessThanOrEqual(parking.parked.count, CodexHookParking.capacity)
            if i % 20 == 0 {
                XCTAssertTrue(parking.replay(panes: [pane("p1", started: -100)], lastHookAt: [:], now: at(seconds)).isEmpty)
            }
            XCTAssertTrue(parking.parked.allSatisfy { at(seconds).timeIntervalSince($0.arrivedAt) <= CodexHookParking.maxAge })
        }
        // An event of our pane in between is still delivered (no ignore list).
        parking.park(hook("Stop", session: "ours", cwd: "/w", at: 20))
        let deliveries = parking.replay(panes: [pane("p1", started: -100)], lastHookAt: [:], now: at(21))
        XCTAssertEqual(deliveries.map(\.paneID), ["p1"])
        // Nothing is kept after maxAge without new events.
        _ = parking.replay(panes: [], lastHookAt: [:], now: at(40))
        XCTAssertTrue(parking.parked.isEmpty)
    }

    func testNotificationHoldsUnlessThePaneWorkedSince() {
        var signals = AgentSignals()
        signals.hookBusyFollowsSpinner = true
        // Nothing after the event: the PermissionRequest still holds.
        XCTAssertTrue(CodexHookParking.notificationHolds(signals: signals, state: .needsInput, arrivedAt: at(0), now: at(2)))
        // The title spinner ran after it (the prompt was answered and Codex works).
        signals.titleGlyph = .busy
        signals.titleChangedAt = at(1)
        signals.titleAnimatedAt = at(1.5)
        XCTAssertFalse(CodexHookParking.notificationHolds(signals: signals, state: .needsInput, arrivedAt: at(0), now: at(2)))
        // Spinner frames from before the event do not count.
        signals.titleChangedAt = at(-3)
        signals.titleAnimatedAt = at(-2)
        signals.titleGlyph = nil
        XCTAssertTrue(CodexHookParking.notificationHolds(signals: signals, state: .finished, arrivedAt: at(0), now: at(2)))
    }
}
