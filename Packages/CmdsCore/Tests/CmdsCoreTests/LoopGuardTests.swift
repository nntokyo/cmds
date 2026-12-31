import XCTest
@testable import CmdsCore

/// What repeats by itself ends (#1209; docs/internals/architecture.md "Loops, repeats and limits"): each test plays the
/// endless case and fails when the count has no bound.
final class LoopGuardTests: XCTestCase {
    private func at(_ seconds: Double) -> Date { Date(timeIntervalSince1970: seconds) }

    /// The reloads in a day of a server that writes files `delays` after each reload. Each write cancels a reload that
    /// waits, as the app does. `person`: somebody uses the Mac all the time.
    private func reloads(delays: [Double], person: Bool = false) -> Int {
        var held = ReloadGuard(), writes = [0.0], pending: Double?, count = 0
        while true {
            writes.sort()
            guard let next = [writes.first, pending].compactMap({ $0 }).min(), next < 24 * 3600 else { return count }
            var loaded = false
            if next == writes.first {
                writes.removeFirst()
                pending = nil
                switch held.changed(at: at(next), personAt: person ? at(next) : nil) {
                case .reload: loaded = true
                case .later(let wait): pending = next + wait
                case .drop: break
                }
            } else {
                pending = nil
                held.catchUp(at: at(next))
                loaded = true
            }
            guard loaded else { continue }
            count += 1
            writes += delays.map { next + $0 + BrowserWatch.debounce }
        }
    }

    func testReloadsThatSetThemselvesOffEnd() {
        // A little more than the limit: the catching up.
        XCTAssertEqual(reloads(delays: [0.1]), ReloadGuard.maxInARow + ReloadGuard.maxCatchUps)
        XCTAssertEqual(reloads(delays: [1.5]), ReloadGuard.maxInARow + ReloadGuard.maxCatchUps)
        for delays in [[3.0], [9], [19], [25], [60], [600], [3, 15], [0.1, 5], [1, 30]] {
            XCTAssertLessThanOrEqual(reloads(delays: delays), ReloadGuard.maxUnattended + ReloadGuard.maxCatchUps, "\(delays)")
        }
        // Somebody at the Mac: the rate holds.
        let windows = Int(24 * 3600 / ReloadGuard.window)
        for delays in [[3.0], [3, 15]] {
            XCTAssertLessThanOrEqual(reloads(delays: delays, person: true), windows * (ReloadGuard.maxPerWindow + 1), "\(delays)")
        }
    }

    func testAHeldPageReloadsForTheNextEdit() {
        var held = ReloadGuard()
        for i in 0..<ReloadGuard.maxInARow { XCTAssertEqual(held.changed(at: at(Double(i) * 0.4)), .reload) }
        XCTAssertEqual(held.changed(at: at(2)), .later(ReloadGuard.quietTime))
        XCTAssertTrue(held.isHeld)
        held.catchUp(at: at(12))
        // The second half of a build, then the reload's own.
        XCTAssertEqual(held.changed(at: at(13.5)), .later(ReloadGuard.quietTime))
        held.catchUp(at: at(23.5))
        XCTAssertEqual(held.changed(at: at(24)), .drop)
        XCTAssertTrue(held.isHeld)
        XCTAssertEqual(held.changed(at: at(60)), .reload)
        XCTAssertFalse(held.isHeld)
    }

    func testTheEndOfALongBuildIsShown() {
        // A reload every 2 s and a bit (the debounce's ceiling), up to the rate; then one after the last write.
        var held = ReloadGuard()
        for i in 0..<ReloadGuard.maxPerWindow { XCTAssertEqual(held.changed(at: at(Double(i) * 2.1)), .reload, "\(i)") }
        for second in 64...90 { XCTAssertEqual(held.changed(at: at(Double(second))), .later(ReloadGuard.quietTime)) }
        held.catchUp(at: at(100))
        // An edit after that is shown when the rate has room (the first reload was at 0).
        XCTAssertEqual(held.changed(at: at(120)), .later(ReloadGuard.window - 120))
        XCTAssertEqual(held.changed(at: at(ReloadGuard.window + 10)), .reload)
        XCTAssertFalse(held.isHeld)
    }

