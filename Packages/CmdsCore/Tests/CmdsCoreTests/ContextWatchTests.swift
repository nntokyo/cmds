import XCTest
@testable import CmdsCore

final class ContextWatchTests: XCTestCase {
    func testThreshold() {
        XCTAssertEqual(ContextWatch.threshold(nil), 80)
        XCTAssertEqual(ContextWatch.threshold(0), 80)
        XCTAssertEqual(ContextWatch.threshold(70), 70)
        XCTAssertEqual(ContextWatch.threshold(10), 50)
        XCTAssertEqual(ContextWatch.threshold(120), 95)
    }

    func testIsHigh() {
        XCTAssertTrue(ContextWatch.isHigh(80, threshold: 80))
        XCTAssertFalse(ContextWatch.isHigh(79.9, threshold: 80))
        XCTAssertFalse(ContextWatch.isHigh(nil, threshold: 80))
    }

    func testHighWithHysteresis() {
        XCTAssertTrue(ContextWatch.isHigh(82, wasHigh: false, threshold: 80))
        XCTAssertFalse(ContextWatch.isHigh(75, wasHigh: false, threshold: 80))
        // A small drop keeps it high; below threshold − 10 (a compaction) it is no longer high.
        XCTAssertTrue(ContextWatch.isHigh(75, wasHigh: true, threshold: 80))
        XCTAssertTrue(ContextWatch.isHigh(70, wasHigh: true, threshold: 80))
        XCTAssertFalse(ContextWatch.isHigh(69.9, wasHigh: true, threshold: 80))
        // A missing figure (a new session) is never high: no old figure is carried over.
        XCTAssertFalse(ContextWatch.isHigh(nil, wasHigh: true, threshold: 80))
    }

    func testCompactCommandPerKind() {
        XCTAssertTrue(ContextWatch.compactCommand(kind: .claude)?.hasPrefix("/compact ") ?? false)
        XCTAssertEqual(ContextWatch.compactCommand(kind: .codex), "/compact")
        XCTAssertNil(ContextWatch.compactCommand(kind: .antigravity))
        XCTAssertNil(ContextWatch.compactCommand(kind: .agent))
        XCTAssertNil(ContextWatch.compactCommand(kind: .terminal))
    }

    func testContextStallIsToldOncePerCrossingWithoutPaneText() {
        let settings = StallNotice.Settings(enabled: true, toTag: "boss")
        let full = [StallNotice.Full(pane: "p12", percent: 83.4), StallNotice.Full(pane: "p1", percent: 90)]
        let stalls = StallNotice.stalls(asking: [], waiting: [], full: full, settings: settings, toPane: "p1")
        XCTAssertEqual(stalls.map(\.pane), ["p12"], "the pane that is told is never reported")
        XCTAssertEqual(stalls.first?.kind, .context)
        XCTAssertEqual(StallNotice.line(stalls[0]), "cmds 詰まり通知: ペイン p12 / コンテキスト 83% / 理由 context-high")
        var state = StallNotice.State()
        let now = Date()
        XCTAssertEqual(StallNotice.due(stalls, state: &state, now: now).count, 1)
        for stall in stalls { state.sent(stall, at: now) }
        XCTAssertEqual(StallNotice.due(stalls, state: &state, now: now.addingTimeInterval(3 * 3600)).count, 0)
        // Over (compacted), then crossed again: told again.
        XCTAssertEqual(StallNotice.due([], state: &state, now: now.addingTimeInterval(4 * 3600)).count, 0)
        XCTAssertEqual(StallNotice.due(stalls, state: &state, now: now.addingTimeInterval(5 * 3600)).count, 1)
    }

