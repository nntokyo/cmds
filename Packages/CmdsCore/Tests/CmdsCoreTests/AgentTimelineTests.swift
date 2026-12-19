import CmdsCore
import XCTest

final class AgentTimelineTests: XCTestCase {
    private let from = Date(timeIntervalSince1970: 10_000)
    private var to: Date { from.addingTimeInterval(1000) }

    private func turn(_ pane: String, _ start: Double, _ end: Double, workspace: String = "ws", title: String? = nil,
                      cost: Double? = nil, agent: AgentKind = .claude) -> AgentTurn {
        AgentTurn(agent: agent, startedAt: from.addingTimeInterval(start), endedAt: from.addingTimeInterval(end),
                  workspace: workspace, pane: title ?? pane, paneID: pane, costUSD: cost)
    }

    func testTurnsOutsideTheSpanAreLeftOutAndEdgesAreCut() {
        let timeline = AgentTimeline(logged: [turn("p1", -500, -100), turn("p1", -50, 100), turn("p1", 900, 1200),
                                              turn("p2", 1100, 1300)],
                                     open: [], from: from, to: to)
        XCTAssertEqual(timeline.lanes.map(\.id), ["p1"])
        let bars = timeline.lanes[0].bars
        XCTAssertEqual(bars.count, 2)
        XCTAssertEqual(bars[0].start, 0)
        XCTAssertEqual(bars[0].end, 0.1, accuracy: 1e-9)
        XCTAssertEqual(bars[1].start, 0.9, accuracy: 1e-9)
        XCTAssertEqual(bars[1].end, 1)
        // 100 s at the start and 100 s at the end lie within the span.
        XCTAssertEqual(timeline.lanes[0].busy, 200, accuracy: 1e-9)
    }

    func testOneLanePerPaneTheMostRecentlyActiveFirst() {
        let timeline = AgentTimeline(logged: [turn("p1", 0, 100), turn("p2", 200, 300), turn("p1", 400, 450),
                                              turn("p3", 50, 60)],
                                     open: [], from: from, to: to)
        XCTAssertEqual(timeline.lanes.map(\.id), ["p1", "p2", "p3"])
        XCTAssertEqual(timeline.lanes[0].bars.map(\.start), [0, 0.4])
        XCTAssertEqual(timeline.turns, 4)
        XCTAssertEqual(timeline.busy, 100 + 100 + 50 + 10, accuracy: 1e-9)
    }

    func testLanesGroupedByWorkspaceTheMostRecentlyActiveGroupFirst() {
        let timeline = AgentTimeline(logged: [turn("p1", 0, 100, workspace: "api"), turn("p2", 200, 300, workspace: "web"),
                                              turn("p3", 400, 500, workspace: "api"), turn("p4", 50, 60, workspace: "docs")],
                                     open: [], from: from, to: to)
        let groups = timeline.grouped { $0.workspace ?? "" }
        XCTAssertEqual(groups.map(\.key), ["api", "web", "docs"])
        XCTAssertEqual(groups[0].lanes.map(\.id), ["p3", "p1"])
        XCTAssertEqual(groups[1].lanes.map(\.id), ["p2"])
        XCTAssertEqual(groups.flatMap(\.lanes).count, timeline.lanes.count)
    }

    func testALaneIsNamedByItsLatestTurn() {
        let timeline = AgentTimeline(logged: [turn("p1", 0, 10, workspace: "old", title: "first"),
                                              turn("p1", 20, 30, workspace: "new", title: "second")],
                                     open: [], from: from, to: to)
        XCTAssertEqual(timeline.lanes[0].workspace, "new")
        XCTAssertEqual(timeline.lanes[0].pane, "second")
    }

    func testCostsAddUpOnlyWhereKnown() {
        let none = AgentTimeline(logged: [turn("p1", 0, 10)], open: [], from: from, to: to)
        XCTAssertNil(none.cost)
        XCTAssertNil(none.lanes[0].cost)
        let some = AgentTimeline(logged: [turn("p1", 0, 10, cost: 0.5), turn("p1", 20, 30), turn("p2", 40, 50, cost: 1.25)],
                                 open: [], from: from, to: to)
        XCTAssertEqual(some.cost ?? 0, 1.75, accuracy: 1e-9)
        XCTAssertEqual(some.lanes.first { $0.id == "p1" }?.cost ?? 0, 0.5, accuracy: 1e-9)
    }

