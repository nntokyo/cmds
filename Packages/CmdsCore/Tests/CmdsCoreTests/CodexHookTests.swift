import XCTest
@testable import CmdsCore

final class CodexHookTests: XCTestCase {
    private func payload(_ object: [String: Any]) -> CodexHook.Payload? {
        CodexHook.payload(fromHookInput: try! JSONSerialization.data(withJSONObject: object))
    }

    private let common: [String: Any] = [
        "session_id": "019a-thread", "cwd": "/Users/me/src/app", "transcript_path": NSNull(), "model": "gpt-5.5",
        "permission_mode": "default",
    ]

    private func with(_ extra: [String: Any]) -> [String: Any] { common.merging(extra) { $1 } }

    func testWorkingEvents() {
        for name in ["UserPromptSubmit", "PreToolUse", "PostToolUse"] {
            let parsed = payload(with(["hook_event_name": name, "turn_id": "t1", "prompt": "secret prompt"]))
            XCTAssertEqual(parsed?.event, .working, name)
            XCTAssertEqual(parsed?.sessionID, "019a-thread")
            XCTAssertEqual(parsed?.cwd, "/Users/me/src/app")
        }
        XCTAssertEqual(payload(with(["hook_event_name": "Interrupt", "turn_id": "t1"]))?.event, .interrupted)
    }

    func testStopNotifiesWithTheFirstLineOfTheReply() {
        let parsed = payload(with(["hook_event_name": "Stop", "turn_id": "t1", "stop_hook_active": false,
                                   "last_assistant_message": "\nFixed the invoice PDF.\nDetails follow."]))
        XCTAssertEqual(parsed?.event, .finished(.init(title: "Codex", body: "Fixed the invoice PDF.")))
        XCTAssertEqual(payload(with(["hook_event_name": "Stop", "last_assistant_message": NSNull()]))?.event.notification?.body,
                       "Finished")
        XCTAssertNil(payload(with(["hook_event_name": "Stop", "stop_hook_active": true, "last_assistant_message": "x"])))
    }

    func testPermissionRequestSaysWhatCodexWantsToDo() {
        let described = payload(with(["hook_event_name": "PermissionRequest", "tool_name": "Bash",
                                      "tool_input": ["command": "rm -rf build", "description": "Remove the build folder"]]))
        XCTAssertEqual(described?.event, .needsInput(.init(title: "Codex", body: "Remove the build folder")))
        let command = payload(with(["hook_event_name": "PermissionRequest", "tool_name": "Bash",
                                    "tool_input": ["command": "make test", "description": NSNull()]]))
        XCTAssertEqual(command?.event.notification?.body, "make test")
        let array = payload(with(["hook_event_name": "PermissionRequest", "tool_input": ["command": ["git", "push"]]]))
        XCTAssertEqual(array?.event.notification?.body, "git push")
        let tool = payload(with(["hook_event_name": "PermissionRequest", "tool_name": "apply_patch", "tool_input": [:]]))
        XCTAssertEqual(tool?.event.notification?.body, "Approve apply_patch?")
    }

    func testIgnoredInput() {
        // SessionEnd also fires after 30 idle minutes: it must not end the pane's agent.
        for name in ["SessionStart", "SessionEnd", "SubagentStart", "SubagentStop", "PreCompact", "Notification", ""] {
            XCTAssertNil(payload(with(["hook_event_name": name])), name)
        }
        XCTAssertNil(payload(common))
        XCTAssertNil(CodexHook.payload(fromHookInput: Data("not json".utf8)))
        XCTAssertNil(CodexHook.payload(fromHookInput: Data("[1]".utf8)))
    }