    func testContextNoticeOffAndOldSettings() throws {
        var settings = StallNotice.Settings(enabled: true, toTag: "boss")
        settings.contextNotice = false
        XCTAssertTrue(StallNotice.stalls(asking: [], waiting: [], full: [.init(pane: "p2", percent: 99)],
                                         settings: settings, toPane: nil).isEmpty)
        let old = try JSONDecoder().decode(StallNotice.Settings.self, from: Data(#"{"enabled":true,"toTag":"x"}"#.utf8))
        XCTAssertTrue(old.contextNotice, "saved settings from before #865 tell context use")
    }

    func testMemberCodableKeepsContextHigh() throws {
        let member = TeamMember(pane: "p1", workspace: "w", workspaceTitle: "W", kind: .codex, state: .idle,
                                since: Date(timeIntervalSince1970: 0), contextPercent: 85, contextHigh: true)
        let back = try JSONDecoder().decode(TeamMember.self, from: JSONEncoder().encode(member))
        XCTAssertEqual(back.contextHigh, true)
    }

    func testContextLinesComeFirst() {
        let settings = StallNotice.Settings(enabled: true, toTag: "boss")
        let stalls = StallNotice.stalls(asking: [.init(pane: "p3", seconds: 5 * 3600)], waiting: [],
                                        full: [.init(pane: "p4", percent: 81)], settings: settings, toPane: nil)
        XCTAssertEqual(stalls.map(\.kind), [.context, .needsInput])
    }

    // MARK: Automatic compaction (part 2)

    private typealias W = ContextWatch
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func idlePane(_ kind: MemberKind = .claude) -> W.Pane {
        W.Pane(kind: kind, idleFor: 600, queued: 0, sinceTyping: nil, local: true, isNoticePane: false)
    }

    func testCrossingNeedsTheOwnAgentsFigure() {
        var c = W.Crossing()
        W.advance(&c, percent: 90, threshold: 80, sessionID: "s1", own: false)
        XCTAssertEqual(c.state, .armed)
        W.advance(&c, percent: nil, threshold: 80, sessionID: "s1", own: true)
        XCTAssertEqual(c.state, .armed)
        W.advance(&c, percent: 85, threshold: 80, sessionID: "s1", own: true)
        XCTAssertEqual(c.state, .high)
        // Small drops keep it; below the threshold minus 10 arms it again.
        W.advance(&c, percent: 72, threshold: 80, sessionID: "s1", own: false)
        XCTAssertEqual(c.state, .high)
        W.advance(&c, percent: 69, threshold: 80, sessionID: "s1", own: false)
        XCTAssertEqual(c.state, .armed)
    }

    func testANewSessionStartsArmedButKeepsTheTwoHourCap() {
        var c = W.Crossing()
        W.advance(&c, percent: 85, threshold: 80, sessionID: "s1", own: true)
        W.attempted(&c, at: now)
        W.delivered(&c, at: now)
        W.advance(&c, percent: 90, threshold: 80, sessionID: "s2", own: false)
        XCTAssertEqual(c.state, .armed)
        XCTAssertEqual(c.lastCompactAt, now)
        XCTAssertEqual(c.attempts, 1)  // kept (#1209): two sessions in turns prove nothing
    }

    func testCompactsOnlyAQuietLocalMemberThatCanBeCompacted() {
        var c = W.Crossing()
        W.advance(&c, percent: 85, threshold: 80, sessionID: "s1", own: true)
        XCTAssertTrue(W.shouldCompact(c, pane: idlePane(), now: now))
        XCTAssertTrue(W.shouldCompact(c, pane: idlePane(.codex), now: now))
        XCTAssertFalse(W.shouldCompact(c, pane: idlePane(.antigravity), now: now))
        var p = idlePane()
        p.idleFor = nil  // working or asking
        XCTAssertFalse(W.shouldCompact(c, pane: p, now: now))
        p = idlePane(); p.idleFor = 200
        XCTAssertFalse(W.shouldCompact(c, pane: p, now: now))
        p = idlePane(); p.queued = 1
        XCTAssertFalse(W.shouldCompact(c, pane: p, now: now))
        p = idlePane(); p.sinceTyping = 60
        XCTAssertFalse(W.shouldCompact(c, pane: p, now: now))
        p = idlePane(); p.local = false
        XCTAssertFalse(W.shouldCompact(c, pane: p, now: now))
        p = idlePane(); p.isNoticePane = true
        XCTAssertFalse(W.shouldCompact(c, pane: p, now: now))
        XCTAssertFalse(W.shouldCompact(W.Crossing(), pane: idlePane(), now: now))
    }

    func testAttemptsAreSpacedAndCapped() {
        var c = W.Crossing()
        W.advance(&c, percent: 85, threshold: 80, sessionID: "s1", own: true)
        for n in 0..<W.maxAttempts {
            let at = now.addingTimeInterval(Double(n) * W.attemptGap)
            XCTAssertTrue(W.shouldCompact(c, pane: idlePane(), now: at), "attempt \(n)")
            W.attempted(&c, at: at)
            XCTAssertFalse(W.shouldCompact(c, pane: idlePane(), now: at.addingTimeInterval(60)))
        }
        XCTAssertFalse(W.shouldCompact(c, pane: idlePane(), now: now.addingTimeInterval(10 * W.attemptGap)))
    }

    func testOneAutomaticCompactionPerTwoHours() {
        var c = W.Crossing()
        W.advance(&c, percent: 85, threshold: 80, sessionID: "s1", own: true)
        W.attempted(&c, at: now)
        W.delivered(&c, at: now)
        XCTAssertEqual(c.state, .compacting)
        W.compacted(&c)
        XCTAssertEqual(c.state, .armed)
        W.advance(&c, percent: 88, threshold: 80, sessionID: "s1", own: true)
        XCTAssertFalse(W.shouldCompact(c, pane: idlePane(), now: now.addingTimeInterval(3600)))
        XCTAssertTrue(W.shouldCompact(c, pane: idlePane(), now: now.addingTimeInterval(W.compactGap)))
    }

    func testCompactedLineAndCompactItemsAreNotUndelivered() {
        XCTAssertEqual(StallNotice.compactedLine(pane: "p12"),
                       "cmds 詰まり通知: ペイン p12 / コンテキストを圧縮しました / 理由 compacted（作業の要点を伝え直してください）")
        let settings = StallNotice.Settings(enabled: true, toTag: "boss")
        let held = StallNotice.Waiting(pane: "p3", tag: "t3", seconds: 3600, hold: nil, from: ContextWatch.queueSource)
        XCTAssertTrue(StallNotice.stalls(asking: [], waiting: [held], settings: settings, toPane: nil).isEmpty)
        var other = held
        other.from = nil
        XCTAssertFalse(StallNotice.stalls(asking: [], waiting: [other], settings: settings, toPane: nil).isEmpty)
    }
}
