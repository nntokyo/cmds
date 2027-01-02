import XCTest
@testable import CmdsCore

/// docs/internals/orchestration-detail.md 2.2 to 2.5 (#839, #841).
final class TeamBoardTests: XCTestCase {
    private let rule = String(repeating: "─", count: 40)

    /// A Claude Code screen: `body` rows, then the empty input box.
    private func claude(_ body: [String]) -> String {
        (body + [rule, "❯ ", rule, "  ? for shortcuts"]).joined(separator: "\n")
    }

    private func agent(_ kind: MemberKind = .claude, screen: String = "", activity: AgentActivity = .idle,
                       choice: Bool = false, subagent: Bool = false) -> TeamBoard.Observation {
        TeamBoard.Observation(kind: kind, agentNow: true, activity: activity, subagentRunning: subagent,
                              foreground: .agent, choiceOnScreen: choice, screen: screen)
    }

    // MARK: states

    func testAgentStates() {
        XCTAssertEqual(TeamBoard.read(agent(activity: .busy)).state, .working)
        XCTAssertEqual(TeamBoard.read(agent(activity: .idle)).state, .idle)
        XCTAssertEqual(TeamBoard.read(agent(activity: .idle, subagent: true)).state, .background)
        XCTAssertEqual(TeamBoard.read(agent(activity: .needsInput)).state, .asks)
        XCTAssertEqual(TeamBoard.read(agent(activity: .idle, choice: true)).state, .asks)
        // Codex and agy the same way: their activity comes from their own evidence.
        XCTAssertEqual(TeamBoard.read(agent(.codex, activity: .busy)).state, .working)
        XCTAssertEqual(TeamBoard.read(agent(.antigravity, activity: .idle)).state, .idle)
    }

    func testSwitchingWinsOverWhatTheScreenShows() {
        // #858: the switch waits for idle, quits and resumes; a limit line or a busy turn on screen does not matter.
        for base in [agent(activity: .busy), agent(screen: claude(["You've hit your limit · resets 3pm"])), agent(activity: .idle),
                     TeamBoard.Observation(kind: .claude, agentNow: false, foreground: .shell)] {
            var o = base
            o.switching = true
            XCTAssertEqual(TeamBoard.read(o).state, .switching)
        }
        // A prompt waiting in it wins: only the person answers it.
        var asking = agent(activity: .needsInput)
        asking.switching = true
        XCTAssertEqual(TeamBoard.read(asking).state, .asks)
        var choice = agent(activity: .idle, choice: true)
        choice.switching = true
        XCTAssertEqual(TeamBoard.read(choice).state, .asks)
        let member = TeamMember(pane: "p1", workspace: "w1", workspaceTitle: "api", kind: .claude, account: "work",
                                switchingTo: "spare", state: .switching, since: Date())
        XCTAssertEqual(member.stateLabel, "switching→spare")
        XCTAssertEqual(MemberState.switching.rawValue, "switching")
    }

    func testAgentWithoutSpinnerIsWorkingWhileItsScreenChanges() {
        var o = agent(.agent, activity: .none)
        o.screenOnly = true
        o.screenUnchangedFor = 1
        XCTAssertEqual(TeamBoard.read(o).state, .working)
        o.screenUnchangedFor = PaneReadiness.codexIdleTime + 1
        XCTAssertEqual(TeamBoard.read(o).state, .idle)
    }

