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

    private func deliveries(_ parking: inout CodexHookParking, _ panes: [CodexHook.Pane], lastHookAt: [String: Date] = [:],
                            servicePanes: Set<String> = [], now seconds: TimeInterval) -> [CodexHookParking.Delivery] {
        parking.replay(panes: panes, lastHookAt: lastHookAt, servicePanes: servicePanes, now: at(seconds)).deliveries
    }

    func testEventBeforeTheFirstScanReachesTheNewPane() {
        var parking = CodexHookParking()
        // Codex started at -1 s; its first PermissionRequest comes before any scan has listed the pane.
        parking.park(hook("PermissionRequest", session: "new", at: 0))
        // A scan that has not seen it yet: it waits.
        XCTAssertTrue(deliveries(&parking, [], now: 0.5).isEmpty)
        XCTAssertEqual(parking.parked.count, 1)
        // The next scan lists the pane (no session known yet: no usage in its session file).
        let found = deliveries(&parking, [pane("p1", started: -1)], now: 2)
        XCTAssertEqual(found.map(\.paneID), ["p1"])
        XCTAssertEqual(found.first?.hook.arrivedAt, at(0), "applied with its own time")
        XCTAssertEqual(found.first?.hook.payload.eventName, "PermissionRequest")
        XCTAssertTrue(parking.parked.isEmpty)
    }

    func testNewSessionNextToAPaneHoldingItsFilesWaitsForItsSession() {
        var parking = CodexHookParking()
        parking.park(hook("Stop", session: "fresh", at: 0))
        // The older pane holds its own files and may have run `/new`: neither pane yet.
        let old = CodexHook.Pane(paneID: "old", cwd: "/w", sessionID: "s-old", started: at(-900), holdsOwnFiles: true)
        XCTAssertTrue(deliveries(&parking, [old, pane("new", started: -2)], now: 2).isEmpty)
        // The next scan matched the new session file to the new pane.
        XCTAssertEqual(deliveries(&parking, [old, pane("new", session: "fresh", started: -2)], now: 4).map(\.paneID), ["new"])
    }

    func testNewSessionNextToADaemonPaneGoesToTheNewPaneAtOnce() {
        var parking = CodexHookParking()
        parking.park(hook("UserPromptSubmit", session: "fresh", at: 0))
        let found = deliveries(&parking, [pane("old", session: "s-old", started: -900), pane("new", started: -2)], now: 2)
        XCTAssertEqual(found.map(\.paneID), ["new"])
    }

    func testEventWhoseSessionNeverBecomesKnownGetsTheLastTryAtMaxAge() {
        var parking = CodexHookParking()
        parking.park(hook("PermissionRequest", session: "fresh", at: 0))
        let old = CodexHook.Pane(paneID: "old", cwd: "/w", sessionID: "s-old", started: at(-900), holdsOwnFiles: true)
        let panes = [old, pane("new", started: -2)]
        XCTAssertTrue(deliveries(&parking, panes, now: 2).isEmpty)
        XCTAssertTrue(deliveries(&parking, panes, now: CodexHookParking.maxAge).isEmpty)
        XCTAssertEqual(parking.parked.count, 1)
        // Waited maxAge: the rule from before #1162 (the only new pane, ignoring known ones).
        let last = deliveries(&parking, panes, now: CodexHookParking.maxAge + 1)
        XCTAssertEqual(last.map(\.paneID), ["new"])
        XCTAssertEqual(last.first?.hook.arrivedAt, at(0))
        XCTAssertTrue(parking.parked.isEmpty)
    }

    func testNotDeliveredToACodexStartedAfterTheEvent() {
        var parking = CodexHookParking()
        // An event from a Codex in no pane of ours (a TUI elsewhere sharing the daemon) in /w; then a Codex starts in
        // a pane in /w.
        parking.park(hook("PermissionRequest", session: "elsewhere", at: 0))
        XCTAssertTrue(deliveries(&parking, [pane("p2", started: 1)], now: 2).isEmpty)
        XCTAssertTrue(deliveries(&parking, [pane("p2", started: 1)], now: 4).isEmpty)
        // Not when that Codex later resumes the session either.
        XCTAssertTrue(deliveries(&parking, [pane("p2", session: "elsewhere", started: 1)], now: 6).isEmpty)
        // Gone after `maxAge`.
        XCTAssertTrue(deliveries(&parking, [pane("p2", started: 1)], now: CodexHookParking.maxAge + 0.1).isEmpty)
        XCTAssertTrue(parking.parked.isEmpty)
    }

    func testTwoNewPanesWithADaemonWaitInsteadOfTakingTheEnvironmentPane() {
        var parking = CodexHookParking()
        parking.park(hook("PermissionRequest", session: "new", env: "a", at: 0))
        let panes = [pane("a", started: -5), pane("b", started: -1)]
        // A Codex service (the app-server daemon) was started from pane a: its variable says nothing of the hook.
        XCTAssertTrue(deliveries(&parking, panes, servicePanes: ["a"], now: 2).isEmpty)
        XCTAssertEqual(parking.parked.count, 1)
        // A daemon started elsewhere (without a pane) or none: the environment is the hook's own.
        XCTAssertEqual(deliveries(&parking, panes, servicePanes: ["zz"], now: 4).map(\.paneID), ["a"])
        parking.park(hook("Stop", session: "new2", env: nil, at: 5))
        XCTAssertTrue(deliveries(&parking, panes, now: 6).isEmpty, "no environment pane: two candidates")
    }

    func testAnsweredPermissionRequestDoesNotNotify() {
        var parking = CodexHookParking()
        parking.park(hook("PermissionRequest", session: "new", at: 0))
        parking.park(hook("PreToolUse", session: "new", at: 1))
        let found = deliveries(&parking, [pane("p1", started: -1)], now: 2)
        XCTAssertEqual(found.map(\.hook.payload.eventName), ["PreToolUse"])
        XCTAssertTrue(parking.parked.isEmpty)
    }

    func testLaterEventOnThePaneWinsWithoutSessionIDs() {
        // Stop then UserPromptSubmit, no session ids: the later event on the pane wins.
        var parking = CodexHookParking()
        parking.park(hook("Stop", session: nil, at: 0))
        parking.park(hook("UserPromptSubmit", session: nil, at: 0.4))
        let found = deliveries(&parking, [pane("p1", started: -5)], now: 2)
        XCTAssertEqual(found.map(\.hook.payload.eventName), ["UserPromptSubmit"])
    }

    func testSupersededWorkingEventsStillCountAsWork() {
        var parking = CodexHookParking()
        parking.park(hook("UserPromptSubmit", session: "new", at: 0))
        parking.park(hook("Stop", session: "new", at: 1))
        let replay = parking.replay(panes: [pane("p1", started: -1)], lastHookAt: [:], now: at(2))
        XCTAssertEqual(replay.deliveries.map(\.hook.payload.eventName), ["Stop"])
        XCTAssertEqual(replay.worked, [.init(paneID: "p1", at: at(0))])
        // Superseded by a later event already on the pane: also work.
        parking.park(hook("PreToolUse", session: "new", at: 3))
        let later = parking.replay(panes: [pane("p1", started: -1)], lastHookAt: ["p1": at(3.5)], now: at(4))
        XCTAssertTrue(later.deliveries.isEmpty)
        XCTAssertEqual(later.worked, [.init(paneID: "p1", at: at(3))])
    }

    func testLaterEventAppliedDirectlySupersedesAParkedOne() {
        var parking = CodexHookParking()
        parking.park(hook("PermissionRequest", session: "s1", at: 0))
        parking.park(hook("Stop", session: "s2", at: 0.2))
        // A later event of s1 found its pane at once: the parked one of s1 no longer holds.
        parking.noteApplied(sessionID: "s1", at: at(1))
        XCTAssertEqual(parking.parked.map(\.payload.sessionID), ["s2"])
        // The pane had a later event applied than the parked one (another session of the same pane).
        XCTAssertTrue(deliveries(&parking, [pane("p1", started: -5)], lastHookAt: ["p1": at(0.5)], now: 2).isEmpty)
        XCTAssertTrue(parking.parked.isEmpty)
    }

    func testAppliedEventKeepsAParkedOneOfAnotherSessionAndAnOlderPaneHook() {
        var parking = CodexHookParking()
        parking.park(hook("Stop", session: "s2", at: 1))
        parking.noteApplied(sessionID: "s1", at: at(1.5))
        let found = deliveries(&parking, [pane("p1", started: -5)], lastHookAt: ["p1": at(0.5)], now: 2)
        XCTAssertEqual(found.map(\.hook.payload.eventName), ["Stop"])
    }

    func testAPaneHookAfterADeliveryCoversTheSession() {
        // Without a per-session record: a delivered event sets the pane's last hook, which keeps out an older one.
        var parking = CodexHookParking()
        parking.park(hook("UserPromptSubmit", session: "s1", at: 0))
        XCTAssertEqual(deliveries(&parking, [pane("p1", started: -5)], now: 2).count, 1)
        parking.park(hook("PermissionRequest", session: "s1", at: -0.5)) // arrived earlier, parked late
        XCTAssertTrue(deliveries(&parking, [pane("p1", session: "s1", started: -5)], lastHookAt: ["p1": at(0)], now: 3).isEmpty)
    }

    func testAmbiguousFolderWaitsForTheSession() {
        var parking = CodexHookParking()
        parking.park(hook("Stop", session: "s9", at: 0))
        let both = [pane("a", started: -30), pane("b", started: -20)]
        XCTAssertTrue(deliveries(&parking, both, now: 2).isEmpty)
        XCTAssertEqual(parking.parked.count, 1)
        // The next scan matched s9's session file to b.
        let known = [pane("a", started: -30), pane("b", session: "s9", started: -20)]
        XCTAssertEqual(deliveries(&parking, known, now: 4).map(\.paneID), ["b"])
    }

    func testNeverMatchingStreamStaysBoundedAndDoesNotKeepOutALaterMatch() {
        var parking = CodexHookParking()
        let panes = [pane("p1", started: -100)]
        // A TUI elsewhere sends 10 events a second in a folder with no Codex pane; a scan every 2 s.
        for i in 0..<200 {
            let seconds = Double(i) * 0.1
            parking.park(hook("PreToolUse", session: "external", cwd: "/elsewhere", at: seconds), panes: panes)
            XCTAssertLessThanOrEqual(parking.parked.count, CodexHookParking.capacity)
            if i % 20 == 0 { XCTAssertTrue(deliveries(&parking, panes, now: seconds).isEmpty) }
            XCTAssertTrue(parking.parked.allSatisfy { at(seconds).timeIntervalSince($0.arrivedAt) <= CodexHookParking.maxAge })
        }
        // An event of our pane in between is still delivered (no ignore list).
        parking.park(hook("Stop", session: "ours", cwd: "/w", at: 20), panes: panes)
        XCTAssertEqual(deliveries(&parking, panes, now: 21).map(\.paneID), ["p1"])
        // Nothing is kept after maxAge without new events.
        _ = deliveries(&parking, [], now: 40)
        XCTAssertTrue(parking.parked.isEmpty)
    }

    func testFullListDropsEventsForFoldersWithoutCodexFirst() {
        var parking = CodexHookParking()
        let panes = [pane("p1", started: -100)]
        parking.park(hook("Stop", session: "ours", cwd: "/w", at: 0), panes: panes)
        for i in 1...(CodexHookParking.capacity + 5) {
            parking.park(hook("PreToolUse", session: "ext", cwd: "/elsewhere", at: Double(i) * 0.01), panes: panes)
        }
        XCTAssertEqual(parking.parked.count, CodexHookParking.capacity)
        XCTAssertEqual(parking.parked.first?.payload.sessionID, "ours", "the oldest, but in a Codex pane's folder")
        // All in Codex folders: the oldest goes.
        var full = CodexHookParking()
        for i in 0...CodexHookParking.capacity { full.park(hook("PreToolUse", session: "s\(i)", at: Double(i) * 0.01), panes: panes) }
        XCTAssertEqual(full.parked.first?.payload.sessionID, "s1")
    }

    func testDaemonPanesPermissionRequestReachesItsPaneAtMaxAge() {
        // A daemon started from x; x and y are new Codex panes in one folder whose sessions never become known. x's
        // PermissionRequest carries CMDS_PANE_ID=x: not trusted while waiting, master's rule at maxAge.
        var parking = CodexHookParking()
        parking.park(hook("PermissionRequest", session: "sx", env: "x", at: 0))
        let panes = [pane("x", started: -6), pane("y", started: -5)]
        XCTAssertTrue(deliveries(&parking, panes, servicePanes: ["x"], now: 2).isEmpty)
        XCTAssertTrue(deliveries(&parking, panes, servicePanes: ["x"], now: CodexHookParking.maxAge).isEmpty)
        let last = deliveries(&parking, panes, servicePanes: ["x"], now: CodexHookParking.maxAge + 1)
        XCTAssertEqual(last.map(\.paneID), ["x"])
        XCTAssertEqual(last.first?.hook.payload.eventName, "PermissionRequest")
    }

    func testFullListKeepsNotificationsOverSupersededAndWorkingEvents() {
        let panes = [pane("p1", started: -100)]
        var parking = CodexHookParking()
        parking.park(hook("PermissionRequest", session: "a", at: 0), panes: panes)
        parking.park(hook("Stop", session: "b", at: 0.1), panes: panes)
        parking.park(hook("PermissionRequest", session: "b", at: 0.15), panes: panes) // supersedes b's Stop
        for i in 0..<(CodexHookParking.capacity - 3) {
            parking.park(hook("PreToolUse", session: "w\(i)", at: 0.2 + Double(i) * 0.01), panes: panes)
        }
        XCTAssertEqual(parking.parked.count, CodexHookParking.capacity)
        // Over the cap: b's superseded Stop goes first, then working events, never a's PermissionRequest.
        parking.park(hook("PreToolUse", session: "w-last", at: 1), panes: panes)
        XCTAssertFalse(parking.parked.contains { $0.payload.sessionID == "b" && $0.payload.eventName == "Stop" })
        parking.park(hook("Stop", session: "c", at: 1.1), panes: panes)
        XCTAssertEqual(parking.parked.count, CodexHookParking.capacity)
        XCTAssertEqual(parking.parked.first?.payload.sessionID, "a")
        XCTAssertFalse(parking.parked.contains { $0.payload.sessionID == "w0" }, "the oldest working event went")
        XCTAssertTrue(parking.parked.contains { $0.payload.sessionID == "c" })
    }

    func testNotificationHoldsUnlessThePaneWorkedOrWasAnsweredClearlyAfter() {
        var signals = AgentSignals()
        signals.hookBusyFollowsSpinner = true
        // Nothing after the event: the PermissionRequest still holds.
        XCTAssertTrue(signals.notificationHolds(state: .needsInput, arrivedAt: at(0)))
        // Typing before it, or within a second of it, does not answer it; typing later does.
        signals.keyInputAt = at(-1)
        XCTAssertTrue(signals.notificationHolds(state: .needsInput, arrivedAt: at(0)))
        signals.keyInputAt = at(0.8)
        XCTAssertTrue(signals.notificationHolds(state: .needsInput, arrivedAt: at(0)))
        signals.keyInputAt = at(1.5)
        XCTAssertFalse(signals.notificationHolds(state: .needsInput, arrivedAt: at(0)))
        XCTAssertFalse(signals.notificationHolds(state: .finished, arrivedAt: at(0)))
        signals.keyInputAt = nil
        // Codex runs the hook while its spinner still turns: frames up to `reportGrace` after it do not count.
        signals.titleGlyph = .busy
        signals.titleChangedAt = at(-5)
        signals.titleAnimatedAt = at(0.01)
        XCTAssertTrue(signals.notificationHolds(state: .needsInput, arrivedAt: at(0)))
        signals.titleAnimatedAt = at(1.5)
        XCTAssertTrue(signals.notificationHolds(state: .finished, arrivedAt: at(0)))
        // Frames clearly after it: the prompt was answered and Codex works again.
        signals.titleAnimatedAt = at(AgentSignals.reportGrace + 0.5)
        XCTAssertFalse(signals.notificationHolds(state: .needsInput, arrivedAt: at(0)))
        // A usage change clearly after it too.
        signals.titleAnimatedAt = at(-2)
        signals.titleGlyph = nil
        signals.reportChangedAt = at(4)
        XCTAssertFalse(signals.notificationHolds(state: .finished, arrivedAt: at(0)))
    }
}
