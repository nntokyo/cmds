import XCTest
@testable import CmdsCore

final class StallNoticeTests: XCTestCase {
    private let on = StallNotice.Settings(enabled: true, toTag: "t-told", inputMinutes: 10, queueMinutes: 15)
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func testOffAndUnsetByDefault() {
        let settings = StallNotice.Settings()
        XCTAssertFalse(settings.enabled)
        XCTAssertNil(settings.toTag)
        XCTAssertEqual(settings.inputMinutes, 10)
        XCTAssertEqual(settings.queueMinutes, 15)
        XCTAssertEqual(settings.idleMinutes, 10)
        XCTAssertFalse(settings.idleRepeat)
    }

    func testAgentAskingForInputIsAStallOnlyAfterTheMinutes() {
        let asking = [StallNotice.Asking(pane: "p1", seconds: 9 * 60 + 59), .init(pane: "p2", seconds: 10 * 60),
                      .init(pane: "p3", seconds: 4 * 3600 + 30)]
        let stalls = StallNotice.stalls(asking: asking, waiting: [], settings: on, toPane: "p9")
        XCTAssertEqual(stalls.map(\.pane), ["p3", "p2"])
        XCTAssertEqual(stalls.map(\.minutes), [240, 10])
        XCTAssertTrue(stalls.allSatisfy { $0.kind == .needsInput && $0.reason == .permissionOrQuestion })
    }

    func testPanesAtTheAccountQuestionAreOneLine() {
        // #858: a switch of many panes; three wait at Claude Code's account question, one at a permission prompt.
        let asking = [StallNotice.Asking(pane: "p3", seconds: 700, accountQuestion: true),
                      StallNotice.Asking(pane: "p1", seconds: 900, accountQuestion: true),
                      StallNotice.Asking(pane: "p2", seconds: 650, accountQuestion: true),
                      StallNotice.Asking(pane: "p9", seconds: 800),
                      StallNotice.Asking(pane: "p4", seconds: 60, accountQuestion: true)]
        let waiting = [StallNotice.Waiting(pane: "p1", tag: "t1", seconds: 1200, hold: .needsInput)]
        let stalls = StallNotice.stalls(asking: asking, waiting: waiting, settings: on, toPane: nil)
        XCTAssertEqual(stalls.count, 2, "one line for the question, one for the permission prompt; p1's kept line not also")
        let question = stalls.first { $0.reason == .accountQuestion }
        XCTAssertEqual(question?.panes, ["p1", "p2", "p3"], "not p4: under the minutes")
        XCTAssertNil(question?.pane)
        XCTAssertEqual(question?.minutes, 15)
        XCTAssertEqual(question?.key, StallNotice.accountQuestionKey(["p1", "p2", "p3"]))
        XCTAssertEqual(question.map(StallNotice.line),
                       "cmds 詰まり通知: ペイン p1, p2, p3（3個） / アカウントの質問待ち / 最長 15 分 / 理由 account-question")
        XCTAssertEqual(stalls.first { $0.pane == "p9" }?.reason, .permissionOrQuestion)
        // One more pane at the question: a new stall, told at once; the old line, if it still waits, is taken back.
        let more = StallNotice.stalls(asking: asking + [StallNotice.Asking(pane: "p5", seconds: 610, accountQuestion: true)],
                                      waiting: [], settings: on, toPane: nil)
        let moreQuestion = more.first { $0.reason == .accountQuestion }
        XCTAssertEqual(moreQuestion?.panes, ["p1", "p2", "p3", "p5"])
        var state = StallNotice.State()
        if let question { state.sent(question, at: Date(), line: "q1") }
        XCTAssertEqual(StallNotice.stale(more, state: &state, waiting: ["q1"]), ["q1"])
        XCTAssertEqual(StallNotice.due(more, state: &state, now: Date()).filter { $0.reason == .accountQuestion }.count, 1)
    }