    func testATurnUnderWayIsWorkingToNow() {
        var tracker = AgentTurnTracker()
        let context = AgentTurnTracker.Context(workspace: "ws", pane: "claude", account: nil)
        _ = tracker.begin(paneID: "p9", at: from.addingTimeInterval(600), usage: nil, agent: .claude, context: context)
        let now = from.addingTimeInterval(800)
        let open = tracker.openTurns(at: now, working: ["p9"])
        XCTAssertEqual(open.count, 1)
        XCTAssertTrue(open[0].working)
        XCTAssertEqual(open[0].turn.endedAt, now)
        let timeline = AgentTimeline(logged: [], open: open, from: from, to: now)
        XCTAssertTrue(timeline.lanes[0].working)
        XCTAssertEqual(timeline.lanes[0].bars[0].start, 0.75, accuracy: 1e-9)
        XCTAssertEqual(timeline.lanes[0].bars[0].end, 1)

        // Drawn to the span's end, but its time counted only to its own end (the span may end a little after now).
        let later = AgentTimeline(logged: [], open: open, from: from, to: now.addingTimeInterval(40))
        XCTAssertEqual(later.lanes[0].bars[0].end, 1)
        XCTAssertEqual(later.lanes[0].busy, 200, accuracy: 1e-9)

        // Finished (Stop), not logged yet: it ends at its finish and is no longer working.
        tracker.finish(paneID: "p9", at: from.addingTimeInterval(700))
        let finished = tracker.openTurns(at: now, working: ["p9"])
        XCTAssertFalse(finished[0].working)
        XCTAssertEqual(finished[0].turn.endedAt, from.addingTimeInterval(700))
    }

    func testATurnLeftOpenWhileItsAgentRestsEndsAtItsLastReport() {
        // Interrupted with Esc: Claude Code sends no Stop, so the turn stays open while the pane's agent is at rest.
        var tracker = AgentTurnTracker()
        let context = AgentTurnTracker.Context(workspace: "ws", pane: "claude", account: nil)
        _ = tracker.begin(paneID: "p9", at: from.addingTimeInterval(600), usage: nil, agent: .claude, context: context)
        _ = tracker.report(paneID: "p9", usage: AgentUsage(agent: .claude, costUSD: 1),
                           at: from.addingTimeInterval(650))
        let now = from.addingTimeInterval(900)
        let open = tracker.openTurns(at: now, working: [])
        XCTAssertEqual(open.count, 1)
        XCTAssertFalse(open[0].working)
        XCTAssertEqual(open[0].turn.endedAt, from.addingTimeInterval(650))
        let timeline = AgentTimeline(logged: [], open: open, from: from, to: now)
        XCTAssertFalse(timeline.lanes[0].working)
        XCTAssertEqual(timeline.lanes[0].busy, 50, accuracy: 1e-9)
        // Another pane working leaves it as it is.
        XCTAssertFalse(tracker.openTurns(at: now, working: ["p1"])[0].working)
    }

