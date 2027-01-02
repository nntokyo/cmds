import XCTest
@testable import CmdsCore

/// Instructions kept for a busy pane (`PaneQueue`, `PaneQueueTiming`).
final class PaneQueueTests: XCTestCase {
    private typealias T = PaneQueueTiming
    private let now = Date(timeIntervalSince1970: 1_795_600_000)

    /// Claude Code idle at its prompt.
    private func idle() -> ScheduleRunTiming.Observation {
        var o = ScheduleRunTiming.Observation()
        o.foreground = .agent
        o.agentOnTerminal = true
        o.activity = .idle
        o.screenUnchangedFor = 3
        o.agent = .claude
        o.agentReported = true
        return o
    }

    // MARK: The queue

    func testInstructionsForPanesNotOpenExpireAfterADay() throws {
        var queue = PaneQueue()
        let old = try queue.add(text: "a", paneTag: "t1", now: now)
        _ = try queue.add(text: "b", paneTag: "t2", now: now)
        let later = now.addingTimeInterval(PaneQueue.closedPaneLifetime + 1)
        let young = try queue.add(text: "c", paneTag: "t1", now: later)
        // t2 is open: kept however old; t1 is not: only the instruction older than a day goes.
        let expired = queue.expired(now: later) { $0 == "t2" }
        XCTAssertEqual(expired.map(\.id), [old.id])
        XCTAssertFalse(expired.contains { $0.id == young.id })
        XCTAssertTrue(queue.expired(now: now) { _ in false }.isEmpty)
    }

    func testAnInstructionWithADeadlineLapsesThenAndKeepsItAcrossASave() throws {
        var queue = PaneQueue()
        let timed = try queue.add(text: "claude", paneTag: "t1", shell: true, expiresAt: now.addingTimeInterval(30), now: now)
        _ = try queue.add(text: "b", paneTag: "t1", now: now)
        XCTAssertTrue(queue.lapsed(now: now.addingTimeInterval(29)).isEmpty)
        XCTAssertEqual(queue.lapsed(now: now.addingTimeInterval(30)).map(\.id), [timed.id])
        // Saved and read again (a quit): the deadline stays; an item written without one has none.
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let read = try decoder.decode(PaneQueue.self, from: encoder.encode(queue))
        XCTAssertEqual(read.items.map(\.expiresAt), [now.addingTimeInterval(30), nil])
        XCTAssertEqual(read.lapsed(now: now.addingTimeInterval(31)).map(\.id), [timed.id])
    }

    func testOldestFirstPerPane() throws {
        var queue = PaneQueue()
        let a = try queue.add(text: "first", paneTag: "t0000000a", now: now)
        let b = try queue.add(text: "other pane", paneTag: "t0000000b", now: now)
        let c = try queue.add(text: "second", paneTag: "t0000000a", now: now)
        XCTAssertEqual(queue.head(of: "t0000000a"), a)
        XCTAssertEqual(queue.head(of: "t0000000b"), b)
        XCTAssertEqual(queue.position(of: c.id), 2)
        XCTAssertEqual(queue.paneTags, ["t0000000a", "t0000000b"])
        XCTAssertEqual(Set([a.id, b.id, c.id]).count, 3)
        XCTAssertTrue(a.id.hasPrefix("q"))

        XCTAssertEqual(queue.end(id: a.id, .delivered, now: now.addingTimeInterval(60)), a)
        XCTAssertEqual(queue.head(of: "t0000000a"), c)
        XCTAssertEqual(queue.position(of: c.id), 1)
        XCTAssertNil(queue.position(of: a.id))
        XCTAssertEqual(queue.recent.first?.outcome, .delivered)
        XCTAssertNil(queue.end(id: a.id, .cancelled, now: now), "an instruction ends once")
    }

