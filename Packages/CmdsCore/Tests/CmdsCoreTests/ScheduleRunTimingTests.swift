import XCTest
@testable import CmdsCore

final class ScheduleRunTimingTests: XCTestCase {
    private typealias T = ScheduleRunTiming

    /// A shell sitting at an empty, settled prompt.
    private var shell: T.Observation {
        var o = T.Observation()
        o.foreground = .shell
        o.atEmptyPrompt = true
        o.screenUnchangedFor = 1
        return o
    }

    /// Claude Code idle at its prompt, reporting `session`.
    private func agent(_ session: String? = "abc") -> T.Observation {
        var o = T.Observation()
        o.foreground = .agent
        o.agentOnTerminal = true
        o.activity = .idle
        o.screenUnchangedFor = 3
        o.agent = .claude
        o.agentReported = session != nil
        o.sessionID = session
        return o
    }

    private let owned = T.Expectation(startsAgent: true, ownsPane: true)
    private let session = T.Expectation(sessionID: "abc")

    /// Codex idle at its prompt: its session file matched, quiet, screen unchanged for 5 s.
    private func codex() -> T.Observation {
        var o = T.Observation()
        o.foreground = .agent
        o.agentOnTerminal = true
        o.activity = .idle
        o.screenUnchangedFor = PaneReadiness.codexIdleTime
        o.agent = .codex
        o.agentReported = true
        o.sessionID = "019a"
        return o
    }

    /// `sendText` to an agent: Claude Code or Codex, the user's pane.
    private let anyAgent = T.Expectation(agent: nil, startsAgent: false, ownsPane: false)

    // MARK: macOS is late to tell what runs in the pane (#1311)

    /// What the app sees then: no foreground, or a shell with "an agent may be there".
    private func late(_ seconds: TimeInterval, _ base: T.Observation, foreground: PaneForeground = .unknown) -> T.Observation {
        var o = base
        o.foreground = foreground
        o.agentOnTerminal = foreground == .shell
        o.lateFor = seconds
        return o
    }