    func testTurnsOfAClosedPaneGoToTheOpenPaneThatTookItsPlace() {
        let turns = [turn("p1", 0, 10, workspace: "api", title: "claude"),
                     turn("p2", 20, 30, workspace: "api", title: "zsh"),
                     turn("p3", 40, 50, workspace: "web", title: "claude"),
                     turn("p4", 60, 70, workspace: "api", title: "x")]
        let panes = [AgentTimeline.OpenPane(id: "p11", workspace: "api", pane: "claude", agent: .claude),
                     AgentTimeline.OpenPane(id: "p12", workspace: "api", pane: "zsh", agent: nil),
                     // Two open panes of one name: not guessed.
                     AgentTimeline.OpenPane(id: "p13", workspace: "web", pane: "claude", agent: nil),
                     AgentTimeline.OpenPane(id: "p14", workspace: "web", pane: "claude", agent: .claude),
                     // Another agent: not the same pane.
                     AgentTimeline.OpenPane(id: "p15", workspace: "api", pane: "x", agent: .codex)]
        let moved = AgentTimeline.reassigned(turns, to: panes)
        XCTAssertEqual(moved.map(\.paneID), ["p11", "p12", "p3", "p4"])
        XCTAssertEqual(moved.map(\.id), turns.map(\.id))
        // Merged into the open pane's own lane.
        let timeline = AgentTimeline(logged: moved + [turn("p11", 100, 110, workspace: "api", title: "claude")],
                                     open: [], from: from, to: to)
        XCTAssertEqual(timeline.lanes.first { $0.id == "p11" }?.bars.count, 2)
        // Open panes keep their turns; a closed pane named by its latest turn.
        let kept = AgentTimeline.reassigned([turn("p11", 0, 10, workspace: "web", title: "zsh")], to: panes)
        XCTAssertEqual(kept.map(\.paneID), ["p11"])
        let renamed = [turn("p5", 0, 10, workspace: "api", title: "claude"),
                       turn("p5", 20, 30, workspace: "api", title: "old")]
        XCTAssertEqual(AgentTimeline.reassigned(renamed, to: panes).map(\.paneID), ["p5", "p5"])
        // A workspace name two open workspaces share: not guessed.
        let shared = AgentTimeline.reassigned([turns[0]], to: panes, sharedWorkspaces: ["api"])
        XCTAssertEqual(shared.map(\.paneID), ["p1"])
    }

    func testAPaneMatchedByNameIgnoresTheAgentsStatusGlyph() {
        // Claude Code puts ✳ (at rest) or a spinner before its topic; the match does not flip as it works.
        let turns = [turn("p1", 0, 10, workspace: "api", title: "⠐ Fix login bug")]
        for title in ["✳ Fix login bug", "⠂ Fix login bug", "Fix login bug"] {
            let panes = [AgentTimeline.OpenPane(id: "p11", workspace: "api", pane: title, agent: .claude)]
            XCTAssertEqual(AgentTimeline.reassigned(turns, to: panes).map(\.paneID), ["p11"], title)
        }
        let other = [AgentTimeline.OpenPane(id: "p11", workspace: "api", pane: "✳ Another task", agent: .claude)]
        XCTAssertEqual(AgentTimeline.reassigned(turns, to: other).map(\.paneID), ["p1"])
    }

    func testTwoClosedPanesOfOneNameAreNotMergedIntoOneByName() {
        let turns = [turn("p1", 0, 10, workspace: "api", title: "✳ claude"),
                     turn("p2", 20, 30, workspace: "api", title: "✳ claude")]
        let panes = [AgentTimeline.OpenPane(id: "p11", workspace: "api", pane: "✳ claude", agent: .claude)]
        XCTAssertEqual(AgentTimeline.reassigned(turns, to: panes).map(\.paneID), ["p1", "p2"])
    }

    func testAClosedPaneGoesToTheOpenPaneThatKnowsItsSession() {
        var first = turn("p1", 0, 10, workspace: "api", title: "✳ Old topic")
        first.sessionID = "s1"
        var second = turn("p2", 20, 30, workspace: "api", title: "✳ Newer topic")
        second.sessionID = "s1"
        let panes = [AgentTimeline.OpenPane(id: "p11", workspace: "api", pane: "zsh", agent: nil, sessions: ["s1"]),
                     AgentTimeline.OpenPane(id: "p12", workspace: "api", pane: "✳ Old topic", agent: .claude)]
        // Both runs of one conversation go to the pane that resumed it, whatever their titles.
        XCTAssertEqual(AgentTimeline.reassigned([first, second], to: panes).map(\.paneID), ["p11", "p11"])
    }

    func testTicksSpanTheRange() {
        let timeline = AgentTimeline(logged: [], open: [], from: from, to: to)
        XCTAssertTrue(timeline.lanes.isEmpty)
        let ticks = timeline.ticks(3)
        XCTAssertEqual(ticks.map(\.position), [0, 0.5, 1])
        XCTAssertEqual(ticks.map(\.date), [from, from.addingTimeInterval(500), to])
    }
}