    func testMemoGivesTheSameAnswersAndReadsAScreenOnce() {
        var memo = TeamReadingMemo()
        func check(_ o: TeamBoard.Observation, pane: String = "p1", misses: Int, line: UInt = #line) {
            let kept = memo.read(pane: pane, o), reading = TeamBoard.read(o)
            XCTAssertEqual(kept.reading, reading, line: line)
            XCTAssertEqual(kept.last, TeamBoard.last(o, state: reading.state), line: line)
            XCTAssertEqual(memo.misses, misses, line: line)
        }
        var o = agent(screen: claude(["⏺ Done."]))
        check(o, misses: 1)
        check(o, misses: 1)
        // What the rules look at changed: worked out again.
        o.activity = .busy
        check(o, misses: 2)
        o.activity = .idle
        o.screen = claude(["You've hit your limit · resets 3pm"])
        check(o, misses: 3)
        o.handledLimitLines = ClaudeLimitDetector.hitLines(screen: o.screen)
        check(o, misses: 4)
        o.reportedTurnError = TurnError(kind: .limit)
        check(o, misses: 5)
        o.switching = true
        check(o, misses: 6)
        check(o, pane: "p2", misses: 7)
        // Claude Code's title says nothing the rules use; another agent's is its `last`.
        o.title = "✳ Fix the tests"
        check(o, misses: 7)
        o.kind = .antigravity
        check(o, misses: 8)
        o.title = "✳ Write the docs"
        check(o, misses: 9)
        o = TeamBoard.Observation(kind: .terminal, agentNow: false, foreground: .shell)
        check(o, misses: 10)
        o.lastCommand = FinishedCommand(seq: 1, exitCode: 1, seconds: 2, finishedAt: Date())
        check(o, misses: 11)
        // The time only by its threshold.
        o = agent(.agent, activity: .none)
        o.screenOnly = true
        o.screenUnchangedFor = 1
        check(o, misses: 12)
        o.screenUnchangedFor = 4
        check(o, misses: 12)
        o.screenUnchangedFor = PaneReadiness.codexIdleTime
        check(o, misses: 13)
        o.screenUnchangedFor = 60
        check(o, misses: 13)
        memo.keep(only: ["p2"])
        check(o, misses: 14)
    }

    func testMemoFillsInTheChoice() {
        var memo = TeamReadingMemo()
        let asking = "Do you trust this folder?\n❯ 1. Yes\n  2. No"
        func choice(_ o: TeamBoard.Observation) -> Bool {
            var o = o
            memo.fillChoice(pane: "p1", &o)
            return o.choiceOnScreen
        }
        XCTAssertTrue(choice(agent(screen: asking)))
        XCTAssertFalse(choice(agent(screen: claude(["⏺ Done."]))))
        // Not looked at for a working agent, nor without one; what was kept then says nothing about the screen.
        var gone = agent(screen: asking)
        gone.agentNow = false
        for unread in [agent(screen: asking, activity: .busy), gone] {
            XCTAssertFalse(choice(unread))
            _ = memo.read(pane: "p1", unread)
            XCTAssertTrue(choice(agent(screen: asking)))
        }
        var switching = agent(screen: asking, activity: .busy)
        switching.switching = true
        XCTAssertTrue(choice(switching), "a prompt wins over the switch")
        // The kept answer, not worked out again; another screen is.
        _ = memo.read(pane: "p1", agent(screen: asking, choice: false))
        XCTAssertFalse(choice(agent(screen: asking)))
        XCTAssertTrue(choice(agent(screen: asking + "\n")))
    }

    func testStoppedOnlyWithTheShellInFront() {
        var o = agent(activity: .none)
        o.agentNow = false
        o.foreground = .shell
        XCTAssertEqual(TeamBoard.read(o).state, .stopped)
        o.foreground = .unknown  // an SSH pane: not known to have stopped
        XCTAssertEqual(TeamBoard.read(o).state, .idle)
    }

    func testTerminalStates() {
        var o = TeamBoard.Observation(kind: .terminal, agentNow: false, foreground: .other, program: "vim")
        XCTAssertEqual(TeamBoard.read(o).state, .working)
        XCTAssertEqual(TeamBoard.last(o, state: .working), "vim")
        o.foreground = .shell
        XCTAssertEqual(TeamBoard.read(o).state, .idle)
        o.lastCommand = FinishedCommand(seq: 2, exitCode: 1, seconds: 42, finishedAt: Date())
        let reading = TeamBoard.read(o)
        XCTAssertEqual(reading.state, .error)
        XCTAssertEqual(reading.error, TurnError(kind: .exit, exitCode: 1))
        o.title = "npm test"
        XCTAssertEqual(TeamBoard.last(o, state: .error), "npm test · exit 1 after 42.0 s")
        o.lastCommand = FinishedCommand(seq: 3, exitCode: 0, seconds: 1, finishedAt: Date())
        XCTAssertEqual(TeamBoard.read(o).state, .idle, "a later command that succeeded clears it")
    }

    // MARK: errors