    func testKeptInstructionNotTypedInIsAStallWithItsReason() {
        let waiting = [StallNotice.Waiting(pane: "p1", tag: "t1", seconds: 14 * 60, hold: .typedInput),
                       .init(pane: "p2", tag: "t2", seconds: 15 * 60, hold: .typedInput),
                       .init(pane: "p3", tag: "t3", seconds: 16 * 60, hold: .busy),
                       .init(pane: nil, tag: "t4", seconds: 17 * 60, hold: .paneNotFound),
                       .init(pane: "p5", tag: "t5", seconds: 18 * 60, hold: nil)]
        let stalls = StallNotice.stalls(asking: [], waiting: waiting, settings: on, toPane: "p9")
        XCTAssertEqual(stalls.map(\.pane), ["p5", nil, "p3", "p2"])
        XCTAssertEqual(stalls.map(\.reason), [.unknown, .paneClosed, .busy, .typedInput])
        XCTAssertTrue(stalls.allSatisfy { $0.kind == .undelivered })
        XCTAssertEqual(Set(stalls.map(\.key)).count, 4)
    }

    func testEveryHoldHasAReasonWord() {
        let holds: [PaneQueueHold] = [.busy, .needsInput, .choiceOnScreen, .noInputBox, .typedInput, .agentNotRunning, .otherProgram, .otherInput, .paneNotFound, .accountLimited]
        XCTAssertEqual(holds.map { StallNotice.Reason(hold: $0).rawValue },
                       ["busy", "needs-input", "needs-input", "needs-input", "typed-input", "no-agent", "other-program", "other-input", "pane-closed", "limit"])
    }

    func testThePaneThatIsToldIsNeverReported() {
        let asking = [StallNotice.Asking(pane: "p9", seconds: 3600)]
        let waiting = [StallNotice.Waiting(pane: "p9", tag: "t-told", seconds: 3600, hold: .busy, from: "p1"),
                       // Not open: known by its tag only.
                       .init(pane: nil, tag: "t-told", seconds: 3600, hold: .paneNotFound)]
        XCTAssertEqual(StallNotice.stalls(asking: asking, waiting: waiting, settings: on, toPane: "p9"), [])
        XCTAssertEqual(StallNotice.stalls(asking: [], waiting: [waiting[1]], settings: on, toPane: nil), [])
    }

    func testLinesOfCmdsItselfAreNeverReported() {
        let waiting = [StallNotice.Waiting(pane: "p2", tag: "t2", seconds: 3600, hold: .busy, from: StallNotice.queueSource)]
        XCTAssertEqual(StallNotice.stalls(asking: [], waiting: waiting, settings: on, toPane: "p9"), [])
    }

    func testOneLinePerPaneWhenItsInstructionWaitsForTheSameQuestion() {
        let asking = [StallNotice.Asking(pane: "p1", seconds: 1200)]
        let held = StallNotice.Waiting(pane: "p1", tag: "t1", seconds: 1200, hold: .needsInput)
        XCTAssertEqual(StallNotice.stalls(asking: asking, waiting: [held], settings: on, toPane: nil).map(\.kind), [.needsInput])
        // Held for the question as seen on screen (#824): still one line.
        for hold in [PaneQueueHold.choiceOnScreen, .noInputBox] {
            let seen = StallNotice.Waiting(pane: "p1", tag: "t1", seconds: 1200, hold: hold)
            XCTAssertEqual(StallNotice.stalls(asking: asking, waiting: [seen], settings: on, toPane: nil).map(\.kind), [.needsInput])
        }
        // A different reason is a second stall; so is a question that is not long enough yet.
        let typed = StallNotice.Waiting(pane: "p1", tag: "t1", seconds: 1200, hold: .typedInput)
        XCTAssertEqual(StallNotice.stalls(asking: asking, waiting: [typed], settings: on, toPane: nil).count, 2)
        let young = [StallNotice.Asking(pane: "p1", seconds: 60)]
        XCTAssertEqual(StallNotice.stalls(asking: young, waiting: [held], settings: on, toPane: nil).map(\.kind), [.undelivered])
    }

