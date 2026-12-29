import XCTest
@testable import CmdsCore

final class ResumeTurnsTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    /// Runs the clock from look to look, as the app's timer does. `reportsAfter`: an agent's first report, nil: never.
    private func run(_ panes: [ResumeTurns.Waiting], notReady: Set<String> = [], reportsAfter: TimeInterval?,
                     for limit: TimeInterval) -> (typed: [(pane: String, at: TimeInterval)], most: Int, looks: Int) {
        var turns = ResumeTurns(), waiting = panes, typed: [(pane: String, at: TimeInterval)] = [], reports: [(pane: String, at: TimeInterval)] = []
        var starting: Set<String> = [], most = 0, looks = 0, at: TimeInterval = 0
        while at <= limit {
            for report in reports where report.at <= at { starting.remove(report.pane); _ = turns.ended(report.pane) }
            reports.removeAll { $0.at <= at }
            looks += 1
            let next = turns.tick(waiting, now: start + at) { pane in
                if notReady.contains(pane) { return .notReady }
                typed.append((pane, at)); starting.insert(pane)
                if let reportsAfter { reports.append((pane, at + reportsAfter)) }
                return .typed
            }
            waiting.removeAll { pane in typed.contains { $0.pane == pane.pane } }
            most = max(most, starting.count)
            guard let step = [next, reports.map { $0.at - at }.min()].compactMap({ $0 }).min() else { break }
            at += max(step, 0.01)
        }
        return (typed, most, looks)
    }

    private func panes(_ count: Int, atLaunch: Bool = true, visible: Set<Int> = []) -> [ResumeTurns.Waiting] {
        (0..<count).map { .init(pane: "p\($0)", atLaunch: atLaunch, visible: visible.contains($0), since: start) }
    }

    func testNeverMoreThanTwoStartAndAllAreResumed() {
        let result = run(panes(12, visible: [7, 9]), reportsAfter: 3, for: 600)
        XCTAssertEqual(result.most, 2)
        XCTAssertEqual(result.typed.map(\.pane), ["p7", "p9", "p0", "p1", "p2", "p3", "p4", "p5", "p6", "p8", "p10", "p11"], "the ones on screen first")
        XCTAssertEqual(result.typed.last?.at ?? 0, 15, accuracy: 0.5)
        XCTAssertLessThan(result.looks, 40, "no looks in between")
    }

    func testPanesThatAreNeverReadyHoldNobodyUp() {
        let result = run(panes(6, visible: [0, 1]), notReady: ["p0", "p1"], reportsAfter: 3, for: 120)
        XCTAssertEqual(result.typed.map(\.pane), ["p2", "p3", "p4", "p5"])
        XCTAssertEqual(result.typed.last?.at ?? 0, 3, accuracy: 0.5)
    }

    func testAnAgentThatNeverReportsGivesItsPlaceBack() {
        let result = run(panes(5), reportsAfter: nil, for: 600)
        XCTAssertEqual(result.typed.map(\.pane), ["p0", "p1", "p2", "p3", "p4"])
        for (typed, at) in zip(result.typed, [0.0, 0, 20, 20, 40]) { XCTAssertEqual(typed.at, at, accuracy: 0.2, typed.pane) }
    }

    func testAResumeSomebodyAskedForIsNotHeldBack() {
        XCTAssertEqual(run(panes(5, atLaunch: false), reportsAfter: 3, for: 60).typed.map(\.at), [0, 0, 0, 0, 0])
        // Nor does it take a place.
        var turns = ResumeTurns(), looked: [String] = []
        _ = turns.tick(panes(2), now: start) { _ in .typed }
        let asked = ResumeTurns.Waiting(pane: "asked", atLaunch: false, visible: false, since: start)
        _ = turns.tick(panes(4).suffix(2) + [asked], now: start + 1) { looked.append($0); return .typed }
        XCTAssertEqual(looked, ["asked"])
        XCTAssertTrue(turns.isHeld("p2"))
        XCTAssertFalse(turns.isHeld("asked"))
    }

    /// A pane whose turn came late is looked at as often as one that did not wait.
    func testTheWaitForATurnDoesNotSlowTheLooks() {
        var turns = ResumeTurns()
        let late = panes(4).suffix(1)
        _ = turns.tick(panes(4), now: start) { _ in .typed }
        _ = turns.tick(late.map { $0 }, now: start + 19) { _ in .typed }
        XCTAssertEqual(turns.tick(late.map { $0 }, now: start + 90) { _ in .notReady }, 0.4)
        XCTAssertEqual(turns.tick(late.map { $0 }, now: start + 91) { _ in .notReady }, 0.4)
        XCTAssertEqual(turns.tick(late.map { $0 }, now: start + 200) { _ in .notReady }, 2)
        XCTAssertNil(turns.tick([], now: start + 201) { _ in .notReady })
    }

    func testAClockSetBackDoesNotKeepAPlace() {
        var turns = ResumeTurns(), typed = 0
        _ = turns.tick(panes(2), now: start) { _ in .typed }
        _ = turns.tick(panes(3).suffix(1).map { $0 }, now: start - 3600) { _ in typed += 1; return .typed }
        XCTAssertEqual(typed, 1)
    }
}