    func testEditsOfAPersonAlwaysReload() {
        var held = ReloadGuard()
        for i in 0..<1000 {
            let now = Double(i) * 25
            XCTAssertEqual(held.changed(at: at(now), personAt: at(now - 1)), .reload, "\(i)")
        }
    }

    /// The loads of the other frames when the URL changes in `frames`, one after another, again and again.
    private func follows(_ frames: [Int], every seconds: Double) -> Int {
        var bounce = FrameBounce()
        return (0..<1000).filter { bounce.follows(frames[$0 % frames.count], at: at(Double($0) * seconds)) }.count
    }

    func testFramesThatRedirectEachOtherStop() {
        XCTAssertEqual(follows([0, 1], every: 2), FrameBounce.maxInARow)
        // Slowly, and with two changes in each frame (a redirect to a redirect).
        XCTAssertEqual(follows([0, 1], every: 3600), FrameBounce.maxInARow)
        XCTAssertEqual(follows([0, 0, 1, 1], every: 1), 2 * FrameBounce.maxInARow)
    }

    func testAPersonBrowsingIsAlwaysFollowed() {
        var bounce = FrameBounce()
        // A link in the second frame, Back in the first, over and over.
        for i in 0..<100 { XCTAssertTrue(bounce.follows(i % 2, at: at(Double(i) * 5), personAt: at(Double(i) * 5 - 1)), "\(i)") }
        // Held, then a click: again.
        for i in 0..<10 { _ = bounce.follows(i % 2, at: at(1000 + Double(i))) }
        XCTAssertTrue(bounce.isHeld)
        XCTAssertTrue(bounce.follows(1, at: at(1020), personAt: at(1019)))
        XCTAssertFalse(bounce.isHeld)
        // One frame alone, without a person: a page that goes on by itself, not for ever.
        XCTAssertEqual(follows([1], every: 1), FrameBounce.maxAlone - 1)
    }

    func testAPageThatCrashesIsNotReloadedForEver() {
        // Each crash comes `gap` after the reload; one that is not reloaded has no process to end again.
        for (gap, expected) in [(1.0, 1), (60, 1), (61, 3), (600, 3), (3000, 3)] {
            var crashes = CrashReloads()
            let count = (0..<1000).prefix { crashes.reloads(at: at(Double($0) * gap)) }.count
            XCTAssertEqual(count, expected, "\(gap)")
        }
        // Once in a while on a page that runs well otherwise.
        var crashes = CrashReloads()
        for i in 0..<10 { XCTAssertTrue(crashes.reloads(at: at(Double(i) * CrashReloads.healthy))) }
    }

    /// The text is taller at the width without a scroll bar than beside one, so the bar comes and goes.
    func testAChatTableAndTheScrollBarEnd() {
        for bar in [15.0, 16, 17] {
            for width in stride(from: 100.0, to: 1000, by: 7) {
                var drawn = width, shown = false, redraws = 0
                for _ in 0..<1000 {
                    let overflows = drawn >= width  // lined up: the taller form
                    if overflows != shown { shown = overflows }
                    let now = shown ? width - bar : width
                    if ChatTableWidth.redraws(drawn: drawn, width: now) {
                        drawn = now
                        redraws += 1
                    }
                }
                XCTAssertLessThanOrEqual(redraws, 1)
            }
        }
        XCTAssertTrue(ChatTableWidth.redraws(drawn: 0, width: 5))
        XCTAssertTrue(ChatTableWidth.redraws(drawn: 500, width: 499))
        XCTAssertTrue(ChatTableWidth.redraws(drawn: 500, width: 524))
    }