    func testClaudeTurnErrors() {
        let cases: [(String, TurnError.Kind)] = [
            ("⎿  API Error: 500 {\"type\":\"error\",\"error\":{\"type\":\"api_error\"}}", .api),
            ("⎿  API Error: 529 Overloaded", .api),
            ("⎿  API Error: Connection error.", .network),
            ("Claude went to sleep mid-response. Resend your message", .network),
            ("⎿  OAuth token has expired. Please run /login", .login),
        ]
        for (line, kind) in cases {
            let screen = claude(["> fix the build", "⏺ Looking at the failing test.", line])
            let reading = TeamBoard.read(agent(screen: screen))
            XCTAssertEqual(reading.state, .error, line)
            XCTAssertEqual(reading.error?.kind, kind, line)
            XCTAssertFalse(reading.error?.line?.hasPrefix("⎿") ?? true)
        }
    }

    // MARK: a turn that only repeats its request (#1481). The rows are Claude Code 2.1.358's, from a server that cannot be
    // reached, one that never answers, and one that takes 40 seconds.

    private static let offline = "✻ Can't reach the API server — check your internet or DNS (ENOTFOUND) · retrying in 28s · attempt 7/10"

    func testABusyAgentWithoutAConnectionIsAnErrorUntilDataComes() {
        func read(_ rows: [String]) -> TeamBoard.Reading { TeamBoard.read(agent(screen: claude(["❯ hello"] + rows), activity: .busy)) }
        let offline = read([Self.offline])
        XCTAssertEqual(offline.state, .error)
        XCTAssertEqual(offline.error?.kind, .network)
        XCTAssertEqual(offline.error?.line?.hasPrefix("Can't reach the API server"), true)
        // Back again: the plain spinner, then the reply; also with the old row still above.
        for rows in [["✢ Bloviating… (45s)", "  ⎿  Tip: Use /btw to ask a side question without interrupting Claude"],
                     [Self.offline, "✢ Bloviating… (45s)"], [Self.offline, "⏺ Done."]] {
            XCTAssertEqual(read(rows).state, .working, rows.joined(separator: " / "))
        }
    }

    func testASlowAnswerIsWork() {
        for row in ["· Gesticulating…", "✽ Gesticulating… (35s)", "✶ Drizzling… (4m 10s)"] {
            XCTAssertEqual(TeamBoard.read(agent(screen: claude(["❯ hello", row]), activity: .busy)).state, .working, row)
        }
    }

    func testRetryRows() {
        func kind(_ rows: [String], _ agent: MemberKind = .claude) -> TurnError.Kind? {
            AgentTurnError.retrying(kind: agent, screen: claude(["❯ hello"] + rows))?.kind
        }
        XCTAssertEqual(kind(["✻ Connection refused — a firewall or proxy may be blocking it (ECONNREFUSED) · retrying in 7s · attempt 5/10"]), .network)
        // No reason named yet, and a request that waits for its answer again.
        XCTAssertEqual(kind(["✻ API error · retrying… · attempt 1/10"]), .api)
        XCTAssertEqual(kind(["✻ No response from the API after 3m · retrying once, waiting up to 10m",
                             "  A proxy or gateway that buffers streaming responses can cause this · set CLAUDE_STREAM_FIRST_BYTE_TIMEOUT_MS to change",
                             "  the first wait"]), .network)
        // Narrow panes wrap the row.
        XCTAssertEqual(kind(["✻ Can't reach the API server — check your internet or DNS", "  (ENOTFOUND) · retrying in 5s · attempt 4/10"]), .network)
        XCTAssertEqual(kind(["✻ Can't reach the API server — check", "  your internet or DNS (ENOTFOUND) ·", "  retrying in 2s · attempt 3/10"]), .network)
        // A usage limit is the limit detector's.
        XCTAssertNil(kind(["✻ You've hit your session limit · retrying in 5s · attempt 1/10"]))
        // Text about it: a reply, a tool's output, the prompt itself, and another agent's screen.
        XCTAssertNil(kind(["⏺ The log says: API error · retrying in 5s · attempt 1/10"]))
        XCTAssertNil(kind(["✢ Thinking… (5s)", "  ⎿  API error · retrying in 5s · attempt 1/10"]))
        XCTAssertNil(AgentTurnError.retrying(kind: .claude, screen: ["⏺ Done.", rule, "❯ API error · retrying in 5s · attempt 1/10", rule].joined(separator: "\n")))
        XCTAssertNil(kind([Self.offline], .codex))
    }