    func testRefusesWhatCannotBeTyped() {
        var queue = PaneQueue()
        XCTAssertThrowsError(try queue.add(text: "  \n", paneTag: "t0000000a", now: now)) { XCTAssertEqual($0 as? PaneQueue.Problem, .emptyText) }
        XCTAssertThrowsError(try queue.add(text: "a\u{1B}[2Jb", paneTag: "t0000000a", now: now)) {
            XCTAssertEqual($0 as? PaneQueue.Problem, .controlCharacters)
        }
        XCTAssertThrowsError(try queue.add(text: String(repeating: "x", count: ScheduleLimits.maxPromptBytes + 1),
                                           paneTag: "t0000000a", now: now)) { XCTAssertEqual($0 as? PaneQueue.Problem, .textTooLong) }
        XCTAssertNil(PaneQueue.problem(of: "line one\nline two\tend"))
        // A slash command that would arrive as pasted text does not run (#895).
        let long = "/compact Keep: " + String(repeating: "a", count: 1600)
        XCTAssertThrowsError(try queue.add(text: long, paneTag: "t0000000a", now: now)) {
            XCTAssertEqual($0 as? PaneQueue.Problem, .pastedCommand(SlashCommands.pastedCommandProblem(long)!))
        }
        XCTAssertNil(PaneQueue.problem(of: "/compact Keep the current task"))
        XCTAssertNil(PaneQueue.problem(of: "/compact keep\nthe task"), "line breaks are fine below the limit")
        XCTAssertTrue(queue.items.isEmpty)
    }

    func testLimits() throws {
        var queue = PaneQueue()
        for index in 0..<PaneQueue.maxPerPane { try queue.add(text: "n\(index)", paneTag: "t0000000a", now: now) }
        XCTAssertThrowsError(try queue.add(text: "one more", paneTag: "t0000000a", now: now)) {
            XCTAssertEqual($0 as? PaneQueue.Problem, .paneFull)
        }
        XCTAssertNoThrow(try queue.add(text: "another pane", paneTag: "t0000000b", now: now))
    }