    /// cmds quits right after Return, each time: typed once.
    func testAQueuedLineIsTypedOnceHoweverOftenCmdsQuits() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("loop-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        var queue = PaneQueue(), typed = 0
        try queue.add(text: "go on", paneTag: "t1", now: at(0))
        try queue.add(text: "then this", paneTag: "t1", now: at(0))
        try queue.save(to: url)
        for start in 1...10 {
            guard case .loaded(var loaded) = PaneQueue.load(from: url) else { return XCTFail("not loaded") }
            _ = loaded.endEntered(now: at(Double(start)))
            if let head = loaded.head(of: "t1") {
                loaded.entered(id: head.id, at: at(Double(start)))
                typed += 1
            }
            try loaded.save(to: url)
        }
        XCTAssertEqual(typed, 2)
    }

    func testAnAgentWhoseWorkRestartsCmdsIsNotToldForEver() {
        // Each restart: the count comes from the saved session. Told, the agent works, ends its turn (or not) and is cut
        // off `after` that time.
        func told(restarts: Int, endsTurn: Bool, after: Double) -> Int {
            var saved = 0, told = 0
            for i in 0..<restarts {
                let start = Double(i) * 100_000
                var notes = RestartNotes(inARow: saved)
                // Resumed: working and idle before it is told says nothing.
                XCTAssertFalse(notes.saw(busy: true, idle: false, at: at(start)))
                XCTAssertFalse(notes.saw(busy: false, idle: true, at: at(start)))
                if notes.tell(at: at(start)) { told += 1 }
                _ = notes.saw(busy: true, idle: false, at: at(start + 1))
                if endsTurn { _ = notes.saw(busy: false, idle: true, at: at(start + after)) }
                saved = notes.inARow
            }
            return told
        }
        XCTAssertEqual(told(restarts: 100, endsTurn: false, after: 9000), RestartNotes.maxInARow)
        // A job in the background restarts cmds after the turn.
        XCTAssertEqual(told(restarts: 100, endsTurn: true, after: 600), RestartNotes.maxInARow)
        // Updates of cmds now and then while it works on something else: told each time.
        XCTAssertEqual(told(restarts: 100, endsTurn: true, after: 9000), 100)
    }

    func testAnAccountSwitchDoesNotWaitForEver() {
        var seconds = 0.0
        while ClaudeAccountSwitchTiming.quitStep(attempts: 1, sinceLast: seconds, agentInForeground: false) == .wait, seconds < 86_400 {
            seconds += 1
        }
        XCTAssertEqual(seconds, ClaudeAccountSwitchTiming.elsewhereLimit)
    }

    /// The compactions of a week; `figure`: what the agent reports so many minutes after the start.
    /// `session`, `own`: who reports it.
    private func compactions(session: (Int) -> String = { _ in "s" }, own: (Int) -> Bool = { _ in true },
                             _ figure: (Int) -> Double) -> Int {
        var crossing = ContextWatch.Crossing(), typed = 0
        let pane = ContextWatch.Pane(kind: .claude, idleFor: 3600, queued: 0, sinceTyping: nil, local: true, isNoticePane: false)
        for minute in 0..<(7 * 24 * 60) {
            let now = at(Double(minute) * 60)
            ContextWatch.advance(&crossing, percent: figure(minute), threshold: 80, sessionID: session(minute), own: own(minute))
            guard ContextWatch.shouldCompact(crossing, pane: pane, now: now) else { continue }
            ContextWatch.attempted(&crossing, at: now)
            ContextWatch.delivered(&crossing, at: now)
            ContextWatch.compacted(&crossing)
            typed += 1
        }
        return typed
    }

    func testCompactionsThatDoNotHelpEnd() {
        XCTAssertEqual(compactions { _ in 88 }, ContextWatch.maxAttempts)
        // A little lower now and then, not below the threshold less the hysteresis.
        XCTAssertEqual(compactions { $0 % 240 < 120 ? 88 : 74 }, ContextWatch.maxAttempts)
        // Two sessions in turns; low figures that are not the pane's own agent's.
        XCTAssertEqual(compactions(session: { "s\($0 % 2)" }) { _ in 88 }, ContextWatch.maxAttempts)
        XCTAssertEqual(compactions(own: { $0 % 30 != 0 }) { $0 % 30 == 0 ? 20 : 88 }, ContextWatch.maxAttempts)
        // Ones that help: again at the next crossing.
        XCTAssertEqual(compactions { $0 % 1440 < 60 ? 88 : 20 }, 7)
    }