    /// The turn gave up: the row Claude Code 2.1.358 leaves begins with `∷`.
    func testAConnectionErrorThatEndedTheTurn() {
        for row in ["∷ API Error: Can't reach the API server — check your internet or DNS (ENOTFOUND)",
                    "∷ API Error: No response from API (waited 3m, then 10m on the retry). If a proxy or gateway on your network",
                    "∷ API Error: Connection lost mid-response. The response above may be incomplete."] {
            XCTAssertEqual(TeamBoard.read(agent(screen: claude(["❯ hello", row]))).error?.kind, .network, row)
        }
    }

    func testRepliesAndToolOutputAboutErrorsAreNotErrors() {
        for body in [["⏺ Fixed the connection error in fetch() and the overloaded operator.", "  Run /login first if asked."],
                     ["⏺ Checking the endpoint.", "⏺ Bash(curl -s localhost:3000)", "  ⎿  curl: (7) Connection error"]] {
            XCTAssertEqual(TeamBoard.read(agent(screen: claude(body))).state, .idle, body.joined(separator: " / "))
        }
    }

    func testABusyAgentIsWorkingDespiteAnOldLimitLine() {
        let screen = claude(["5-hour limit reached ∙ resets 3pm", "⏺ Carrying on under the other account."])
        XCTAssertEqual(TeamBoard.read(agent(screen: screen, activity: .busy)).state, .working)
        var handled = agent(screen: ["⏺ Done.", "5-hour limit reached ∙ resets 3pm"].joined(separator: "\n"))
        XCTAssertEqual(TeamBoard.read(handled).error?.kind, .limit)
        handled.handledLimitLines = ClaudeLimitDetector.hitLines(screen: handled.screen)
        XCTAssertNotEqual(TeamBoard.read(handled).error?.kind, .limit, "carried on by an account switch")
    }

    func testRateLimitIsALimitNotAnAPIError() {
        let screen = claude(["⏺ Working on it.", "⎿  API Error: 429 {\"type\":\"error\",\"error\":{\"type\":\"rate_limit_error\"}}"])
        XCTAssertEqual(TeamBoard.read(agent(screen: screen)).error?.kind, .limit)
    }

    func testLimitMenuIsAnErrorNotAQuestion() {
        let screen = ["⏺ Done with the first part.", "5-hour limit reached ∙ resets 3pm", "",
                      "❯ 1. Stop and wait for limit to reset", "  2. Switch to extra usage"].joined(separator: "\n")
        let reading = TeamBoard.read(agent(screen: screen, choice: true))
        XCTAssertEqual(reading.state, .error)
        XCTAssertEqual(reading.error?.kind, .limit)
    }

    func testAnErrorAboveANewerReplyIsOver() {
        let screen = claude(["⎿  API Error: Connection error.", "> carry on", "⏺ Picking up where I stopped."])
        XCTAssertEqual(TeamBoard.read(agent(screen: screen)).state, .idle)
    }

    func testErrorWithoutAReplyMarkerOnScreen() {
        let screen = claude(Array(repeating: "  long output", count: 30) + ["⎿  API Error: Connection error."])
        XCTAssertEqual(TeamBoard.read(agent(screen: screen)).error?.kind, .network)
    }

    func testTextInTheInputBoxIsNotAnError() {
        let screen = (["⏺ All done."] + [rule, "❯ what does API Error: 500 mean?", rule]).joined(separator: "\n")
        XCTAssertEqual(TeamBoard.read(agent(screen: screen)).state, .idle)
    }

    func testNoErrorRulesForOtherKinds() {
        let screen = "API Error: 500 Internal\n"
        XCTAssertEqual(TeamBoard.read(agent(.antigravity, screen: screen)).state, .idle)
        XCTAssertEqual(TeamBoard.read(agent(.agent, screen: screen)).state, .idle)
    }

    // MARK: prompts