    func testForwardedInputCarriesNoPromptOrToolInputAndRoundTrips() throws {
        let original = try XCTUnwrap(payload(with(["hook_event_name": "PermissionRequest", "tool_name": "Bash",
                                                   "tool_input": ["command": "cat ~/.secret", "description": "Read a file"]])))
        let forwarded = CodexHook.forwardedInput(original)
        let text = String(decoding: try JSONEncoder().encode(forwarded), as: UTF8.self)
        XCTAssertFalse(text.contains("secret"))
        XCTAssertFalse(text.contains("gpt-5.5"))
        XCTAssertEqual(CodexHook.payload(fromForwarded: forwarded), original)

        for extra: [String: Any] in [["hook_event_name": "Stop", "last_assistant_message": "Done"],
                                     ["hook_event_name": "UserPromptSubmit", "prompt": "secret prompt"],
                                     ["hook_event_name": "Interrupt"]] {
            let parsed = try XCTUnwrap(payload(with(extra)))
            let forwarded = CodexHook.forwardedInput(parsed)
            XCTAssertFalse(String(decoding: try JSONEncoder().encode(forwarded), as: UTF8.self).contains("secret"))
            XCTAssertEqual(CodexHook.payload(fromForwarded: forwarded), parsed)
        }
        XCTAssertNil(CodexHook.payload(fromForwarded: .object(["hook_event_name": .string("SessionEnd")])))
        XCTAssertNil(CodexHook.payload(fromForwarded: .string("Stop")))
    }

    func testOnlyStopPrintsJSON() {
        func output(_ name: String) -> String? {
            CodexHook.standardOutput(forHookInput: try! JSONSerialization.data(withJSONObject: ["hook_event_name": name]))
        }
        XCTAssertEqual(output("Stop"), "{}")
        XCTAssertEqual(output("SubagentStop"), "{}")
        for name in ["UserPromptSubmit", "PreToolUse", "PermissionRequest", "Interrupt", "SessionStart"] {
            XCTAssertNil(output(name), name)
        }
        XCTAssertNil(CodexHook.standardOutput(forHookInput: Data("x".utf8)))
    }

    func testTargetPaneBySessionThenByDirectory() {
        let panes: [CodexHook.Pane] = [
            .init(paneID: "p1", cwd: "/Users/me/src/app", sessionID: "s1"),
            .init(paneID: "p3", cwd: "/Users/me/src/other", sessionID: nil),
        ]
        // The pane holding the session, whatever CMDS_PANE_ID the (daemon's) hook has.
        XCTAssertEqual(CodexHook.targetPane(sessionID: "s1", cwd: "/Users/me/src/app", envPane: "p3", panes: panes), "p1")
        // A new session: the only pane without a known session in a directory where no other session is known.
        XCTAssertEqual(CodexHook.targetPane(sessionID: "new", cwd: "/private/Users/me/src/other", envPane: nil, panes: panes), "p3")
        // A directory with no such pane, or no Codex pane at all.
        XCTAssertNil(CodexHook.targetPane(sessionID: "new", cwd: "/tmp", envPane: "p3", panes: panes))
        XCTAssertNil(CodexHook.targetPane(sessionID: "s1", cwd: nil, envPane: "p1", panes: []))
    }

    func testNewSessionNextToAKnownOneWaitsOnlyWhenThatPaneHoldsItsFiles() {
        // p1 holds its session files itself: a new session in its folder may be its `/new`, so it cannot be told yet.
        let holding: [CodexHook.Pane] = [
            .init(paneID: "p1", cwd: "/w", sessionID: "s1", holdsOwnFiles: true),
            .init(paneID: "p2", cwd: "/w", sessionID: nil),
        ]
        XCTAssertNil(CodexHook.targetPane(sessionID: "new", cwd: "/w", envPane: nil, panes: holding))
        XCTAssertNil(CodexHook.targetPane(sessionID: nil, cwd: "/w", envPane: nil, panes: holding))
        // On the daemon (no files held): the new pane's first events go to it as before #1162.
        var daemon = holding
        daemon[0].holdsOwnFiles = false
        XCTAssertEqual(CodexHook.targetPane(sessionID: "new", cwd: "/w", envPane: nil, panes: daemon), "p2")
        // The last try after waiting ignores known panes.
        XCTAssertEqual(CodexHook.lastTryPane(cwd: "/w", envPane: nil, arrivedAt: Date(), panes: holding), "p2")
    }