    /// An outage of a week in which the error is gone for a minute in every five.
    func testCarryOnLinesInALongOutageEnd() {
        var track = Recovery.Track(), typed = 0
        let pane = Recovery.Pane(kind: .claude, local: true, queued: 0, sinceTyping: nil)
        func run(_ minutes: Range<Int>, typedAt: Date? = nil) {
            for minute in minutes {
                let now = at(Double(minute) * 60)
                Recovery.observe(&track, error: minute % 5 == 4 ? nil : .api, typedAt: typedAt, now: now)
                if Recovery.shouldAnswer(track, pane: pane, now: now) {
                    Recovery.answered(&track, at: now)
                    typed += 1
                }
            }
        }
        run(0..<(7 * 24 * 60))
        XCTAssertEqual(typed, Recovery.maxInARow)
        // A person typed since: again.
        run(20_000..<20_600, typedAt: at(19_999 * 60))
        XCTAssertEqual(typed, 2 * Recovery.maxInARow)
        // Half an hour without an error: again.
        for minute in 30_000...30_030 { Recovery.observe(&track, error: nil, now: at(Double(minute) * 60)) }
        XCTAssertEqual(track.inARow, 0)
        // Half an hour without the input box (scrolled back) says nothing.
        track.inARow = 3
        for minute in 40_000...40_100 { Recovery.observe(&track, error: nil, readable: false, now: at(Double(minute) * 60)) }
        XCTAssertEqual(track.inARow, 3)
        // Nor does a limit shown instead.
        for minute in 41_000...41_100 { Recovery.observe(&track, error: .limit, now: at(Double(minute) * 60)) }
        XCTAssertEqual(track.inARow, 3)
    }

    /// The setting turned off and on more than an hour after the last line: typing still starts the count again.
    func testTypingCountsAfterTheSettingWasOff() {
        let track = Recovery.Track(inARow: Recovery.maxInARow, lastSentAt: at(0))
        var typed = track, idle = track
        Recovery.observe(&typed, error: .api, typedAt: at(7000), now: at(7200))
        Recovery.observe(&idle, error: .api, typedAt: at(-60), now: at(7200))
        XCTAssertEqual(typed.inARow, 0)
        XCTAssertEqual(idle.inARow, Recovery.maxInARow)
    }

    /// A shell that ends under its agent every two minutes for a day: the agent is resumed three times.
    func testAShellCutOffAgainAndAgainIsNotResumedForEver() {
        var count = ShellRestartCount(), resumed = 0
        for minute in stride(from: 0.0, to: 24 * 60, by: 2) where count.resumes(at: at(minute * 60)) { resumed += 1 }
        XCTAssertEqual(resumed, ShellRestartCount.maxInARow)
        // An hour without it: the next one is resumed again.
        XCTAssertTrue(count.resumes(at: at(26 * 3600)))
        for _ in 0..<5 { _ = count.resumes(at: at(26 * 3600 + 120)) }
        count.resumedByPerson()
        XCTAssertTrue(count.resumes(at: at(26 * 3600 + 240)))
    }