    func testPermissionPromptsAndUnknownAsks() {
        let permission = ["⏺ Bash(rm -rf build)", "Do you want to proceed?", "❯ 1. Yes",
                          "  2. Yes, and don't ask again for rm commands", "  3. No"].joined(separator: "\n")
        XCTAssertEqual(TeamBoard.read(agent(screen: permission, choice: true)).ask, .permission)
        let codex = "Allow command?\n› 1. Yes, proceed\n  2. No"
        XCTAssertEqual(TeamBoard.read(agent(.codex, screen: codex, choice: true)).ask, .permission)
        // Nothing recognised: unknown, which counts as a permission prompt.
        let other = "Pick one\n❯ 1. Red\n  2. Blue"
        let reading = TeamBoard.read(agent(screen: other, choice: true))
        XCTAssertEqual(reading.ask, .unknown)
        XCTAssertFalse(reading.ask!.mayBeAnsweredByAgent)
        XCTAssertFalse(AskKind.permission.mayBeAnsweredByAgent)
        XCTAssertTrue(AskKind.question.mayBeAnsweredByAgent)
        XCTAssertEqual(TeamBoard.read(agent(.agent, screen: permission, choice: true)).ask, .unknown)
    }

    // MARK: last

    func testLastReplySkipsToolRows() {
        let screen = claude(["⏺ I'll fix the login check first.", "⏺ Bash(swift test)", "  ⎿  Executed 12 tests",
                             "⏺ Read 3 files (ctrl+o to expand)"])
        XCTAssertEqual(TeamBoard.last(agent(screen: screen), state: .idle), "I'll fix the login check first.")
        let codex = "• Ran swift test\n• The build passes now.\n• Explored\n"
        XCTAssertEqual(TeamBoard.last(agent(.codex, screen: codex), state: .idle), "The build passes now.")
        XCTAssertNil(TeamBoard.last(agent(screen: claude(["  plain output"])), state: .idle))
        let long = claude(["⏺ " + String(repeating: "x", count: 300)])
        XCTAssertEqual(TeamBoard.last(agent(screen: long), state: .idle)?.count, TeamBoard.lineLimit)
    }

    func testLastOfOtherAgentsIsTheTitleTopic() {
        var o = agent(.agent)
        o.title = "✳ Translate the guide"
        XCTAssertEqual(TeamBoard.last(o, state: .idle), "Translate the guide")
        o.title = "Translate the guide"  // a CLI that draws no status glyph
        XCTAssertEqual(TeamBoard.last(o, state: .idle), "Translate the guide")
    }

    func testWithoutPaneText() {
        let member = TeamMember(pane: "p1", workspace: "w1", workspaceTitle: "api", kind: .claude, state: .error,
                                since: Date(), error: TurnError(kind: .api, line: "API Error: 500"), last: "secret plan")
        XCTAssertNil(member.withoutPaneText.last)
        XCTAssertNil(member.withoutPaneText.error?.line)
        XCTAssertEqual(member.withoutPaneText.error?.kind, .api)
        XCTAssertEqual(member.stateLabel, "error/api")
    }

    // MARK: tracker

    func testTrackerKeepsSinceAndHistory() {
        var tracker = TeamTracker()
        let t0 = Date(timeIntervalSince1970: 1_000)
        XCTAssertEqual(tracker.update(pane: "p1", state: .working, now: t0, watched: t0.addingTimeInterval(-60)),
                       t0.addingTimeInterval(-60))
        XCTAssertEqual(tracker.update(pane: "p1", state: .working, now: t0.addingTimeInterval(30), watched: t0), t0.addingTimeInterval(-60))
        XCTAssertEqual(tracker.update(pane: "p1", state: .idle, now: t0.addingTimeInterval(40), watched: t0), t0.addingTimeInterval(40))
        XCTAssertEqual(tracker.history(pane: "p1").map(\.state), [.working, .idle])
        for i in 0..<50 { tracker.update(pane: "p1", state: i.isMultiple(of: 2) ? .working : .idle, now: t0.addingTimeInterval(Double(100 + i)), watched: t0) }
        XCTAssertEqual(tracker.history(pane: "p1").count, TeamTracker.historyLimit)
        tracker.keep(only: [])
        XCTAssertTrue(tracker.history(pane: "p1").isEmpty)
    }