    func testLastTryTakesTheEnvironmentPaneAmongNewPanesAsMasterDid() {
        let arrived = Date(timeIntervalSince1970: 6_000)
        let x = CodexHook.Pane(paneID: "x", cwd: "/w", sessionID: nil, started: arrived.addingTimeInterval(-5))
        let y = CodexHook.Pane(paneID: "y", cwd: "/w", sessionID: nil, started: arrived.addingTimeInterval(-4))
        let known = CodexHook.Pane(paneID: "k", cwd: "/w", sessionID: "s1", started: arrived.addingTimeInterval(-60))
        let late = CodexHook.Pane(paneID: "late", cwd: "/w", sessionID: nil, started: arrived.addingTimeInterval(1))
        XCTAssertEqual(CodexHook.lastTryPane(cwd: "/w", envPane: "x", arrivedAt: arrived, panes: [x, y, known]), "x")
        // Not a pane with a known session, nor one started after the event: then the only-new-pane rule.
        XCTAssertNil(CodexHook.lastTryPane(cwd: "/w", envPane: "k", arrivedAt: arrived, panes: [x, y, known]))
        XCTAssertEqual(CodexHook.lastTryPane(cwd: "/w", envPane: "late", arrivedAt: arrived, panes: [x, late]), "x")
    }

    func testEnvironmentPaneWithAKnownSessionOnTheDaemonIsNotTrusted() {
        // A daemon just respawned from y (not yet among the service panes): y runs a known session on the daemon, so
        // its CMDS_PANE_ID does not pull other panes' new sessions onto it.
        let panes: [CodexHook.Pane] = [
            .init(paneID: "x", cwd: "/w", sessionID: nil),
            .init(paneID: "y", cwd: "/w", sessionID: "s-y"),
        ]
        XCTAssertNotEqual(CodexHook.targetPane(sessionID: "new", cwd: "/w", envPane: "y", envPaneIsOwn: true, panes: panes), "y")
        // Holding its own files, y's variable is its own Codex's (`/new` in y).
        var own = panes
        own[1].holdsOwnFiles = true
        XCTAssertEqual(CodexHook.targetPane(sessionID: "new", cwd: "/w", envPane: "y", envPaneIsOwn: true, panes: own), "y")
    }

    func testLastTryNeedsOneNewPaneStartedBeforeTheEvent() {
        let arrived = Date(timeIntervalSince1970: 5_000)
        let early = CodexHook.Pane(paneID: "early", cwd: "/w", sessionID: nil, started: arrived.addingTimeInterval(-9))
        let late = CodexHook.Pane(paneID: "late", cwd: "/w", sessionID: nil, started: arrived.addingTimeInterval(1))
        let other = CodexHook.Pane(paneID: "other", cwd: "/x", sessionID: nil, started: arrived.addingTimeInterval(-9))
        XCTAssertEqual(CodexHook.lastTryPane(cwd: "/w", envPane: nil, arrivedAt: arrived, panes: [early, late, other]), "early")
        XCTAssertNil(CodexHook.lastTryPane(cwd: "/w", envPane: nil, arrivedAt: arrived, panes: [late, other]))
        var second = early
        second.paneID = "second"
        XCTAssertNil(CodexHook.lastTryPane(cwd: "/w", envPane: nil, arrivedAt: arrived, panes: [early, second]))
    }

    func testEnvironmentPaneOnlyWithoutADaemon() {
        let panes: [CodexHook.Pane] = [
            .init(paneID: "a", cwd: "/w", sessionID: nil),
            .init(paneID: "b", cwd: "/w", sessionID: nil),
            .init(paneID: "c", cwd: "/w", sessionID: "s1", holdsOwnFiles: true),
        ]
        // A shared daemon runs: its CMDS_PANE_ID is the pane that started it, not the hook's. Two candidates: none.
        XCTAssertNil(CodexHook.targetPane(sessionID: "new", cwd: "/w", envPane: "a", envPaneIsOwn: false, panes: panes))
        // No daemon: the hook ran with its own Codex's environment, so its pane is the one (also `/new` in c).
        XCTAssertEqual(CodexHook.targetPane(sessionID: "new", cwd: "/w", envPane: "a", envPaneIsOwn: true, panes: panes), "a")
        XCTAssertEqual(CodexHook.targetPane(sessionID: "new", cwd: "/w", envPane: "c", envPaneIsOwn: true, panes: panes), "c")
        // Not a Codex pane in that directory: not taken.
        XCTAssertNil(CodexHook.targetPane(sessionID: "new", cwd: "/w", envPane: "x", envPaneIsOwn: true, panes: panes))
    }

