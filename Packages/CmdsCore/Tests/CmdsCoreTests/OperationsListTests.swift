import XCTest
@testable import CmdsCore

/// The rows of the operations view (#1488): what is under way, what has stopped and what it needs.
final class OperationsListTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func member(_ pane: String, _ state: MemberState, kind: MemberKind = .claude, after: TimeInterval = 60,
                        error: TurnError? = nil, limits: [UsageLimit]? = nil, switchingTo: String? = nil) -> TeamMember {
        TeamMember(pane: pane, workspace: "w1", workspaceTitle: "Shop", kind: kind, agent: kind == .terminal ? nil : "Claude",
                   switchingTo: switchingTo, state: state, since: start.addingTimeInterval(after), error: error, limits: limits)
    }

    private func list(_ members: [TeamMember], busy: Set<String> = [], recovers: Set<String> = [],
                      instructions: [OperationsList.Instruction] = [], schedules: [OperationsList.ScheduleRunning] = []) -> OperationsList {
        OperationsList(agents: members.map { .init($0, busy: busy.contains($0.pane), recovers: recovers.contains($0.pane)) },
                       instructions: instructions, schedules: schedules, readingSince: start)
    }

    private func instruction(_ id: String, tag: String, pane: String?, text: String = "Run the tests", after: TimeInterval = 0,
                             hold: PaneQueueHold? = .busy) -> OperationsList.Instruction {
        .init(id: id, paneTag: tag, pane: pane, workspace: "Shop", text: text, createdAt: start.addingTimeInterval(after), hold: hold)
    }

    func testOnlyAgentsAtWorkAreUnderWay() {
        let list = list([member("p1", .working), member("p2", .background, after: 30), member("p3", .switching, after: 90, switchingTo: "Second"),
                         member("p4", .idle), member("p5", .stopped), member("p6", .asks), member("p7", .working, kind: .terminal)])
        XCTAssertEqual(list.underWay.map(\.pane), ["p2", "p1", "p3"])
        XCTAssertEqual(list.underWay.map(\.status), [.background, .working, .switching(to: "Second")])
        XCTAssertEqual(list.stopped, [])
    }

    func testAFailedCommandAndAnEndedAgentAreNotStopped() {
        let exit = TurnError(kind: .exit, exitCode: 1)
        XCTAssertEqual(list([member("p1", .error, kind: .terminal, error: exit), member("p2", .error, error: exit), member("p3", .stopped)]), .empty)
    }

    func testWhatAStoppedAgentNeeds() {
        let reset = start.addingTimeInterval(3600)
        let limits = [UsageLimit(id: UsageLimit.fiveHour, usedPercent: 100, resetsAt: reset),
                      UsageLimit(id: UsageLimit.sevenDay, usedPercent: 40, resetsAt: reset.addingTimeInterval(9999))]
        let list = list([member("api", .error, error: TurnError(kind: .api)), member("net", .error, error: TurnError(kind: .network)),
                         member("try", .error, error: TurnError(kind: .network)), member("login", .error, error: TurnError(kind: .login)),
                         member("limit", .error, error: TurnError(kind: .limit), limits: limits)],
                        busy: ["try"], recovers: ["net", "login", "try"])
        let needs = Dictionary(uniqueKeysWithValues: list.stopped.map { ($0.pane ?? "", $0.status) })
        XCTAssertEqual(needs["api"], .stopped(.api, .goOn))
        XCTAssertEqual(needs["net"], .stopped(.network, .cmdsGoesOn))
        XCTAssertEqual(needs["try"], .stopped(.network, .stillTrying))
        XCTAssertEqual(needs["login"], .stopped(.login, .signIn))
        XCTAssertEqual(needs["limit"], .stopped(.limit, .limit(resetsAt: reset)))
        XCTAssertEqual(list.underWay, [])
    }

    func testThoseThatNeedAPersonComeFirst() {
        let list = list([member("old", .error, after: 1, error: TurnError(kind: .network)), member("late", .error, after: 9, error: TurnError(kind: .api)),
                         member("mid", .error, after: 5, error: TurnError(kind: .login))], recovers: ["old"])
        XCTAssertEqual(list.stopped.map(\.pane), ["mid", "late", "old"])
    }

    func testAStateSeenAtTheFirstLookLastsAtLeastThatLong() {
        let list = list([member("before", .working, after: -60), member("first", .working, after: 0), member("seen", .working, after: 3)])
        XCTAssertEqual(list.underWay.map(\.sinceAtLeast), [true, true, false])
        XCTAssertEqual(list.underWay.map(\.since), [start, start, start.addingTimeInterval(3)], "no longer than it was looked at")
    }

    func testOneRowForEachPaneThatInstructionsWaitFor() {
        let list = list([member("p1", .working)], instructions: [
            instruction("q1", tag: "a", pane: "p1", after: 5, hold: .busy), instruction("q2", tag: "b", pane: nil, hold: .paneNotFound),
            instruction("q3", tag: "a", pane: "p1", after: 6, hold: nil),
        ])
        XCTAssertEqual(list.underWay.map(\.id), ["agent:p1", "queue:b", "queue:a"])
        XCTAssertEqual(list.underWay.map(\.status), [.working, .waiting(.paneNotFound, behind: 0), .waiting(.busy, behind: 1)])
        XCTAssertEqual(list.underWay.map(\.title), ["Claude", "", "Claude"])
    }

    func testSchedulesThatRun() {
        let list = list([member("p1", .working)], instructions: [instruction("q1", tag: "b", pane: nil)],
                        schedules: [.init(id: "s1", name: "Nightly", pane: "p9", startedAt: start)])
        XCTAssertEqual(list.underWay.map(\.id), ["agent:p1", "schedule:s1", "queue:b"])
        XCTAssertEqual(list.underWay[1].title, "Nightly")
    }

    func testPaneTextIsOnePlainLine() {
        let long = String(repeating: "長", count: 300)
        let rows = list([], instructions: [
            instruction("q1", tag: "a", pane: nil, text: "\n  first\u{1b}[31m \u{202e}line\nsecond", after: 1),
            instruction("q2", tag: "b", pane: nil, text: long, after: 2),
        ]).underWay
        XCTAssertEqual(rows[0].detail, "first [31m  line")
        XCTAssertEqual(rows[1].detail?.count, OperationsList.detailLimit)
        XCTAssertEqual(rows[1].detail?.last, "…")
    }

    func testRecoveryAnswersOnlyWhatItCan() {
        let pane = Recovery.Pane(kind: .claude, local: true, queued: 0, sinceTyping: 1)
        let track = Recovery.Track(errorSince: start)
        XCTAssertTrue(Recovery.willAnswer(track, pane: pane, inputBox: .empty), "the waits are no reason for no")
        XCTAssertFalse(Recovery.willAnswer(Recovery.Track(errorSince: start, answered: true), pane: pane, inputBox: .empty))
        XCTAssertFalse(Recovery.willAnswer(Recovery.Track(errorSince: start, inARow: Recovery.maxInARow), pane: pane, inputBox: .empty))
        var other = pane
        other.kind = .codex
        XCTAssertFalse(Recovery.willAnswer(track, pane: other, inputBox: .empty))
        other = pane
        other.local = false
        XCTAssertFalse(Recovery.willAnswer(track, pane: other, inputBox: .empty))
        other = pane
        other.workedSinceStart = false
        XCTAssertFalse(Recovery.willAnswer(track, pane: other, inputBox: .empty))
        other = pane
        other.queued = 1
        XCTAssertFalse(Recovery.willAnswer(track, pane: other, inputBox: .empty), "the queue types something else first")
        XCTAssertTrue(Recovery.willAnswer(Recovery.Track(), pane: pane, inputBox: .empty), "not recorded yet")
        XCTAssertFalse(Recovery.willAnswer(Recovery.Track(), pane: pane, inputBox: .missing), "the rule never sees it")
        XCTAssertTrue(Recovery.willAnswer(track, pane: pane, inputBox: .missing))
    }
}