    func testTrackerRemembersTheAgentKind() {
        var tracker = TeamTracker()
        XCTAssertEqual(tracker.kind(pane: "p1", seen: nil), .terminal)
        XCTAssertEqual(tracker.kind(pane: "p1", seen: .codex), .codex)
        XCTAssertEqual(tracker.kind(pane: "p1", seen: .terminal), .codex, "after the agent exits")
        tracker.forgetKind(pane: "p1")
        XCTAssertEqual(tracker.kind(pane: "p1", seen: .terminal), .terminal)
    }

    /// #972: idle before and after a gap in sampling, with work in between, counts from that work.
    func testTrackerIdleAgainAfterUnseenWork() {
        var tracker = TeamTracker()
        let t0 = Date(timeIntervalSince1970: 1_000)
        XCTAssertEqual(tracker.update(pane: "p1", state: .idle, now: t0, watched: t0), t0)
        // No sample for an hour; the pane's signals show work ten minutes ago.
        let worked = t0.addingTimeInterval(3000), now = t0.addingTimeInterval(3600)
        XCTAssertEqual(tracker.update(pane: "p1", state: .idle, now: now, watched: t0, lastWorked: worked), worked)
        // Later work again: the second idle record moves rather than a third one being added.
        let later = now.addingTimeInterval(60)
        XCTAssertEqual(tracker.update(pane: "p1", state: .idle, now: later, watched: t0, lastWorked: later), later)
        XCTAssertEqual(tracker.history(pane: "p1").map(\.at), [t0, later])
        XCTAssertEqual(tracker.update(pane: "p1", state: .idle, now: later, watched: t0, lastWorked: worked), later)
        // Seen again with no newer work: unchanged.
        XCTAssertEqual(tracker.update(pane: "p1", state: .idle, now: later.addingTimeInterval(3), watched: t0, lastWorked: later), later)
        // Work older than the record changes nothing.
        XCTAssertEqual(tracker.update(pane: "p2", state: .idle, now: now, watched: now), now)
        XCTAssertEqual(tracker.update(pane: "p2", state: .idle, now: now.addingTimeInterval(3), watched: now, lastWorked: t0), now)
        // A working state keeps its start: later work is the same turn.
        XCTAssertEqual(tracker.update(pane: "p3", state: .working, now: t0, watched: t0), t0)
        XCTAssertEqual(tracker.update(pane: "p3", state: .working, now: now, watched: t0, lastWorked: worked), t0)
        // A question keeps its start too.
        XCTAssertEqual(tracker.update(pane: "p4", state: .asks, now: t0, watched: t0), t0)
        XCTAssertEqual(tracker.update(pane: "p4", state: .asks, now: now, watched: t0, lastWorked: worked), t0)
        // Evidence from a clock ahead of `now` is clamped.
        XCTAssertEqual(tracker.update(pane: "p5", state: .idle, now: t0, watched: t0), t0)
        XCTAssertEqual(tracker.update(pane: "p5", state: .idle, now: now, watched: t0, lastWorked: now.addingTimeInterval(5)), now)
    }

    // MARK: other agent CLIs

    func testOtherAgentNames() {
        XCTAssertEqual(AgentProcessClassifier.otherAgentName(executablePath: "/opt/homebrew/bin/gemini", arguments: ["gemini"]), "Gemini CLI")
        XCTAssertEqual(AgentProcessClassifier.otherAgentName(executablePath: "/usr/local/bin/node",
                                                             arguments: ["node", "/usr/local/lib/node_modules/@google/gemini-cli/bundle/gemini.js"]), "Gemini CLI")
        XCTAssertEqual(AgentProcessClassifier.otherAgentName(executablePath: "/usr/bin/python3", arguments: ["python3", "/x/bin/aider"]), "Aider")
        XCTAssertNil(AgentProcessClassifier.otherAgentName(executablePath: "/x/claude", arguments: ["claude"]), "Claude Code has its own kind")
        XCTAssertNil(AgentProcessClassifier.otherAgentName(executablePath: "/usr/bin/vim", arguments: ["vim"]))
        XCTAssertEqual(MemberKind(AgentKind.other), .agent)
    }
}