    func testALateLookDoesNotEndARunForTheAgentInThePane() {
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: late(0, agent()), elapsed: 1, expect: anyAgent), .wait)
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: late(T.lateWait - 1, agent()), elapsed: 300, expect: anyAgent), .wait)
        // In time again: it goes on.
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: agent(), elapsed: 301, expect: anyAgent), .paste)
        // Late for too long, or not known for another reason (an SSH pane): the usual rules.
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: late(T.lateWait, agent()), elapsed: 61, expect: anyAgent), .skip(.otherProgram))
        var unknown = agent()
        unknown.foreground = .unknown
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: unknown, elapsed: 1, expect: anyAgent), .skip(.otherProgram))
    }

    func testALateLookDoesNotEndARunForAShell() {
        let user = T.Expectation(sessionID: "abc")
        XCTAssertEqual(T.step(state: .waitingForPane, observation: late(0, shell, foreground: .shell), elapsed: 1, expect: user), .wait)
        XCTAssertEqual(T.step(state: .waitingForPane, observation: shell, elapsed: 2, expect: user), .type)
        XCTAssertEqual(T.step(state: .waitingForPane, observation: late(T.lateWait, shell, foreground: .shell), elapsed: 61, expect: user),
                       .skip(.agentRunning))
    }

    func testReturnWaitsOutALateLook() {
        XCTAssertEqual(T.step(state: .typing, observation: late(0, agent()), elapsed: 1), .wait)
        XCTAssertEqual(T.step(state: .typing, observation: agent(), elapsed: 20), .enter)
        XCTAssertEqual(T.step(state: .typing, observation: late(T.lateWait, agent()), elapsed: 61), .fail(.agentNotRunning))
        // Seen in time that the agent is gone: no Return.
        XCTAssertEqual(T.step(state: .typing, observation: shell, elapsed: 1), .fail(.agentNotRunning))
        var closed = late(0, agent())
        closed.paneExists = false
        XCTAssertEqual(T.step(state: .typing, observation: closed, elapsed: 1), .fail(.paneClosed))
    }

    func testALateSpellIsTimedFromItsFirstLateLook() {
        var spell = T.LateSpell()
        let start = Date(timeIntervalSince1970: 1_000)
        XCTAssertNil(spell.update(late: false, at: start))
        XCTAssertFalse(spell.sawLate)
        XCTAssertEqual(spell.update(late: true, at: start + 1), 0)
        XCTAssertEqual(spell.update(late: true, at: start + 9), 8)
        XCTAssertEqual(spell.update(late: true, at: start + 18), 17)
        XCTAssertNil(spell.update(late: false, at: start + 19))
        XCTAssertTrue(spell.sawLate)
        XCTAssertEqual(spell.update(late: true, at: start + 20), 0)
        XCTAssertEqual(spell.update(late: true, at: start + 25), 5)
        // The Mac slept, or its clock was set back.
        XCTAssertEqual(spell.update(late: true, at: start + 3_600), 0)
        XCTAssertEqual(spell.update(late: true, at: start + 3_602), 2)
        XCTAssertEqual(spell.update(late: true, at: start + 100), 0)
    }

    func testALateSpellIsLookedAtEveryTwoSeconds() {
        var spell = T.LateSpell()
        let start = Date(timeIntervalSince1970: 1_000)
        XCTAssertTrue(spell.due(at: start))
        _ = spell.update(late: true, at: start)
        XCTAssertFalse(spell.due(at: start + 1.9))
        XCTAssertTrue(spell.due(at: start + 2))
        XCTAssertTrue(spell.due(at: start - 5), "the clock was set back")
        _ = spell.update(late: false, at: start + 2)
        XCTAssertTrue(spell.due(at: start + 2.1))
    }

    func testLateLooksOfOneActionAreCountedTogether() {
        var budget = T.LateBudget()
        XCTAssertEqual((0..<5).map { _ in budget.spend() }, [true, true, true, false, false])
        XCTAssertEqual(budget.left, 0)
    }

    func testNothingIsTypedOnALateLookHoweverLong() {
        // The rest of the look says "ready": only one of its questions was late.
        for seconds in [0, T.lateWait - 1, T.lateWait, 10 * T.lateWait] {
            var ready = agent()
            ready.lateFor = seconds
            for state in [ScheduleRunState.typing, .waitingForAgent] {
                XCTAssertEqual(T.step(state: state, observation: ready, elapsed: 700, expect: session),
                               seconds < T.lateWait ? .wait : .fail(.agentNotRunning), "\(state) \(seconds)")
            }
            var prompt = shell
            prompt.lateFor = seconds
            XCTAssertEqual(T.step(state: .waitingForPane, observation: prompt, elapsed: 1, expect: owned),
                           seconds < T.lateWait ? .wait : .fail(.shellNotReady), "\(seconds)")
        }
    }

    func testAPersonAtTheKeysEndsALateWaitForReturn() {
        var o = late(0, agent())
        o.personTyping = true
        XCTAssertEqual(T.step(state: .typing, observation: o, elapsed: 1), .fail(.inputChanged))
        o.lateFor = T.lateWait
        XCTAssertEqual(T.step(state: .typing, observation: o, elapsed: 61), .fail(.inputChanged))
        o.lateFor = 0
        // Typed between a late look and one in time: they may have sent it themselves.
        var after = agent()
        after.personTyping = true
        after.hadLateLook = true
        XCTAssertEqual(T.step(state: .typing, observation: after, elapsed: 5), .fail(.inputChanged))
        // Without a late look the input box decides (`returnCheck`), as before.
        after.hadLateLook = false
        XCTAssertEqual(T.step(state: .typing, observation: after, elapsed: 5), .enter)
        // Before the paste nothing is in the box yet: it waits.
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: o, elapsed: 1, expect: anyAgent), .wait)
    }

    // MARK: A limited pane (#858)

    func testWaitsWhileThePanesAccountIsLimited() {
        var limited = agent()
        limited.paneAccountLimited = true
        limited.accountFreeIn = 3600
        // Idle and ready, but the prompt would only get the limit error: it waits for the switch or the reset.
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: limited, elapsed: 1, expect: session), .holdForPaneLimit)
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: limited, elapsed: T.idleWait, expect: session), .holdForPaneLimit)
        // Not up in the foreground (a crashed Claude Code whose usage remains): the usual rules, nothing held or kept.
        var gone = limited
        gone.foreground = .shell
        gone.agentOnTerminal = false
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: gone, elapsed: 1, expect: anyAgent), .skip(.agentNotRunning))
        // A reset too late for `accountWait`, or not known: the run fails as a limited account does.
        limited.accountFreeIn = T.accountWait
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: limited, elapsed: 60, expect: session),
                       .fail(.accountStillLimited))
        limited.accountFreeIn = nil
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: limited, elapsed: 1, expect: session),
                       .fail(.accountStillLimited))
        // The schedule comes round again first: the next run takes over.
        limited.accountFreeIn = 3600
        limited.untilNextRun = T.handOverLead
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: limited, elapsed: 600, expect: session),
                       .skip(.accountStillLimited))
        // A switch moving the pane: the usual wait for it (no limit rule).
        var switching = limited
        switching.untilNextRun = nil
        switching.accountSwitchInProgress = true
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: switching, elapsed: 1, expect: session), .wait)
        // Another session in the pane is still skipped as before; Codex is not held by a Claude account.
        var other = limited
        other.untilNextRun = nil
        other.sessionID = "zzz"
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: other, elapsed: 1, expect: session), .skip(.differentSession))
        // A Codex pane whose account used up its limit waits the same way (#919).
        var codexPane = codex()
        codexPane.paneAccountLimited = true
        codexPane.accountFreeIn = 3600
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: codexPane, elapsed: 1, expect: anyAgent), .holdForPaneLimit)
        codexPane.accountFreeIn = nil
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: codexPane, elapsed: 1, expect: anyAgent),
                       .fail(.accountStillLimited))
        codexPane.paneAccountLimited = false
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: codexPane, elapsed: 1, expect: anyAgent), .paste)
        // Not limited: the prompt goes in.
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: agent(), elapsed: 1, expect: session), .paste)
    }

    // MARK: Codex (phase 2)

    func testCodexIdleNeedsEveryCondition() {
        let codexSession = T.Expectation(agent: .codex, sessionID: "019a")
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: codex(), elapsed: 1, expect: codexSession), .paste)
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: codex(), elapsed: 1, expect: anyAgent), .paste)
        let blockers: [(String, (inout T.Observation) -> Void)] = [
            ("session file not matched", { $0.agentReported = false }),
            ("writing to its session file", { $0.activity = .busy }),
            ("screen changed within 5 s", { $0.screenUnchangedFor = 4.9 }),
            ("working line on screen", { $0.workingOnScreen = true }),
            ("a choice on screen", { $0.choiceOnScreen = true }),
            ("asks for input", { $0.activity = .needsInput }),
            ("resume queued", { $0.resumeQueued = true }),
            ("not in the foreground", { $0.foreground = .unknown }),
        ]
        for (name, block) in blockers {
            var o = codex()
            block(&o)
            let step = T.step(state: .waitingForAgent, observation: o, elapsed: 1, expect: anyAgent)
            XCTAssertNotEqual(step, .paste, name)
            XCTAssertFalse([T.Step.type, .enter].contains(step), name)
        }
        // Busy for 30 minutes: the run fails, nothing is typed.
        var busy = codex()
        busy.workingOnScreen = true
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: busy, elapsed: T.idleWait, expect: anyAgent), .fail(.agentBusy))
        // A recurring schedule comes round again while the agent still works: the next run takes over (#728).
        busy.untilNextRun = 60
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: busy, elapsed: 600, expect: anyAgent), .wait)
        busy.untilNextRun = T.handOverLead
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: busy, elapsed: 600, expect: anyAgent), .skip(.agentBusy))
        // A firing that passed while the Mac slept (not handled yet): no hand-over.
        busy.untilNextRun = -60
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: busy, elapsed: 600, expect: anyAgent), .wait)
        // A run that opened its own workspace keeps it: no hand-over.
        busy.untilNextRun = 0
        let ownPane = T.Expectation(agent: .codex, sessionID: nil, startsAgent: true, ownsPane: true)
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: busy, elapsed: 600, expect: ownPane), .wait)
        // Idle by then: the prompt goes in, the next firing does not matter.
        var idleNow = agent()
        idleNow.untilNextRun = 0
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: idleNow, elapsed: 600, expect: anyAgent), .paste)
        // Claude Code's rules stay as they were (2 s), plus the working line.
        var claude = agent()
        claude.screenUnchangedFor = 2
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: claude, elapsed: 1, expect: session), .paste)
        claude.workingOnScreen = true
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: claude, elapsed: 1, expect: session), .wait)
        // Idle, but no input box seen for 30 minutes (#659): said so, not "busy".
        var boxless = agent()
        boxless.screenUnchangedFor = 2
        boxless.inputBoxMissing = true
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: boxless, elapsed: 1, expect: session), .wait)
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: boxless, elapsed: T.idleWait, expect: session),
                       .fail(.inputBoxNotFound))
        boxless.workingOnScreen = true
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: boxless, elapsed: T.idleWait, expect: session),
                       .fail(.agentBusy))
    }

    func testOnlyTheExpectedAgent() {
        let codexSession = T.Expectation(agent: .codex, sessionID: "019a")
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: agent(), elapsed: 1, expect: codexSession), .skip(.notCodex))
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: codex(), elapsed: 1, expect: session), .skip(.notClaude))
        var other = codex()
        other.sessionID = "019b"
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: other, elapsed: 1, expect: codexSession), .skip(.differentSession))
        // An agent of unknown kind is never typed into.
        var unknown = agent()
        unknown.agent = nil
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: unknown, elapsed: 1, expect: anyAgent), .wait)
    }

    func testSendTextToTheUsersPane() {
        // To an agent: a shell or another program in the pane skips the run.
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: shell, elapsed: 1, expect: anyAgent), .skip(.agentNotRunning))
        var program = shell
        program.foreground = .other
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: program, elapsed: 1, expect: anyAgent), .skip(.otherProgram))
        // To a shell: only at an empty prompt; an agent or a program (e.g. `sleep 60`) skips it.
        let shellText = T.Expectation(agent: nil, startsAgent: false, ownsPane: false)
        XCTAssertEqual(T.step(state: .waitingForPane, observation: shell, elapsed: 1, expect: shellText), .type)
        XCTAssertEqual(T.step(state: .waitingForPane, observation: codex(), elapsed: 1, expect: shellText), .skip(.agentRunning))
        XCTAssertEqual(T.step(state: .waitingForPane, observation: program, elapsed: 1, expect: shellText), .wait)
        XCTAssertEqual(T.step(state: .waitingForPane, observation: program, elapsed: T.otherProgramGrace, expect: shellText),
                       .skip(.otherProgram))
        var backgrounded = shell
        backgrounded.agentOnTerminal = true
        XCTAssertEqual(T.step(state: .waitingForPane, observation: backgrounded, elapsed: 1, expect: shellText), .skip(.agentRunning))
    }

    // MARK: waitingForAccount

    func testAccountWait() {
        var o = T.Observation()
        XCTAssertEqual(T.step(state: .waitingForAccount, observation: o, elapsed: 0), .proceed)
        o.accountLimited = true
        o.accountFreeIn = 3600
        XCTAssertEqual(T.step(state: .waitingForAccount, observation: o, elapsed: 0), .wait)
        // The reset is beyond the 8 h wait (counted from when the run started waiting).
        o.accountFreeIn = 2 * 3600
        XCTAssertEqual(T.step(state: .waitingForAccount, observation: o, elapsed: 7 * 3600), .fail(.accountStillLimited))
        o.accountFreeIn = nil
        XCTAssertEqual(T.step(state: .waitingForAccount, observation: o, elapsed: 0), .fail(.accountStillLimited))
        XCTAssertEqual(T.autoAccountFreeIn(resets: [Date(timeIntervalSince1970: 7200), Date(timeIntervalSince1970: 3600)],
                                           now: Date(timeIntervalSince1970: 0)), 3600)
        XCTAssertNil(T.autoAccountFreeIn(resets: [Date(timeIntervalSince1970: 9 * 3600)], now: Date(timeIntervalSince1970: 0)))
        XCTAssertNil(T.autoAccountFreeIn(resets: [], now: Date()))
    }

    // MARK: waitingForPane (shell)

    func testShellReadyTypesOnce() {
        XCTAssertEqual(T.step(state: .waitingForPane, observation: shell, elapsed: 1, expect: owned), .type)
        var o = shell
        o.screenUnchangedFor = 0.1
        XCTAssertEqual(T.step(state: .waitingForPane, observation: o, elapsed: 1, expect: owned), .wait)
        o = shell
        o.atEmptyPrompt = false // something typed after the prompt, or a password question
        XCTAssertEqual(T.step(state: .waitingForPane, observation: o, elapsed: 1, expect: owned), .wait)
        XCTAssertEqual(T.step(state: .waitingForPane, observation: o, elapsed: 60, expect: owned), .fail(.shellNotReady))
        XCTAssertEqual(T.step(state: .waitingForPane, observation: o, elapsed: 60, expect: session), .skip(.otherProgram))
    }

    /// #45 phase 5: the session a continue run would resume already runs in the foreground.
    func testTheSessionToResumeAlreadyRunning() {
        let resume = T.Expectation(agent: .claude, sessionID: "abc", startsAgent: true, ownsPane: false)
        XCTAssertEqual(T.step(state: .waitingForPane, observation: agent("abc"), elapsed: 1, expect: resume), .useRunningAgent)
        var remembered = agent(nil)  // its usage report got old; the same process reported "abc" before
        remembered.rememberedSessionID = "abc"
        XCTAssertEqual(T.step(state: .waitingForPane, observation: remembered, elapsed: 1, expect: resume), .useRunningAgent)
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: remembered, elapsed: 1,
                              expect: T.Expectation(agent: .claude, sessionID: "abc")), .paste, "pasted into it once idle")
        XCTAssertEqual(T.step(state: .waitingForPane, observation: agent("other"), elapsed: 1, expect: resume), .skip(.differentSession))
        XCTAssertEqual(T.step(state: .waitingForPane, observation: agent(nil), elapsed: 1, expect: resume), .skip(.agentRunning),
                       "a Claude Code that never reported this session (started later) is left alone")
        var wrongAgent = codex()
        wrongAgent.sessionID = "abc"
        XCTAssertEqual(T.step(state: .waitingForPane, observation: wrongAgent, elapsed: 1, expect: resume), .skip(.notClaude))
    }

    func testShellWaitsForAQueuedResumeOrSwitch() {
        var o = shell
        o.resumeQueued = true
        XCTAssertEqual(T.step(state: .waitingForPane, observation: o, elapsed: 1, expect: owned), .wait)
        o = shell
        o.accountSwitchInProgress = true
        XCTAssertEqual(T.step(state: .waitingForPane, observation: o, elapsed: 1, expect: owned), .wait)
    }

    func testNeverTypesIntoAnAgentOrAnotherProgram() {
        var o = shell
        o.agentOnTerminal = true // backgrounded Claude Code
        XCTAssertEqual(T.step(state: .waitingForPane, observation: o, elapsed: 1, expect: owned), .skip(.agentRunning))
        XCTAssertEqual(T.step(state: .waitingForPane, observation: agent(nil), elapsed: 1, expect: session), .skip(.agentRunning))
        // `sleep 60` in the user's pane: left alone after a short grace.
        o = T.Observation()
        o.foreground = .other
        XCTAssertEqual(T.step(state: .waitingForPane, observation: o, elapsed: 1, expect: session), .wait)
        XCTAssertEqual(T.step(state: .waitingForPane, observation: o, elapsed: 3, expect: session), .skip(.otherProgram))
        // In the run's own pane (a slow shell startup) it waits up to the timeout.
        XCTAssertEqual(T.step(state: .waitingForPane, observation: o, elapsed: 30, expect: owned), .wait)
        XCTAssertEqual(T.step(state: .waitingForPane, observation: o, elapsed: 60, expect: owned), .fail(.shellNotReady))
        // Not known yet.
        XCTAssertEqual(T.step(state: .waitingForPane, observation: T.Observation(), elapsed: 1, expect: owned), .wait)
        XCTAssertEqual(T.step(state: .waitingForPane, observation: T.Observation(), elapsed: 61, expect: owned), .fail(.shellNotReady))
    }

    func testPaneClosed() {
        var o = shell
        o.paneExists = false
        for state in [ScheduleRunState.waitingForPane, .waitingForAgent, .typing] {
            XCTAssertEqual(T.step(state: state, observation: o, elapsed: 1, expect: owned), .fail(.paneClosed), "\(state)")
        }
    }

    // MARK: waitingForAgent

    func testPastesIntoIdleClaudeCode() {
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: agent(), elapsed: 1, expect: session), .paste)
        // Any Claude Code the run started, whatever its session.
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: agent(nil), elapsed: 1, expect: owned), .paste)
    }

    func testNeverPastesIntoABusyAgent() {
        var o = agent()
        o.activity = .busy
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: o, elapsed: 1, expect: session), .wait)
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: o, elapsed: 30 * 60, expect: session), .fail(.agentBusy))
        o = agent()
        o.activity = .needsInput // typing would answer a permission prompt
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: o, elapsed: 1, expect: session), .wait)
        o = agent()
        o.subagentRunning = true
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: o, elapsed: 1, expect: session), .wait)
        o = agent()
        o.screenUnchangedFor = 1.9
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: o, elapsed: 1, expect: session), .wait)
        o = agent()
        o.accountSwitchInProgress = true
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: o, elapsed: 1, expect: session), .wait)
        o = agent()
        o.resumeQueued = true
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: o, elapsed: 1, expect: session), .wait)
        o = agent()
        o.choiceOnScreen = true
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: o, elapsed: 1, expect: session), .wait)
    }

    func testOnlyTheExpectedSession() {
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: agent("other"), elapsed: 1, expect: session),
                       .skip(.differentSession))
        // Not reported yet (just resumed): wait for it, never paste blind.
        let resumed = T.Expectation(sessionID: "abc", startsAgent: true, ownsPane: false)
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: agent(nil), elapsed: 5, expect: resumed), .wait)
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: agent(nil), elapsed: 120, expect: resumed), .fail(.agentDidNotStart))
        var codex = agent()
        codex.agent = .codex
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: codex, elapsed: 1, expect: session), .skip(.notClaude))
    }

    /// Problems only a person can fix are notified once per streak (#801); others every time.
    func testNotifiedOnce() {
        for reason in [ScheduleReason.paneNotFound, .ambiguousTarget, .sessionOfOtherAccount, .claudeLoginExpired] {
            XCTAssertTrue(reason.notifiedOnce, "\(reason)")
        }
        for reason in [ScheduleReason.inputBoxNotFound, .agentBusy, .agentDidNotStart, .previousRunActive] {
            XCTAssertFalse(reason.notifiedOnce, "\(reason)")
        }
    }

    /// A streak of the same failure is told again each time 12 more hours have passed since it began (#801).
    func testRepeatsNoticeEvery12Hours() {
        let start = Date(timeIntervalSince1970: 0), h: TimeInterval = 3600
        XCTAssertFalse(T.repeatsNotice(run: start.addingTimeInterval(0.5 * h), previous: start, streakStart: start))
        XCTAssertFalse(T.repeatsNotice(run: start.addingTimeInterval(11.5 * h), previous: start.addingTimeInterval(11 * h), streakStart: start))
        XCTAssertTrue(T.repeatsNotice(run: start.addingTimeInterval(12 * h), previous: start.addingTimeInterval(11.5 * h), streakStart: start))
        XCTAssertFalse(T.repeatsNotice(run: start.addingTimeInterval(12.5 * h), previous: start.addingTimeInterval(12 * h), streakStart: start))
        // A daily run: every day.
        XCTAssertTrue(T.repeatsNotice(run: start.addingTimeInterval(24 * h), previous: start, streakStart: start))
    }

    /// A prompt Claude Code answered with its expired sign-in line: failed, not confirmed (#790).
    func testFailsWhenTheSignInExpired() {
        var o = agent()
        o.promptSubmitted = true
        o.loginExpiredSinceEnter = true
        XCTAssertEqual(T.step(state: .confirming, observation: o, elapsed: 1), .fail(.claudeLoginExpired))
        let line = { (stamp: String, extra: String) in
            #"{"type":"assistant","timestamp":"\#(stamp)","isApiErrorMessage":true\#(extra)}"#
        }
        let tail = Data(("cut-off line\n" + line("2026-12-15T17:30:03.292Z", #","error":"authentication_failed""#) + "\n").utf8)
        let since = ISO8601DateFormatter().date(from: "2026-12-15T17:30:01Z")!
        XCTAssertTrue(ClaudeTurnState.authenticationFailed(transcriptTail: tail, since: since))
        // An older failure (an earlier firing) or another error does not count.
        XCTAssertFalse(ClaudeTurnState.authenticationFailed(transcriptTail: tail, since: since.addingTimeInterval(10)))
        let other = Data((line("2026-12-15T17:30:03.292Z", #","error":"rate_limit""#) + "\n").utf8)
        XCTAssertFalse(ClaudeTurnState.authenticationFailed(transcriptTail: other, since: since))
    }

    /// Claude Code asking what to do with a session of another account: the run fails at once (notified), instead of
    /// holding the pane for hours while every firing in between is skipped (#787).
    func testFailsAtTheOtherAccountQuestion() {
        // Not a numbered choice: no box either.
        var question = agent(nil)
        question.inputBoxMissing = true
        question.otherAccountQuestion = true
        for expect in [T.Expectation(sessionID: "abc", startsAgent: true, ownsPane: false),
                       T.Expectation(sessionID: nil, startsAgent: false, ownsPane: false)] {
            XCTAssertEqual(T.step(state: .waitingForAgent, observation: question, elapsed: 2, expect: expect),
                           .fail(.sessionOfOtherAccount))
        }
        // With the input box there, the words are output, not the question.
        var shown = question
        shown.inputBoxMissing = false
        XCTAssertNotEqual(T.step(state: .waitingForAgent, observation: shown, elapsed: 2,
                                 expect: T.Expectation(sessionID: nil, startsAgent: false, ownsPane: false)), .fail(.sessionOfOtherAccount))
        question.otherAccountQuestion = false
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: question, elapsed: 2,
                              expect: T.Expectation(sessionID: "abc", startsAgent: true, ownsPane: false)), .wait)
    }

    /// While a switch resumes the session, the account question is the person's to answer: the run waits (a day at
    /// most) instead of failing (#858).
    func testWaitsThroughTheAccountQuestionWhileResuming() {
        var question = agent(nil)
        question.inputBoxMissing = true
        question.otherAccountQuestion = true
        question.accountResuming = true
        let expect = T.Expectation(sessionID: "abc", startsAgent: true, ownsPane: false)
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: question, elapsed: 3600, expect: expect), .wait)
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: question, elapsed: T.accountQuestionWait, expect: expect),
                       .fail(.sessionOfOtherAccount))
    }

    /// Claude Code's copy of the session (the pane's lineage) counts as the session; a new id still being checked is
    /// waited for; any other id is another session (#858).
    func testLineageCopyCountsAsTheSession() {
        var expect = T.Expectation(sessionID: "abc", startsAgent: false, ownsPane: false)
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: agent("copy"), elapsed: 2, expect: expect),
                       .skip(.differentSession))
        var pending = agent("copy")
        pending.lineagePending = true
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: pending, elapsed: 2, expect: expect), .wait)
        expect.lineage = ["abc", "copy"]
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: agent("copy"), elapsed: 2, expect: expect), .paste)
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: agent("other"), elapsed: 2, expect: expect),
                       .skip(.differentSession))
    }

    /// The folder trust question for a folder another account trusts: answered (Return) when the run started the
    /// agent; never into an agent the run found running, nor for any other question (#775).
    func testAnswersTheTrustQuestionOfAFolderTrustedElsewhere() {
        let resumed = T.Expectation(sessionID: "abc", startsAgent: true, ownsPane: false)
        var question = agent(nil)
        question.choiceOnScreen = true
        question.inputBoxMissing = true
        question.trustQuestionAnswerable = true
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: question, elapsed: 2, expect: resumed), .answerTrust)
        let running = T.Expectation(sessionID: "abc", startsAgent: false, ownsPane: false)
        XCTAssertNotEqual(T.step(state: .waitingForAgent, observation: question, elapsed: 2, expect: running), .answerTrust)
        question.trustQuestionAnswerable = false
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: question, elapsed: 2, expect: resumed), .wait)
        // Once the session reports, there is no question to answer.
        var reported = agent("abc")
        reported.trustQuestionAnswerable = true
        XCTAssertNotEqual(T.step(state: .waitingForAgent, observation: reported, elapsed: 2, expect: resumed), .answerTrust)
    }

    /// Claude Code asks something before the session starts (the folder trust question under a new account): the run
    /// waits for a person's answer, then for the session, and types nothing into the question.
    func testWaitsForTheAnswerToAStartDialog() {
        let resumed = T.Expectation(sessionID: "abc", startsAgent: true, ownsPane: false)
        var dialog = agent(nil)
        dialog.choiceOnScreen = true
        dialog.inputBoxMissing = true
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: dialog, elapsed: 120, expect: resumed), .wait)
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: dialog, elapsed: 7 * 3600, expect: resumed), .wait)
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: dialog, elapsed: T.startDialogWait, expect: resumed),
                       .fail(.agentDidNotStart))
        var choice = agent(nil)
        choice.choiceOnScreen = true
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: choice, elapsed: 600, expect: resumed), .wait)
        // No box and no question (a screen cmds cannot read): not hours, it holds the pane (#726).
        var unreadable = agent(nil)
        unreadable.inputBoxMissing = true
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: unreadable, elapsed: 600, expect: resumed), .wait)
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: unreadable, elapsed: T.idleWait, expect: resumed),
                       .fail(.inputBoxNotFound))
        // A person answered a question after 2 hours; the next screen has no box yet (Press Enter, a redraw): timed
        // from the answer, not from the start of the run.
        unreadable.sinceChoice = 5
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: unreadable, elapsed: 2 * 3600, expect: resumed), .wait)
        unreadable.sinceChoice = T.idleWait
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: unreadable, elapsed: 2 * 3600, expect: resumed),
                       .fail(.inputBoxNotFound))
        // Answered 5 s ago, after 7 hours: the session has 120 s from the answer to start.
        var answered = agent(nil)
        answered.sinceStartDialog = 5
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: answered, elapsed: 7 * 3600, expect: resumed), .wait)
        answered.sinceStartDialog = 120
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: answered, elapsed: 7 * 3600, expect: resumed),
                       .fail(.agentDidNotStart))
        // The session started: the prompt goes in.
        var started = agent()
        started.sinceStartDialog = 8
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: started, elapsed: 7 * 3600, expect: resumed), .paste)
    }

    /// Two schedules for one pane due in the same minute: the second waits for the first, it is not skipped.
    func testRunsForOnePaneTakeTurns() {
        XCTAssertEqual(T.turnStep(paneInUse: false, waited: 0), .proceed)
        XCTAssertEqual(T.turnStep(paneInUse: true, waited: 0), .wait)
        XCTAssertEqual(T.turnStep(paneInUse: true, waited: T.turnWait - 1), .wait)
        XCTAssertEqual(T.turnStep(paneInUse: true, waited: T.turnWait), .skip(.paneInUse))
        // Free again after a long wait: it goes on.
        XCTAssertEqual(T.turnStep(paneInUse: false, waited: T.turnWait), .proceed)
    }

    /// After the Mac was off every schedule whose time passed catches up at once: beyond five at work they wait.
    func testRunsBeyondTheLimitWaitForASlot() {
        let limit = ScheduleLimits.maxActiveRuns
        XCTAssertEqual(T.slotStep(inProgress: limit - 1, waited: 0), .proceed)
        XCTAssertEqual(T.slotStep(inProgress: limit, waited: 0), .wait)
        XCTAssertEqual(T.slotStep(inProgress: limit + 3, waited: T.turnWait - 1), .wait)
        XCTAssertEqual(T.slotStep(inProgress: limit, waited: T.turnWait), .skip(.tooManyRuns))
        XCTAssertEqual(T.slotStep(inProgress: 0, waited: T.turnWait), .proceed)
    }

    /// A catch-up run right after a restart: the pane is at its shell, its session about to be resumed.
    func testCatchUpWaitsForTheSessionToBeResumed() {
        let caughtUp = T.Expectation(agent: nil, awaitsResume: true)
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: shell, elapsed: 2, expect: caughtUp), .wait)
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: shell, elapsed: T.resumeWait - 1, expect: caughtUp), .wait)
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: shell, elapsed: T.resumeWait, expect: caughtUp),
                       .skip(.agentNotRunning))
        // Resumed and idle: the prompt goes in.
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: agent(), elapsed: 300, expect: caughtUp), .paste)
        // The pane's shell is still starting (not a shell at its prompt yet): waited for as well, then left alone.
        var other = T.Observation()
        other.foreground = .other
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: other, elapsed: 2, expect: caughtUp), .wait)
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: other, elapsed: T.resumeWait, expect: caughtUp), .skip(.otherProgram))
        // A pane that offers no session does not wait.
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: shell, elapsed: 2, expect: T.Expectation(agent: nil)),
                       .skip(.agentNotRunning))
    }

    func testAgentStartingOrGone() {
        // After typing `claude`: the shell is still in front for a moment.
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: shell, elapsed: 2, expect: owned), .wait)
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: shell, elapsed: 120, expect: owned), .fail(.agentDidNotStart))
        // A queued resume will start it.
        var queued = shell
        queued.resumeQueued = true
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: queued, elapsed: 2, expect: session), .wait)
        // The session's Claude Code quit before the run could type.
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: shell, elapsed: 2, expect: session), .skip(.agentNotRunning))
        var other = T.Observation()
        other.foreground = .other
        XCTAssertEqual(T.step(state: .waitingForAgent, observation: other, elapsed: 2, expect: session), .skip(.otherProgram))
    }

    // MARK: typing, confirming

    func testReturnFollowsThePaste() {
        XCTAssertEqual(T.step(state: .typing, observation: agent(), elapsed: 0.1), .wait)
        XCTAssertEqual(T.step(state: .typing, observation: agent(), elapsed: 0.4), .enter)
        // Never Return into a shell: Claude Code quit after the paste.
        XCTAssertEqual(T.step(state: .typing, observation: shell, elapsed: 0.4), .fail(.agentNotRunning))
    }

    func testConfirming() {
        var o = agent()
        XCTAssertEqual(T.step(state: .confirming, observation: o, elapsed: 1), .wait)
        o.promptSubmitted = true
        XCTAssertEqual(T.step(state: .confirming, observation: o, elapsed: 1), .wait)
        XCTAssertEqual(T.step(state: .confirming, observation: o, elapsed: T.loginCheckDelay), .succeed(.confirmed))
        XCTAssertEqual(T.step(state: .confirming, observation: agent(), elapsed: 20), .succeed(.unconfirmed))
        var closed = agent()
        closed.paneExists = false
        XCTAssertEqual(T.step(state: .confirming, observation: closed, elapsed: 1), .succeed(.unconfirmed))
    }

    func testFinalStatesDoNothing() {
        for state in ScheduleRunState.allCases where !state.isActive {
            XCTAssertEqual(T.step(state: state, observation: shell, elapsed: 100), .wait)
        }
    }

    // MARK: screen

    func testChoiceOnScreen() {
        XCTAssertTrue(T.showsChoice(screen: """
             Do you trust the files in this folder?

             ❯ 1. Yes, proceed
               2. No, exit
            """))
        XCTAssertTrue(T.showsChoice(screen: "│ ❯ 1. Yes\n│   2. Yes, and don't ask again\n│   3. No"))
        XCTAssertFalse(T.showsChoice(screen: "╭────╮\n│ >  │\n╰────╯\n  ? for shortcuts"))
        XCTAssertFalse(T.showsChoice(screen: "> 1+1 is 2"))
        XCTAssertFalse(T.showsChoice(screen: "user@mac ~ % "))
        // An earlier prompt that began "1." above the input box is no question (#818).
        let rule = String(repeating: "─", count: 40)
        XCTAssertFalse(T.showsChoice(screen: "> 1. Check the build\n  2. Report\n\n⏺ Done.\n\(rule)\n❯ \n\(rule)\n  ? for shortcuts"))
        XCTAssertFalse(T.showsChoice(screen: "❯ 1. Check the build\n\n⏺ Done.\n\(rule)\n❯ \n\(rule)"))
        let titled = String(repeating: "─", count: 30) + " name " + String(repeating: "─", count: 4)
        XCTAssertFalse(T.showsChoice(screen: "❯ 1. Check the build\n⏺ Done.\n\(titled)\n❯ \n\(rule)"))
        // In the box (typed) or with no box (a dialog): still a choice.
        XCTAssertTrue(T.showsChoice(screen: "⏺ Done.\n\(rule)\n❯ 1. typed\n\(rule)"))
        XCTAssertTrue(T.showsChoice(screen: "> 1. Check the build\n\n Do you want to proceed?\n ❯ 1. Yes\n   2. No"))
    }

    // MARK: Which pane holds the session (#55)

    func testSessionPaneKeepsTheChosenPane() {
        // Two panes hold the same session: the schedule's own pane gets the prompt, not the first one.
        XCTAssertEqual(T.sessionPane(preferred: "p2", running: ["p1", "p2"], remembering: []), .pane("p2"))
        XCTAssertEqual(T.sessionPane(preferred: "p2", running: [], remembering: ["p1", "p2"]), .pane("p2"))
        // Ambiguous without it (its id is stale after a restart, or none was given): skipped.
        XCTAssertEqual(T.sessionPane(preferred: "p9", running: ["p1", "p2"], remembering: []), .ambiguous)
        XCTAssertEqual(T.sessionPane(preferred: nil, running: [], remembering: ["p1", "p2"]), .ambiguous)
    }

    func testSessionPaneRunningWins() {
        XCTAssertEqual(T.sessionPane(preferred: nil, running: ["p1"], remembering: []), .pane("p1"))
        XCTAssertEqual(T.sessionPane(preferred: "p9", running: [], remembering: ["p3"]), .pane("p3"))
        // Never a second copy: a pane running the session wins over the chosen pane that only remembers it.
        XCTAssertEqual(T.sessionPane(preferred: "p2", running: ["p1"], remembering: ["p2"]), .pane("p1"))
        XCTAssertEqual(T.sessionPane(preferred: nil, running: ["p1"], remembering: ["p2", "p3"]), .pane("p1"))
        XCTAssertEqual(T.sessionPane(preferred: "p1", running: [], remembering: []), .none)
    }

    private func seen(_ change: (inout T.Observation) -> Void = { _ in }) -> T.Observation {
        var o = T.Observation()
        (o.foreground, o.agent, o.activity) = (.agent, .claude, .idle)
        change(&o)
        return o
    }

    /// What a run waiting for its agent sees, for the next look (`PaneLooks`, #1264).
    func testWhatKeepsAPromptBack() {
        for held in [seen { $0.choiceOnScreen = true }, seen { $0.inputBoxMissing = true }, seen { $0.inputHasText = true },
                     seen { $0.personTyping = true }, seen { $0.paneAccountLimited = true }, seen { $0.activity = .needsInput },
                     seen { ($0.agent, $0.choiceOnScreen) = (.antigravity, true) }] {
            XCTAssertEqual(T.obstacle(held), .held)
            // Over in a moment, or answered by cmds itself.
            for change: (inout T.Observation) -> Void in [
                { $0.accountSwitchInProgress = true }, { $0.resumeQueued = true }, { $0.otherInputInProgress = true },
                { $0.trustQuestionAnswerable = true }, { $0.foreground = .shell }, { $0.foreground = .other }, { $0.foreground = .unknown }] {
                var o = held
                change(&o)
                XCTAssertEqual(T.obstacle(o), .passing)
            }
        }
        for agent in [AgentKind.claude, .codex] {
            XCTAssertEqual(T.obstacle(seen { ($0.agent, $0.activity) = (agent, .busy) }), .work)
            XCTAssertEqual(T.obstacle(seen { ($0.agent, $0.subagentRunning) = (agent, true) }), .work)
        }
        for agent in [AgentKind.antigravity, .other, nil] {
            XCTAssertEqual(T.obstacle(seen { ($0.agent, $0.activity) = (agent, .busy) }), .passing, "only its screen tells")
        }
        XCTAssertEqual(T.obstacle(seen()), .passing, "only has to settle")
        XCTAssertEqual(T.obstacle(seen { $0.workingOnScreen = true }), .passing)
    }

    /// Fewer looks are safe only where the look itself types nothing: in every combination of what a look can see.
    func testNothingIsTypedWhereTheNextLookIsLater() {
        let flags: [WritableKeyPath<T.Observation, Bool>] = [
            \.choiceOnScreen, \.inputBoxMissing, \.inputHasText, \.personTyping, \.paneAccountLimited, \.trustQuestionAnswerable,
            \.accountSwitchInProgress, \.resumeQueued, \.otherInputInProgress, \.subagentRunning]
        let expects = [T.Expectation(agent: nil), T.Expectation(agent: nil, sessionID: "s", startsAgent: true)]
        var typed = 0
        for bits in 0..<(1 << flags.count) {
            for activity in [AgentActivity.idle, .busy, .needsInput, .none] {
                for agent in [AgentKind.claude, .codex] {
                    var o = seen { ($0.agent, $0.activity, $0.agentReported) = (agent, activity, true) }
                    o.screenUnchangedFor = PaneReadiness.codexIdleTime
                    for (i, flag) in flags.enumerated() { o[keyPath: flag] = bits & (1 << i) != 0 }
                    for expect in expects {
                        let step = T.step(state: .waitingForAgent, observation: o, elapsed: 1, expect: expect)
                        guard step == .paste || step == .answerTrust else { continue }
                        typed += 1
                        XCTAssertEqual(T.obstacle(o), .passing, "\(step) \(agent) \(activity) \(bits)")
                    }
                }
            }
        }
        XCTAssertGreaterThan(typed, 0)
    }
}