    func testAgentWithNothingInProgressIsAStallAfterTheMinutes() {
        let idle = [StallNotice.Asking(pane: "p1", seconds: 9 * 60 + 59), .init(pane: "p2", seconds: 10 * 60),
                    .init(pane: "p3", seconds: 3 * 3600), .init(pane: "p9", seconds: 3600)]
        let stalls = StallNotice.stalls(asking: [], waiting: [], idle: idle, settings: on, toPane: "p9")
        XCTAssertEqual(stalls.map(\.pane), ["p3", "p2"])
        XCTAssertEqual(stalls.map(\.minutes), [180, 10])
        XCTAssertTrue(stalls.allSatisfy { $0.kind == .idle && $0.reason == .idle })
        XCTAssertEqual(StallNotice.line(stalls[1]), "cmds 詰まり通知: ペイン p2 / 待機中 / 10 分 / 理由 idle")
        // Its own minutes; 0 turns only this kind off.
        var settings = on
        settings.idleMinutes = 181
        XCTAssertEqual(StallNotice.stalls(asking: [], waiting: [], idle: idle, settings: settings, toPane: "p9"), [])
        settings.idleMinutes = 0
        XCTAssertEqual(StallNotice.stalls(asking: [], waiting: [], idle: idle, settings: settings, toPane: "p9"), [])
        let asking = [StallNotice.Asking(pane: "p4", seconds: 3600)]
        XCTAssertEqual(StallNotice.stalls(asking: asking, waiting: [], idle: idle, settings: settings, toPane: "p9").map(\.kind),
                       [.needsInput])
    }

    func testIdleAgentWithAnInstructionNotTypedInGetsOneLine() {
        let idle = [StallNotice.Asking(pane: "p1", seconds: 3600)]
        let typed = StallNotice.Waiting(pane: "p1", tag: "t1", seconds: 3600, hold: .typedInput)
        XCTAssertEqual(StallNotice.stalls(asking: [], waiting: [typed], idle: idle, settings: on, toPane: nil).map(\.kind),
                       [.undelivered])
        // An instruction that has not waited long enough yet does not hide the idle agent.
        let young = StallNotice.Waiting(pane: "p1", tag: "t1", seconds: 60, hold: .typedInput)
        XCTAssertEqual(StallNotice.stalls(asking: [], waiting: [young], idle: idle, settings: on, toPane: nil).map(\.kind), [.idle])
    }

    func testIdleAgentIsToldOnceEachTimeItBecomesIdle() {
        let idle = StallNotice.Stall(pane: "p1", kind: .idle, minutes: 10, reason: .idle, key: "p1:idle")
        let other = StallNotice.Stall(pane: "p2", kind: .idle, minutes: 10, reason: .idle, key: "p2:idle")
        let asking = StallNotice.Stall(pane: "p3", kind: .needsInput, minutes: 10, reason: .permissionOrQuestion, key: "p3:needsInput")
        var state = StallNotice.State()
        // A night with every agent idle: one line per agent, however long it lasts; the question is told every hour.
        var lines: [StallNotice.Stall] = []
        for minute in 0..<600 {
            let now = t0 + Double(minute) * 60
            for stall in StallNotice.due([idle, other, asking], state: &state, now: now) {
                state.sent(stall, at: now)
                lines.append(stall)
            }
        }
        XCTAssertEqual(lines.filter { $0.kind == .idle }.map(\.pane), ["p1", "p2"])
        XCTAssertEqual(lines.filter { $0.kind == .needsInput }.count, 10)
        // It worked (the stall was over), then became idle again: one more line.
        XCTAssertEqual(StallNotice.due([other], state: &state, now: t0 + 36060), [])
        XCTAssertEqual(StallNotice.due([idle, other], state: &state, now: t0 + 36120), [idle])
    }