    /// The limits recorded in three days, looked at every minute as the app does. `screen`: what it shows at a time;
    /// `worked`: when the agent worked.
    private func limits(worked: [Double] = [0], screen: (Double) -> [String]) -> [Double] {
        var seen = SeenLimitLines(), found: [Double] = []
        for seconds in stride(from: 0.0, to: 3 * 24 * 3600, by: 60) {
            let now = at(seconds), text = (screen(seconds) + ["> "]).joined(separator: "\n")
            seen.look(at: now, counts: ClaudeLimitDetector.hitCounts(screen: text))
            guard let hit = ClaudeLimitDetector.detect(screen: text, now: now, timeZone: TimeZone(identifier: "UTC")!) else { continue }
            let key = SeenLimitLines.Key(.screen, account: "work", line: hit.line)
            guard seen.isNew(key, at: now, workedSince: { date in worked.contains { $0 <= seconds && at($0) > date } }) else { continue }
            let limit = hit.limit(now: now)
            found.append(limit.resetsAt.timeIntervalSince1970 / 3600)
            seen.insert(key, until: max(limit.resetsAt, now.addingTimeInterval(ClaudeLimitDetector.sessionWindow)))
        }
        return found
    }

    /// "resets 3am" is the next 3 am whenever it is read: a line left on an idle pane's screen was a new limit each day.
    func testAnOldLimitLineOnScreenIsNoNewLimit() {
        let line = "You've hit your limit · resets 3am (UTC)", hour = 3600.0
        XCTAssertEqual(limits { _ in [line] }, [3])
        // The agent works on with the line still in view.
        XCTAssertEqual(limits(worked: [0, 30 * hour, 31 * hour]) { _ in [line] }, [3])
        // It worked and the line left the screen; hours later a person scrolls back to it.
        XCTAssertEqual(limits(worked: [0, 30 * hour]) { $0 < 30 * hour || $0 > 40 * hour ? [line] : ["done"] }, [3])
    }

    /// The first prompt after a night is refused at once in the same words: a real limit, with the old line in view or not.
    func testTheSameLimitLineAgainIsANewLimit() {
        let line = "You've hit your limit · resets 3am (UTC)", again = 48.0 * 3600 + 60
        XCTAssertEqual(limits(worked: [0, again - 1]) { $0 < again ? [line] : [line, "> go on", line] }, [3, 51])
        XCTAssertEqual(limits(worked: [0, again - 1]) { $0 < 3600 || $0 >= again ? [line] : ["done"] }, [3, 51])
    }

    func testSeenLimitLinesOfTheStatusLineAndTheirNumber() {
        let status = SeenLimitLines.Key(.statusLine, account: "work", line: "100")
        var seen = SeenLimitLines()
        seen.insert(status, until: at(100))
        XCTAssertFalse(seen.isNew(status, at: at(99), workedSince: { _ in true }))
        XCTAssertTrue(seen.isNew(status, at: at(100), workedSince: { _ in false }), "over with its reset")
        for number in 0...SeenLimitLines.maxLines {
            seen.insert(.init(.screen, account: "work", line: "\(number)"), until: at(Double(number)))
        }
        XCTAssertEqual(seen.screenLines(account: "work").count, SeenLimitLines.maxLines)
        XCTAssertFalse(seen.screenLines(account: "work").contains("0"))
        XCTAssertEqual(seen.screenLines(account: nil), [])
    }

    /// `claude` started again under the same account: a limit that reads like one that is over is not taken for the old line (#1434).
    func testOldLimitLinesOfTheSameAccountAreNotCarried() {
        var seen = SeenLimitLines()
        let key = SeenLimitLines.Key(.screen, account: "work", line: "resets 3pm")
        seen.insert(key, until: at(100))
        XCTAssertEqual(seen.carried(from: "work", sameAccount: true, onScreen: []), [])
        XCTAssertEqual(seen.carried(from: "work", sameAccount: true, onScreen: ["resets 3pm"]), ["resets 3pm"], "still there: the old one")
        XCTAssertEqual(seen.carried(from: "work", sameAccount: false, onScreen: ["b"]), ["b", "resets 3pm"], "another account: it can be painted again")
        seen.look(at: at(200), counts: [:])
        seen.look(at: at(203), counts: ["resets 3pm": 1])
        XCTAssertTrue(seen.isNew(key, at: at(203), workedSince: { _ in true }), "not carried, it counts")
    }

