import XCTest
@testable import CmdsCore

final class AgentTurnLogTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let context = AgentTurnTracker.Context(workspace: "web", pane: "claude", account: "work")

    private func usage(cost: Double?, session: String = "s1", ageMs: Int? = nil, model: String = "Opus") -> AgentUsage {
        var usage = AgentUsage(agent: .claude, model: model, sessionID: session, costUSD: cost)
        usage.sessionDurationMs = ageMs
        return usage
    }

    func testTurnCostIsTheGrowthSinceThePrompt() {
        var tracker = AgentTurnTracker()
        XCTAssertNil(tracker.begin(paneID: "p", at: t0, usage: usage(cost: 1.0), agent: .claude, context: context))
        XCTAssertNil(tracker.report(paneID: "p", usage: usage(cost: 1.2), at: t0 + 5))
        tracker.finish(paneID: "p", at: t0 + 10)
        // The status line reports the last figure after Stop: it still counts.
        XCTAssertNil(tracker.report(paneID: "p", usage: usage(cost: 1.25), at: t0 + 12))
        let turn = tracker.begin(paneID: "p", at: t0 + 30, usage: usage(cost: 1.25), agent: .claude, context: context)
        XCTAssertEqual(turn?.costUSD ?? -1, 0.25, accuracy: 1e-9)
        XCTAssertEqual(turn?.startedAt, t0)
        XCTAssertEqual(turn?.endedAt, t0 + 10)
        XCTAssertEqual(turn?.workspace, "web")
        XCTAssertEqual(turn?.account, "work")
        XCTAssertEqual(turn?.model, "Opus")
    }

    func testTheLogIsWrittenAtMostEveryFiveMinutes() {
        var spacing = AgentTurnLogSpacing()
        XCTAssertTrue(spacing.take(at: t0))
        XCTAssertFalse(spacing.take(at: t0 + 1))
        XCTAssertFalse(spacing.take(at: t0 + 299))
        XCTAssertTrue(spacing.take(at: t0 + 300))
        XCTAssertFalse(spacing.take(at: t0 + 301), "counted from the last write, not from the first")
        // Quitting and clearing write at once, and count as a write.
        XCTAssertTrue(spacing.take(at: t0 + 302, force: true))
        XCTAssertFalse(spacing.take(at: t0 + 600))
        XCTAssertTrue(spacing.take(at: t0 + 602))
        // The clock was set back: no long wait.
        XCTAssertTrue(spacing.take(at: t0 - 3600))
        XCTAssertFalse(spacing.take(at: t0 - 3599))
    }

    func testFinishedTurnIsLoggedAfterItSettles() {
        var tracker = AgentTurnTracker()
        _ = tracker.begin(paneID: "p", at: t0, usage: usage(cost: 2), agent: .claude, context: context)
        _ = tracker.report(paneID: "p", usage: usage(cost: 2.5), at: t0 + 3)
        tracker.finish(paneID: "p", at: t0 + 4)
        XCTAssertTrue(tracker.settled(at: t0 + 30).isEmpty)
        let done = tracker.settled(at: t0 + 4 + AgentTurnTracker.settle + 1)
        XCTAssertEqual(done.count, 1)
        XCTAssertEqual(done.first?.costUSD ?? -1, 0.5, accuracy: 1e-9)
        XCTAssertTrue(tracker.openPaneIDs.isEmpty)
    }

    func testNewSessionWithoutUsageCountsFromZero() {
        var tracker = AgentTurnTracker()
        _ = tracker.begin(paneID: "p", at: t0, usage: nil, agent: .claude, context: context)
        _ = tracker.report(paneID: "p", usage: usage(cost: 0.3, ageMs: 8_000), at: t0 + 6)
        XCTAssertEqual(tracker.close(paneID: "p", at: t0 + 7)?.costUSD ?? -1, 0.3, accuracy: 1e-9)
    }

    func testOlderSessionWithoutUsageCountsFromFirstReport() {
        // cmds started while the session already had a total: its earlier turns are not this turn's.
        var tracker = AgentTurnTracker()
        _ = tracker.begin(paneID: "p", at: t0, usage: nil, agent: .claude, context: context)
        _ = tracker.report(paneID: "p", usage: usage(cost: 5.0, ageMs: 3_600_000), at: t0 + 6)
        _ = tracker.report(paneID: "p", usage: usage(cost: 5.4, ageMs: 3_610_000), at: t0 + 16)
        XCTAssertEqual(tracker.close(paneID: "p", at: t0 + 20)?.costUSD ?? -1, 0.4, accuracy: 1e-9)
    }

    func testAnotherSessionEndsTheTurn() {
        var tracker = AgentTurnTracker()
        _ = tracker.begin(paneID: "p", at: t0, usage: usage(cost: 1), agent: .claude, context: context)
        _ = tracker.report(paneID: "p", usage: usage(cost: 1.1), at: t0 + 2)
        let turn = tracker.report(paneID: "p", usage: usage(cost: 0.01, session: "s2"), at: t0 + 3)
        XCTAssertEqual(turn?.costUSD ?? -1, 0.1, accuracy: 1e-9)
        XCTAssertTrue(tracker.openPaneIDs.isEmpty)
    }

    func testNoCostReportedLeavesCostUnknown() {
        var tracker = AgentTurnTracker()
        _ = tracker.begin(paneID: "p", at: t0, usage: nil, agent: .codex, context: context)
        let turn = tracker.close(paneID: "p", at: t0 + 5)
        XCTAssertEqual(turn?.agent, .codex)
        XCTAssertNil(turn?.costUSD)
        XCTAssertNil(AgentTurnLog.totalCost([turn!]))
    }

    func testPromptToANewSessionIsNotEndedByItsFirstReport() {
        // After /clear the pane still holds the old session's figures; the new session's first report belongs to
        // the turn, counted from 0.
        var tracker = AgentTurnTracker()
        _ = tracker.begin(paneID: "p", at: t0, usage: usage(cost: 5.0, session: "old"), agent: .claude, context: context)
        var first = usage(cost: 0.2, session: "new")
        first.apiDurationMs = 4_000
        XCTAssertNil(tracker.report(paneID: "p", usage: first, at: t0 + 6))
        XCTAssertNil(tracker.report(paneID: "p", usage: usage(cost: 0.35, session: "new"), at: t0 + 9))
        let turn = tracker.close(paneID: "p", at: t0 + 10)
        XCTAssertEqual(turn?.costUSD ?? -1, 0.35, accuracy: 1e-9)
        XCTAssertEqual(turn?.sessionID, "new")
    }

    func testTurnWithoutReportsHasNoCost() {
        var tracker = AgentTurnTracker()
        _ = tracker.begin(paneID: "p", at: t0, usage: usage(cost: 3.0), agent: .claude, context: context)
        tracker.finish(paneID: "p", at: t0 + 5)
        XCTAssertNil(tracker.close(paneID: "p", at: t0 + 6)?.costUSD)
    }

    func testNewSessionIdleBeforeItsFirstPromptCountsFromZero() {
        // The session sat 20 s at its first prompt: its age is longer than the turn, its API time is not.
        var tracker = AgentTurnTracker()
        _ = tracker.begin(paneID: "p", at: t0, usage: nil, agent: .claude, context: context)
        var first = usage(cost: 0.3, ageMs: 25_000)
        first.apiDurationMs = 4_000
        _ = tracker.report(paneID: "p", usage: first, at: t0 + 5)
        XCTAssertEqual(tracker.close(paneID: "p", at: t0 + 6)?.costUSD ?? -1, 0.3, accuracy: 1e-9)
    }

    func testAnotherAgentsReportIsIgnored() {
        var tracker = AgentTurnTracker()
        _ = tracker.begin(paneID: "p", at: t0, usage: usage(cost: 1), agent: .claude, context: context)
        var codex = AgentUsage(agent: .codex, model: "gpt", sessionID: "c1", costUSD: 9)
        codex.apiDurationMs = 1
        XCTAssertNil(tracker.report(paneID: "p", usage: codex, at: t0 + 1))
        _ = tracker.report(paneID: "p", usage: usage(cost: 1.5), at: t0 + 2)
        let turn = tracker.close(paneID: "p", at: t0 + 3)
        XCTAssertEqual(turn?.costUSD ?? -1, 0.5, accuracy: 1e-9)
        XCTAssertEqual(turn?.model, "Opus")
    }

    func testNewerOrIncompleteFileIsNotRead() {
        let decoder = JSONDecoder()
        XCTAssertThrowsError(try decoder.decode(AgentTurnLog.self, from: Data(#"{"version": 2, "turns": []}"#.utf8)))
        XCTAssertThrowsError(try decoder.decode(AgentTurnLog.self, from: Data("{}".utf8)))
    }

    func testLogKeepsNewestFirstAndCapacity() {
        var log = AgentTurnLog()
        for i in 0..<(AgentTurnLog.capacity + 5) {
            log.append(AgentTurn(agent: .claude, startedAt: t0 + Double(i), endedAt: t0 + Double(i), workspace: nil,
                                 pane: "p\(i)", paneID: "p", costUSD: 0.01))
        }
        XCTAssertEqual(log.turns.count, AgentTurnLog.capacity)
        XCTAssertEqual(log.turns.first?.pane, "p\(AgentTurnLog.capacity + 4)")
        XCTAssertEqual(log.turns.last?.pane, "p5")
    }

    func testSearchMatchesEveryWord() {
        let turn = AgentTurn(agent: .claude, startedAt: t0, endedAt: t0, workspace: "Shop Web", pane: "claude",
                             paneID: "p", account: "work", model: "Opus 5.5", costUSD: 0.2)
        XCTAssertTrue(turn.matches("shop opus"))
        XCTAssertTrue(turn.matches("  "))
        XCTAssertFalse(turn.matches("shop sonnet"))
        XCTAssertEqual(AgentTurnLog.totalCost([turn, turn]) ?? -1, 0.4, accuracy: 1e-9)
    }

    func testStoreRoundTripsWithPrivateMode() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("turns-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = AgentTurnLogStore.url(supportDirectory: dir)
        var log = AgentTurnLog()
        log.append(AgentTurn(agent: .claude, startedAt: t0 + 0.25, endedAt: t0 + 3.5, workspace: "w", pane: "p", paneID: "id",
                             costUSD: 0.12))
        let content = AgentTurnLogStore.content(log, to: url)
        try content.write(content.encode())
        let loaded = AgentTurnLogStore.load(from: url)
        XCTAssertNil(loaded.error)
        XCTAssertEqual(loaded.log, log)
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        XCTAssertEqual(AgentTurnLogStore.load(from: dir.appendingPathComponent("none.json")).log.turns.count, 0)
    }
}