    func testIdleAgentIsToldEveryHourWhenAskedFor() {
        let idle = StallNotice.Stall(pane: "p1", kind: .idle, minutes: 10, reason: .idle, key: "p1:idle")
        var state = StallNotice.State()
        state.sent(idle, at: t0)
        XCTAssertEqual(StallNotice.due([idle], state: &state, now: t0 + 3600, repeatsIdle: false), [])
        XCTAssertEqual(StallNotice.due([idle], state: &state, now: t0 + 1800, repeatsIdle: true), [])
        XCTAssertEqual(StallNotice.due([idle], state: &state, now: t0 + 3600, repeatsIdle: true), [idle])
    }

    func testSettingsWithoutIdleMinutesTakeTheDefault() throws {
        let old = Data(#"{"enabled":true,"toTag":"t1","inputMinutes":5,"queueMinutes":20}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(StallNotice.Settings.self, from: old),
                       StallNotice.Settings(enabled: true, toTag: "t1", inputMinutes: 5, queueMinutes: 20, idleMinutes: 10))
        let odd = Data(#"{"enabled":true,"toTag":"t1","idleMinutes":-3}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(StallNotice.Settings.self, from: odd).idleMinutes, 10)
        let off = Data(#"{"enabled":true,"toTag":"t1","idleMinutes":0}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(StallNotice.Settings.self, from: off).idleMinutes, 0)
        XCTAssertFalse(try JSONDecoder().decode(StallNotice.Settings.self, from: off).idleRepeat)
        let hourly = Data(#"{"enabled":true,"toTag":"t1","idleRepeat":true}"#.utf8)
        XCTAssertTrue(try JSONDecoder().decode(StallNotice.Settings.self, from: hourly).idleRepeat)
    }

    func testAStallIsToldOnceThenEveryHourAndAgainAfterItEnded() {
        let stall = StallNotice.Stall(pane: "p1", kind: .needsInput, minutes: 10, reason: .permissionOrQuestion, key: "p1:needsInput")
        var state = StallNotice.State()
        XCTAssertEqual(StallNotice.due([stall], state: &state, now: t0), [stall])
        // Not marked as sent (the line could not be kept): due again.
        XCTAssertEqual(StallNotice.due([stall], state: &state, now: t0 + 60), [stall])
        state.sent(stall, at: t0 + 60)
        XCTAssertEqual(StallNotice.due([stall], state: &state, now: t0 + 120), [])
        XCTAssertEqual(StallNotice.due([stall], state: &state, now: t0 + 60 + 3540), [])
        // The check an hour later, a moment early or late: told then, not a minute after.
        XCTAssertEqual(StallNotice.due([stall], state: &state, now: t0 + 60 + 3599.9), [stall])
        XCTAssertEqual(StallNotice.due([stall], state: &state, now: t0 + 60 + 3600), [stall])
        state.sent(stall, at: t0 + 3660)
        // Over, then stalled again: told at once.
        XCTAssertEqual(StallNotice.due([], state: &state, now: t0 + 3700), [])
        XCTAssertEqual(state.sentAt, [:])
        XCTAssertEqual(StallNotice.due([stall], state: &state, now: t0 + 3760), [stall])
    }

    func testNoSecondLineWhileTheFirstStillWaits() {
        var state = StallNotice.State()
        let stall = StallNotice.stalls(asking: [.init(pane: "p1", seconds: 600)], waiting: [], settings: on, toPane: "p9")
        XCTAssertEqual(StallNotice.stale(stall, state: &state, waiting: []), [])
        XCTAssertEqual(StallNotice.toKeep(StallNotice.due(stall, state: &state, now: t0), state: &state, now: t0), stall)
        state.sent(stall[0], at: t0, line: "q1")
        // An hour on the pane that is told has not read it: no second line, and the hour counts from now.
        let hour = t0.addingTimeInterval(3600)
        XCTAssertEqual(StallNotice.stale(stall, state: &state, waiting: ["q1"]), [])
        XCTAssertEqual(StallNotice.toKeep(StallNotice.due(stall, state: &state, now: hour), state: &state, now: hour), [])
        XCTAssertEqual(StallNotice.due(stall, state: &state, now: hour.addingTimeInterval(1800)), [])
        // Typed in since: the next hour's line is kept.
        let later = hour.addingTimeInterval(3600)
        XCTAssertEqual(StallNotice.stale(stall, state: &state, waiting: []), [])
        XCTAssertEqual(StallNotice.toKeep(StallNotice.due(stall, state: &state, now: later), state: &state, now: later), stall)
    }

    func testAWaitingLineIsTakenBackWhenItsStallIsOver() {
        var state = StallNotice.State()
        let stalls = StallNotice.stalls(asking: [.init(pane: "p1", seconds: 600), .init(pane: "p2", seconds: 600)], waiting: [],
                                        settings: on, toPane: "p9")
        state.sent(stalls[0], at: t0, line: "q1")
        state.sent(stalls[1], at: t0, line: "q2")
        // p1 was answered while both lines wait; an instruction of someone else (q7) is never touched.
        let left = stalls.filter { $0.pane == "p2" }
        XCTAssertEqual(StallNotice.stale(left, state: &state, waiting: ["q1", "q2", "q7"]), ["q1"])
        XCTAssertEqual(state.lines, [left[0].key: "q2"])
        // A line that was typed in is not taken back.
        XCTAssertEqual(StallNotice.stale([], state: &state, waiting: ["q7"]), [])
        XCTAssertEqual(state.lines, [:])
    }

    func testTheLinesLeaveRoomInTheQueueOfThePaneThatIsTold() {
        XCTAssertLessThan(StallNotice.maxWaitingLines, PaneQueue.maxPerPane)
        var state = StallNotice.State()
        let asking = (1...14).map { StallNotice.Asking(pane: "p\($0)", seconds: 600 + $0) }
        let stalls = StallNotice.stalls(asking: asking, waiting: [], settings: on, toPane: "p99")
        let first = StallNotice.toKeep(StallNotice.due(stalls, state: &state, now: t0), state: &state, now: t0)
        XCTAssertEqual(first.count, StallNotice.maxWaitingLines)
        for (index, stall) in first.enumerated() { state.sent(stall, at: t0, line: "q\(index)") }
        // All still wait: nothing more is kept, and the other four stay due.
        let minute = t0.addingTimeInterval(60)
        let waiting = Set(state.lines.values)
        XCTAssertEqual(StallNotice.stale(stalls, state: &state, waiting: waiting), [])
        let due = StallNotice.due(stalls, state: &state, now: minute)
        XCTAssertEqual(due.count, 4)
        XCTAssertEqual(StallNotice.toKeep(due, state: &state, now: minute), [])
        // Three were typed in: three more are kept.
        let read = Set(waiting.sorted().dropFirst(3))
        XCTAssertEqual(StallNotice.stale(stalls, state: &state, waiting: read), [])
        XCTAssertEqual(StallNotice.toKeep(StallNotice.due(stalls, state: &state, now: minute), state: &state, now: minute).count, 3)
    }

    func testTurningOnOrOffOrTellingAnotherPaneStartsOver() {
        var other = on
        other.inputMinutes = 30
        XCTAssertFalse(StallNotice.startsOver(from: on, to: other))
        other.toTag = "t-other"
        XCTAssertTrue(StallNotice.startsOver(from: on, to: other))
        var off = on
        off.enabled = false
        XCTAssertTrue(StallNotice.startsOver(from: on, to: off))
        XCTAssertTrue(StallNotice.startsOver(from: off, to: on))
    }

    func testIdleAgentsAreToldAgainAfterStartingOver() {
        // Told once, then the notice was turned off and on (or another pane is told): the runner starts with a new
        // state, so the agents that are still idle are told to the pane chosen now.
        var state = StallNotice.State()
        let idle = StallNotice.stalls(asking: [], waiting: [], idle: [.init(pane: "p5", seconds: 600)], settings: on, toPane: "p9")
        XCTAssertEqual(idle.map(\.kind), [.idle])
        state.sent(idle[0], at: t0, line: "q1")
        let morning = t0.addingTimeInterval(10 * 3600)
        XCTAssertEqual(StallNotice.due(idle, state: &state, now: morning), [])
        var off = on
        off.enabled = false
        XCTAssertTrue(StallNotice.startsOver(from: off, to: on))
        state = StallNotice.State()
        XCTAssertEqual(StallNotice.toKeep(StallNotice.due(idle, state: &state, now: morning), state: &state, now: morning), idle)
    }

    func testTheLineHasTheFixedFormAndNothingElse() {
        let asking = StallNotice.Stall(pane: "p12", kind: .needsInput, minutes: 240, reason: .permissionOrQuestion, key: "k")
        XCTAssertEqual(StallNotice.line(asking), "cmds 詰まり通知: ペイン p12 / 入力待ち / 240 分 / 理由 permission-or-question")
        let closed = StallNotice.Stall(pane: nil, kind: .undelivered, minutes: 15, reason: .paneClosed, key: "k")
        XCTAssertEqual(StallNotice.line(closed), "cmds 詰まり通知: ペイン - / 預けた指示が未達 / 15 分 / 理由 pane-closed")
        // Every line is one line that the queue accepts, whatever the reason.
        for reason in StallNotice.Reason.allCases {
            let line = StallNotice.line(.init(pane: "p1", kind: .undelivered, minutes: 1440, reason: reason, key: "k"))
            XCTAssertFalse(line.contains("\n"))
            XCTAssertNil(PaneQueue.problem(of: line))
        }
    }

    func testListTextHasTheTimeTheCountAndTheSameLines() {
        let asking = StallNotice.Stall(pane: "p12", kind: .needsInput, minutes: 240, reason: .permissionOrQuestion, key: "a")
        let closed = StallNotice.Stall(pane: nil, kind: .undelivered, minutes: 15, reason: .paneClosed, key: "b")
        XCTAssertEqual(StallNotice.listText([asking, closed], now: t0),
                       "cmds stall 2027-01-15T08:00:00Z 2\n\(StallNotice.line(asking))\n\(StallNotice.line(closed))\n")
        // No stall: still written, so a reader knows the file is fresh.
        XCTAssertEqual(StallNotice.listText([], now: t0), "cmds stall 2027-01-15T08:00:00Z 0\n")
    }

    func testListFileIsReplacedAndPrivate() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("stall-list-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = StallNotice.listURL(supportDirectory: dir)
        XCTAssertEqual(url.lastPathComponent, "stalls.txt")
        let stall = StallNotice.Stall(pane: "p1", kind: .undelivered, minutes: 20, reason: .typedInput, key: "k")
        try StallNotice.writeList([stall], now: t0, to: url)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8).split(separator: "\n").count, 2)
        try StallNotice.writeList([], now: t0 + 60, to: url)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "cmds stall 2027-01-15T08:01:00Z 0\n")
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }

    func testSettingsFileRoundTripAndLenientReading() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("stall-notice-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = StallNotice.url(supportDirectory: dir)
        XCTAssertEqual(StallNotice.loadSettings(from: url), StallNotice.Settings())
        try StallNotice.save(on, to: url)
        XCTAssertEqual(StallNotice.loadSettings(from: url), on)
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        try Data(#"{"enabled":true,"toTag":"","inputMinutes":0,"queueMinutes":"x"}"#.utf8).write(to: url)
        XCTAssertEqual(StallNotice.loadSettings(from: url), StallNotice.Settings(enabled: true))
        try Data("not json".utf8).write(to: url)
        XCTAssertEqual(StallNotice.loadSettings(from: url), StallNotice.Settings())
    }

    // MARK: Errors (#849)

    func testAnAgentStoppedOnAnErrorIsToldAsThatNotAsIdle() {
        let settings = StallNotice.Settings(enabled: true, toTag: "tg", errorMinutes: 3)
        let errors = [StallNotice.Erring(pane: "p2", seconds: 200, kind: .network),
                      StallNotice.Erring(pane: "p3", seconds: 60, kind: .api)]
        let idle = [StallNotice.Asking(pane: "p2", seconds: 900), StallNotice.Asking(pane: "p3", seconds: 900)]
        let stalls = StallNotice.stalls(asking: [], waiting: [], idle: idle, errors: errors, settings: settings, toPane: "p1")
        XCTAssertEqual(stalls.map(\.pane), ["p2"], "p3's error is too new to tell, and it is not idle either")
        XCTAssertEqual(stalls.first?.kind, .error)
        XCTAssertEqual(stalls.first?.reason, .networkError)
        XCTAssertEqual(StallNotice.line(stalls[0]), "cmds 詰まり通知: ペイン p2 / エラーで停止 / 3 分 / 理由 network-error")
    }

    func testErrorsOffAndNeverAboutThePaneThatIsTold() {
        let errors = [StallNotice.Erring(pane: "p1", seconds: 900, kind: .login), StallNotice.Erring(pane: "p2", seconds: 900, kind: .limit)]
        let off = StallNotice.Settings(enabled: true, toTag: "tg", errorMinutes: 0)
        XCTAssertTrue(StallNotice.stalls(asking: [], waiting: [], errors: errors, settings: off, toPane: "p1").isEmpty)
        let on = StallNotice.Settings(enabled: true, toTag: "tg")
        let stalls = StallNotice.stalls(asking: [], waiting: [], errors: errors, settings: on, toPane: "p1")
        XCTAssertEqual(stalls.map(\.reason), [.limit])
    }

    func testErrorMinutesDecodeLeniently() throws {
        let old = try JSONDecoder().decode(StallNotice.Settings.self, from: Data(#"{"enabled": true, "toTag": "t"}"#.utf8))
        XCTAssertEqual(old.errorMinutes, StallNotice.defaultErrorMinutes, "a file from before #849")
        let odd = try JSONDecoder().decode(StallNotice.Settings.self, from: Data(#"{"errorMinutes": -4}"#.utf8))
        XCTAssertEqual(odd.errorMinutes, StallNotice.defaultErrorMinutes)
    }

    func testAPaneInErrorIsToldOnceNotAlsoAsAskingOrUndelivered() {
        let settings = StallNotice.Settings(enabled: true, toTag: "tg")
        let errors = [StallNotice.Erring(pane: "p2", seconds: 60, kind: .limit)]
        let asking = [StallNotice.Asking(pane: "p2", seconds: 3600)]
        let waiting = [StallNotice.Waiting(pane: "p2", tag: "t2", seconds: 3600, hold: .choiceOnScreen)]
        XCTAssertTrue(StallNotice.stalls(asking: asking, waiting: waiting, errors: errors, settings: settings, toPane: "p1").isEmpty,
                      "the limit menu is a question too: not told as one while the error is new")
        let later = [StallNotice.Erring(pane: "p2", seconds: 600, kind: .api)]
        let stalls = StallNotice.stalls(asking: asking, waiting: waiting, errors: later, settings: settings, toPane: "p1")
        XCTAssertEqual(stalls.map(\.kind), [.error])
        XCTAssertEqual(stalls.first?.key, "p2:error", "a change of error kind is the same stall")
    }
}