    func testTargetPaneLeavesOutCodexStartedAfterTheEvent() {
        let arrived = Date(timeIntervalSince1970: 1_000)
        let panes: [CodexHook.Pane] = [
            .init(paneID: "new", cwd: "/w", sessionID: nil, started: arrived.addingTimeInterval(-3)),
            .init(paneID: "later", cwd: "/w", sessionID: nil, started: arrived.addingTimeInterval(0.5)),
        ]
        // A brand-new Codex whose session is not known yet: the pane that started before the event, not the later one.
        XCTAssertEqual(CodexHook.targetPane(sessionID: "s2", cwd: "/w", envPane: nil, arrivedAt: arrived, panes: panes), "new")
        // Even when the environment names the later pane.
        XCTAssertEqual(CodexHook.targetPane(sessionID: "s2", cwd: "/w", envPane: "later", arrivedAt: arrived,
                                            envPaneIsOwn: true, panes: panes), "new")
        // Only a Codex started after the event in that folder: nobody.
        XCTAssertNil(CodexHook.targetPane(sessionID: "s2", cwd: "/w", envPane: nil, arrivedAt: arrived, panes: [panes[1]]))
        // Without an arrival time both stay candidates.
        XCTAssertNil(CodexHook.targetPane(sessionID: "s2", cwd: "/w", envPane: nil, panes: panes))
        // A session match too: a pane that later ran `codex resume s2` does not get the earlier event.
        let resumed = CodexHook.Pane(paneID: "resumed", cwd: "/w", sessionID: "s2", started: arrived.addingTimeInterval(4))
        XCTAssertNil(CodexHook.targetPane(sessionID: "s2", cwd: "/w", envPane: nil, arrivedAt: arrived, panes: [resumed]))
        XCTAssertEqual(CodexHook.targetPane(sessionID: "s2", cwd: "/w", envPane: nil, arrivedAt: arrived.addingTimeInterval(5),
                                            panes: [resumed]), "resumed")
    }

    func testRestartedCodexHasNoKnownSessionUntilItsOwnUsage() {
        let started = Date(timeIntervalSince1970: 2_000)
        let old = started.addingTimeInterval(-60)
        // The old Codex's usage is still on the pane after a restart, no file matched: not its session any more.
        XCTAssertNil(CodexHook.knownSession(usageSessionID: "old", usageUpdatedAt: old, started: started, matchedFile: false))
        // A resumed session whose file is matched keeps its id, however old its usage.
        XCTAssertEqual(CodexHook.knownSession(usageSessionID: "old", usageUpdatedAt: old, started: started, matchedFile: true),
                       "old")
        XCTAssertEqual(CodexHook.knownSession(usageSessionID: "cur", usageUpdatedAt: started.addingTimeInterval(5),
                                              started: started, matchedFile: false), "cur")
        XCTAssertEqual(CodexHook.knownSession(usageSessionID: "cur", usageUpdatedAt: nil, started: started, matchedFile: false),
                       "cur")
        XCTAssertNil(CodexHook.knownSession(usageSessionID: nil, usageUpdatedAt: started, started: started, matchedFile: true))
        // Restarted pane P (old usage) and a new pane Q in the same folder: with the stale session dropped both are
        // candidates, so a hook of P's new session goes to neither (it waits), never to Q alone.
        let arrived = started.addingTimeInterval(1)
        let stale = CodexHook.knownSession(usageSessionID: "old", usageUpdatedAt: old, started: started, matchedFile: false)
        let panes: [CodexHook.Pane] = [
            .init(paneID: "P", cwd: "/w", sessionID: stale, started: started),
            .init(paneID: "Q", cwd: "/w", sessionID: nil, started: started.addingTimeInterval(-0.5)),
        ]
        XCTAssertNil(CodexHook.targetPane(sessionID: "fresh", cwd: "/w", envPane: nil, arrivedAt: arrived, panes: panes))
        XCTAssertNil(CodexHook.lastTryPane(cwd: "/w", envPane: nil, arrivedAt: arrived, panes: panes))
    }
}