    func testRecentIsTrimmedAndHoldsNoText() throws {
        var queue = PaneQueue()
        for index in 0..<(PaneQueue.maxRecent + 5) {
            let item = try queue.add(text: "secret \(index)", paneTag: "t0000000a", now: now)
            queue.end(id: item.id, .delivered, now: now)
        }
        XCTAssertEqual(queue.recent.count, PaneQueue.maxRecent)
        let data = try JSONEncoder().encode(queue.recent)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("secret"))
    }

    func testSurvivesARestart() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pane-queue-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = PaneQueue.url(supportDirectory: directory)
        guard case .missing = PaneQueue.load(from: url) else { return XCTFail("a file before the first save") }

        var queue = PaneQueue()
        try queue.add(text: "after the build, run the tests\nand report", paneTag: "t0000000a", from: "p12", now: now)
        let done = try queue.add(text: "done", paneTag: "t0000000a", now: now)
        queue.end(id: done.id, .unconfirmed, now: now.addingTimeInterval(5))
        try queue.save(to: url)

        guard case .loaded(let loaded) = PaneQueue.load(from: url) else { return XCTFail("the saved queue does not load") }
        XCTAssertEqual(loaded, queue)
        let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(permissions?.intValue, 0o600, "instructions are readable by the user only")
    }

    // MARK: When it is typed

    func testPastesIntoAnIdleAgent() {
        XCTAssertEqual(T.step(phase: .waiting, observation: idle(), elapsed: 0), .paste)
        var codex = idle()
        codex.agent = .codex
        codex.screenUnchangedFor = PaneReadiness.codexIdleTime
        XCTAssertEqual(T.step(phase: .waiting, observation: codex, elapsed: 0), .paste)
    }

    func testOnlyAgentsWhoseInputBoxIsReadAreTypedInto() {
        XCTAssertTrue(PaneQueueTiming.typesInto(.claude))
        XCTAssertTrue(PaneQueueTiming.typesInto(.codex))
        XCTAssertTrue(PaneQueueTiming.typesInto(.antigravity), "#841: read by its screen, as the chat view does")
        XCTAssertFalse(PaneQueueTiming.typesInto(.other), "#919: refused at add instead of waiting forever")
        XCTAssertTrue(PaneQueue.Problem.unsupportedAgent(.other).message.contains("Antigravity panes"))
        // agy's command list, file picker and shell mode (#841).
        XCTAssertTrue(PaneQueueTiming.opensAntigravityList("/compact"))
        XCTAssertTrue(PaneQueueTiming.opensAntigravityList("  @notes.md read this"))
        XCTAssertTrue(PaneQueueTiming.opensAntigravityList("!ls"))
        XCTAssertFalse(PaneQueueTiming.opensAntigravityList("read /tmp/notes and @ mention"))
    }

    /// The Antigravity CLI (#841) reports no turns: typed into once its screen has settled with its box empty, held
    /// while "esc to cancel" shows or anything else is drawn in place of its box.
    func testAntigravityByItsScreen() {
        var agy = idle()
        agy.agent = .antigravity
        agy.activity = .none
        agy.screenUnchangedFor = PaneReadiness.codexIdleTime
        XCTAssertEqual(T.step(phase: .waiting, observation: agy, elapsed: 0), .paste)
        var unsettled = agy
        unsettled.screenUnchangedFor = 1
        XCTAssertEqual(T.step(phase: .waiting, observation: unsettled, elapsed: 0), .hold(.busy))
        var working = agy
        working.workingOnScreen = true
        XCTAssertEqual(T.step(phase: .waiting, observation: working, elapsed: 0), .hold(.busy))
        var question = agy
        question.choiceOnScreen = true
        XCTAssertEqual(T.step(phase: .waiting, observation: question, elapsed: 0), .hold(.choiceOnScreen))
        var noBox = agy
        noBox.inputBoxMissing = true
        XCTAssertEqual(T.step(phase: .waiting, observation: noBox, elapsed: 0), .hold(.noInputBox))
        var typed = agy
        typed.inputHasText = true
        XCTAssertEqual(T.step(phase: .waiting, observation: typed, elapsed: 0), .hold(.typedInput))
        // `agy -p` or another CLI: never typed into.
        var other = agy
        other.agent = .other
        XCTAssertEqual(T.step(phase: .waiting, observation: other, elapsed: 0), .hold(.otherProgram))
    }

    func testHoldsWhileTheAgentWorks() {
        var busy = idle()
        busy.activity = .busy
        XCTAssertEqual(T.step(phase: .waiting, observation: busy, elapsed: 0), .hold(.busy))
        var working = idle()
        working.workingOnScreen = true
        XCTAssertEqual(T.step(phase: .waiting, observation: working, elapsed: 0), .hold(.busy))
        var subagent = idle()
        subagent.subagentRunning = true
        XCTAssertEqual(T.step(phase: .waiting, observation: subagent, elapsed: 0), .hold(.busy))
        var unsettled = idle()
        unsettled.screenUnchangedFor = 0.1
        XCTAssertEqual(T.step(phase: .waiting, observation: unsettled, elapsed: 0), .hold(.busy))
    }

    /// Unlike a schedule run, which fails after `idleWait`, an instruction waits as long as the agent works.
    func testNeverGivesUpOnABusyAgent() {
        var busy = idle()
        busy.activity = .busy
        let day: TimeInterval = 24 * 3600
        XCTAssertEqual(ScheduleRunTiming.step(state: .waitingForAgent, observation: busy, elapsed: day), .fail(.agentBusy))
        XCTAssertEqual(T.step(phase: .waiting, observation: busy, elapsed: day), .hold(.busy))
        XCTAssertEqual(T.step(phase: .waiting, observation: idle(), elapsed: day), .paste)
    }

    func testHoldsWhileAPersonIsTypingOrComposing() {
        var typing = idle()
        typing.personTyping = true // a key a moment ago, or Japanese not yet committed (#919)
        XCTAssertEqual(T.step(phase: .waiting, observation: typing, elapsed: 0), .hold(.typedInput))
        XCTAssertEqual(ScheduleRunTiming.step(state: .waitingForAgent, observation: typing, elapsed: 0), .wait)
        typing.personTyping = false
        XCTAssertEqual(T.step(phase: .waiting, observation: typing, elapsed: 0), .paste)
    }

    func testHoldsWhileAPersonHasTypedText() {
        var typed = idle()
        typed.inputHasText = true
        XCTAssertEqual(T.step(phase: .waiting, observation: typed, elapsed: 0), .hold(.typedInput))
        // A schedule run keeps to the same rule.
        XCTAssertEqual(ScheduleRunTiming.step(state: .waitingForAgent, observation: typed, elapsed: 0), .wait)
        typed.inputHasText = false
        XCTAssertEqual(T.step(phase: .waiting, observation: typed, elapsed: 0), .paste)
    }

    func testHoldsOnQuestionsAndChoices() {
        var asking = idle()
        asking.activity = .needsInput
        XCTAssertEqual(T.step(phase: .waiting, observation: asking, elapsed: 0), .hold(.needsInput))
        var choice = idle()
        choice.choiceOnScreen = true
        XCTAssertEqual(T.step(phase: .waiting, observation: choice, elapsed: 0), .hold(.choiceOnScreen))
        // The screen is named first, also when the hook says it asks (#824).
        choice.activity = .needsInput
        XCTAssertEqual(T.step(phase: .waiting, observation: choice, elapsed: 0), .hold(.choiceOnScreen))
    }

    /// A dialog instead of the input box (the folder trust question): nothing is typed, by a schedule run either.
    func testHoldsWhileADialogIsShown() {
        var dialog = idle()
        dialog.inputBoxMissing = true
        XCTAssertEqual(T.step(phase: .waiting, observation: dialog, elapsed: 0), .hold(.noInputBox))
        XCTAssertEqual(ScheduleRunTiming.step(state: .waitingForAgent, observation: dialog, elapsed: 0), .wait)
    }

    func testHoldsWhenNoAgentCanTakeIt() {
        var shell = ScheduleRunTiming.Observation()
        shell.foreground = .shell
        shell.atEmptyPrompt = true
        XCTAssertEqual(T.step(phase: .waiting, observation: shell, elapsed: 0), .hold(.agentNotRunning), "never typed into a shell")
        var other = ScheduleRunTiming.Observation()
        other.foreground = .other
        XCTAssertEqual(T.step(phase: .waiting, observation: other, elapsed: 0), .hold(.otherProgram))
        var unknownAgent = idle()
        unknownAgent.agent = nil
        XCTAssertEqual(T.step(phase: .waiting, observation: unknownAgent, elapsed: 0), .hold(.otherProgram))
        var gone = ScheduleRunTiming.Observation()
        gone.paneExists = false
        XCTAssertEqual(T.step(phase: .waiting, observation: gone, elapsed: 0), .hold(.paneNotFound))
    }

    func testHoldsWhileSomethingElseTypes() {
        var run = idle()
        run.otherInputInProgress = true
        XCTAssertEqual(T.step(phase: .waiting, observation: run, elapsed: 0), .hold(.otherInput))
        // And a schedule run waits for an instruction being typed.
        XCTAssertEqual(ScheduleRunTiming.step(state: .waitingForAgent, observation: run, elapsed: 0), .wait)
        var switching = idle()
        switching.accountSwitchInProgress = true
        XCTAssertEqual(T.step(phase: .waiting, observation: switching, elapsed: 0), .hold(.otherInput))
        var resume = idle()
        resume.resumeQueued = true
        XCTAssertEqual(T.step(phase: .waiting, observation: resume, elapsed: 0), .hold(.otherInput))
    }

    /// A schedule run that waits for the same agent does not hide that the agent works (#1402); still nothing is typed.
    func testAWorkingAgentIsTheReasonAlsoWithAScheduleRun() {
        for work in [{ $0.activity = .busy }, { $0.workingOnScreen = true }, { $0.subagentRunning = true }] as [(inout ScheduleRunTiming.Observation) -> Void] {
            var run = idle()
            run.otherInputInProgress = true
            work(&run)
            XCTAssertEqual(T.step(phase: .waiting, observation: run, elapsed: 0), .hold(.busy))
            // A switch or a resume stays the reason: it goes first once the agent is done.
            for flag in [\ScheduleRunTiming.Observation.accountSwitchInProgress, \.resumeQueued] {
                var other = run
                other[keyPath: flag] = true
                XCTAssertEqual(T.step(phase: .waiting, observation: other, elapsed: 0), .hold(.otherInput))
            }
        }
    }

    func testHoldsWhileThePanesAccountIsLimited() {
        var limited = idle()
        limited.paneAccountLimited = true
        XCTAssertEqual(T.step(phase: .waiting, observation: limited, elapsed: 0), .hold(.accountLimited))
        // A switch moving the pane: that hold is the one told.
        limited.accountSwitchInProgress = true
        XCTAssertEqual(T.step(phase: .waiting, observation: limited, elapsed: 0), .hold(.otherInput))
        // A run's account is a different field: the queue does not read it.
        var run = idle()
        run.accountLimited = true
        XCTAssertEqual(T.step(phase: .waiting, observation: run, elapsed: 0), .paste)
        XCTAssertEqual(PaneQueueHold.accountLimited.rawValue, "accountLimited")
    }

    /// A working agent without a connection is told as that, and is looked at as rarely as one at work (#1481).
    func testAnAgentWithoutAConnectionSaysSo() {
        var o = idle()
        (o.activity, o.noConnection) = (.busy, true)
        XCTAssertEqual(T.step(phase: .waiting, observation: o, elapsed: 0), .hold(.noConnection))
        XCTAssertEqual(T.obstacle(.noConnection, agent: .claude, report: .init(activity: .busy)), .work)
        XCTAssertEqual(StallNotice.Reason(hold: .noConnection), .networkError)
        o.noConnection = false
        XCTAssertEqual(T.step(phase: .waiting, observation: o, elapsed: 0), .hold(.busy))
    }

    /// What a hold means for the next look (`PaneLooks`).
    func testWhatAHoldMeansForTheNextLook() {
        func obstacle(_ hold: PaneQueueHold, _ agent: AgentKind? = .claude, _ activity: AgentActivity = .idle,
                      subagent: Bool = false) -> PaneLooks.Obstacle {
            T.obstacle(hold, agent: agent, report: .init(activity: activity, subagentRunning: subagent))
        }
        for agent in [AgentKind.claude, .codex] {
            XCTAssertEqual(obstacle(.busy, agent, .busy), .work)
            XCTAssertEqual(obstacle(.busy, agent, .idle, subagent: true), .work)
            XCTAssertEqual(obstacle(.busy, agent, .idle), .passing, "has to settle")
        }
        for agent in [AgentKind.antigravity, .other, nil] {
            XCTAssertEqual(obstacle(.busy, agent, .busy), .passing, "only its screen tells")
        }
        for activity in [AgentActivity.idle, .busy] {
            for hold in [PaneQueueHold.needsInput, .choiceOnScreen, .noInputBox, .typedInput, .agentNotRunning, .otherProgram,
                         .accountLimited, .agentInPane, .notOwnShell, .noShellIntegration] {
                XCTAssertEqual(obstacle(hold, .claude, activity), .held, "\(hold)")
            }
            for hold in [PaneQueueHold.otherInput, .paneNotFound, .notAtPrompt] {
                XCTAssertEqual(obstacle(hold, .claude, activity), .passing, "\(hold)")
            }
        }
        // What the rule rests on: nothing is typed into an agent that reports work, whatever its screen shows.
        for agent in [AgentKind.claude, .codex] {
            var o = idle()
            (o.agent, o.screenUnchangedFor) = (agent, PaneReadiness.codexIdleTime)
            XCTAssertEqual(T.step(phase: .waiting, observation: o, elapsed: 0), .paste)
            o.activity = .busy
            XCTAssertEqual(T.step(phase: .waiting, observation: o, elapsed: 0), .hold(.busy))
            (o.activity, o.subagentRunning) = (.idle, true)
            XCTAssertEqual(T.step(phase: .waiting, observation: o, elapsed: 0), .hold(.busy))
        }
    }

    func testReturnFollowsThePaste() {
        XCTAssertEqual(T.step(phase: .typing, observation: idle(), elapsed: 0.1), .wait)
        XCTAssertEqual(T.step(phase: .typing, observation: idle(), elapsed: ScheduleRunTiming.enterDelay), .enter)
        var left = idle()
        left.foreground = .shell
        XCTAssertEqual(T.step(phase: .typing, observation: left, elapsed: 1), .end(.failed), "Return goes only to the agent that got the paste")
    }

    func testEndsWhenTheAgentStarts() {
        XCTAssertEqual(T.step(phase: .confirming, observation: idle(), elapsed: 1), .wait)
        var started = idle()
        started.promptSubmitted = true
        XCTAssertEqual(T.step(phase: .confirming, observation: started, elapsed: ScheduleRunTiming.loginCheckDelay), .end(.delivered))
        XCTAssertEqual(T.step(phase: .confirming, observation: idle(), elapsed: ScheduleRunTiming.confirmTimeout), .end(.unconfirmed))
    }

    func testListRoundTrips() throws {
        let list = PaneQueueList(waiting: [.init(id: "q0000000a", pane: "p3", workspaceTitle: "sales", text: "report",
                                                 createdAt: "2026-11-25T07:00:00Z", position: 1, hold: .typedInput)],
                                 recent: [.init(id: "q0000000b", pane: nil, outcome: .delivered, endedAt: "2026-11-25T06:59:00Z")])
        let json = try JSONValue.from(list)
        guard case .array(let waiting)? = json["waiting"] else { return XCTFail("waiting is not an array") }
        XCTAssertEqual(waiting.first?["hold"]?.stringValue, "typedInput")
        XCTAssertEqual(try json.decode(PaneQueueList.self), list)
    }
}