    /// A resumed session's line is about the account's limit also when the status line recorded that limit.
    func testALimitLineShowsTheLimitItIsAbout() {
        let utc = TimeZone(identifier: "UTC")!
        func hit(_ line: String) -> ClaudeLimitHit? { ClaudeLimitDetector.detect(screen: line, now: at(0), timeZone: utc) }
        let now = hit("You've hit your limit · resets 3am (UTC)"), old = hit("You've hit your limit · resets 9pm (UTC)")
        let status = ClaudeAccountLimit(kind: .usageLimit, resetsAt: at(3 * 3600 + 20), message: "status line: 5h at 100%")
        XCTAssertEqual(now?.shows(status), true)
        XCTAssertEqual(old?.shows(status), false)
        XCTAssertEqual(old?.shows(old!.limit(now: at(0))), true)
        let guess = ClaudeAccountLimit(kind: .usageLimit, resetsAt: at(3 * 3600), estimated: true, message: "Usage limit reached")
        XCTAssertEqual(now?.shows(guess), false, "a guessed time is no proof")
    }

    func testADeviceThatCannotBeShutDownIsLeftAlone() {
        var failures = FailedShutdowns()
        var tries = 0
        for _ in 0..<1000 where failures.triesAgain("a") {
            tries += 1
            failures.failed("a")
        }
        XCTAssertEqual(tries, FailedShutdowns.maxInARow)
        XCTAssertTrue(failures.triesAgain("b"), "counted for each device")
        failures.used("a")
        XCTAssertTrue(failures.triesAgain("a"))
    }

    func testAPageThatOpensItselfStops() {
        var windows = PageWindowGuard()
        // Each window that opens loads the page, which asks for the next.
        var opened = 0, told = 0
        for _ in 0..<1000 {
            switch windows.opens() {
            case .open: opened += 1
            case .refuse(let first): told += first ? 1 : 0
            }
        }
        XCTAssertEqual(opened, PageWindowGuard.maxInARow)
        XCTAssertEqual(told, 1)
        // A click in it: the count starts again, and so does the notice.
        windows.acted()
        for _ in 0..<PageWindowGuard.maxInARow { XCTAssertEqual(windows.opens(), .open) }
        XCTAssertEqual(windows.opens(), .refuse(first: true))
        XCTAssertEqual(windows.opens(), .refuse(first: false))
    }

    func testAMicrophoneThatKeepsStoppingIsNotRestartedForEver() {
        func restarts(every seconds: Double) -> Int {
            var guardian = AssistantListening.Restarts()
            return (0..<1000).prefix { guardian.allow(at: at(Double($0) * seconds)) }.count
        }
        XCTAssertEqual(restarts(every: 1), AssistantListening.restartLimit)
        XCTAssertEqual(restarts(every: 3), AssistantListening.maxRestartsInARow)
        XCTAssertEqual(restarts(every: 59), AssistantListening.maxRestartsInARow)
        XCTAssertEqual(restarts(every: 60), 1000, "it ran for a minute each time")
    }

    func testAListThatNeverEndsStops() throws {
        func pages(_ page: (Int) -> S3ListPage) -> Int {
            var pages = S3Pages(), asked = 0
            while asked < 5000, (try? pages.next(after: page(asked))) != nil { asked += 1 }
            return asked
        }
        func page(_ token: String?, empty: Bool = false) -> S3ListPage {
            var page = S3ListPage()
            page.isTruncated = token != nil
            page.nextContinuationToken = token
            if !empty { page.prefixes = ["a/"] }
            return page
        }
        XCTAssertEqual(pages { _ in page("same") }, 1)
        XCTAssertEqual(pages { page("\($0 % 2)") }, 2, "two tokens in turn")
        XCTAssertEqual(pages { page("\($0)", empty: true) }, S3Pages.maxEmptyInARow - 1)
        XCTAssertEqual(pages { $0 < 2000 ? page("\($0)") : page(nil) }, 2000, "a long list is read to its end")
        var last = S3Pages()
        XCTAssertNil(try last.next(after: page(nil)))
    }
}
