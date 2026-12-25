import XCTest
@testable import CmdsCore

/// When a pane is looked at again while text waits for it (#1264).
final class PaneLooksTests: XCTestCase {
    private typealias L = PaneLooks
    private let tick = ScheduleRunTiming.tickInterval
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    /// Ticks from `from` to `to` seconds as the runners do them; returns when it looked.
    private func run(_ looks: inout L, from: TimeInterval = 0, to: TimeInterval, report: L.Report = .init(activity: .idle),
                     saw: L.Obstacle) -> [TimeInterval] {
        var at: [TimeInterval] = []
        for n in 0..<Int(((to - from) / tick).rounded()) {
            let time = from + Double(n) * tick, now = start + time
            guard looks.due(at: now, report: report) else { continue }
            looks.looked(at: now, report: report, saw: saw)
            at.append(time)
        }
        return at
    }

    private func gaps(_ times: [TimeInterval]) -> [TimeInterval] { zip(times.dropFirst(), times).map(-) }

    func testWhatPassesIsLookedAtOnEveryTick() {
        var looks = L()
        XCTAssertEqual(run(&looks, to: 60, saw: .passing).count, Int((60 / tick).rounded()))
    }

    func testWorkIsLookedAtEveryTwoSeconds() {
        XCTAssertEqual(L.interval, 2)
        var looks = L()
        let gaps = gaps(run(&looks, to: 60, report: .init(activity: .busy), saw: .work))
        XCTAssertGreaterThanOrEqual(gaps.min() ?? 0, 2 - 0.001)
        XCTAssertLessThan(gaps.max() ?? 9, 2 + tick + 0.001, "never forgotten")
    }

    func testWhatStaysInTheWayIsLookedAtLessOftenAfterAWhile() {
        var looks = L()
        let times = run(&looks, to: 3600, saw: .held)
        let early = times.filter { $0 < L.heldTime }, late = times.filter { $0 > L.heldTime + tick }
        XCTAssertLessThan(gaps(early).max() ?? 9, tick + 0.001, "a shell or an agent that starts: on every tick")
        XCTAssertGreaterThanOrEqual(gaps(late).min() ?? 0, 2 - 0.001)
        XCTAssertLessThan(gaps(late).max() ?? 9, 2 + tick + 0.001, "never forgotten")
        // Held by one thing after the other: still in the way. Once nothing was, the time starts again.
        _ = run(&looks, from: 3600, to: 3610, saw: .work)
        XCTAssertLessThan(run(&looks, from: 3610, to: 3620, saw: .held).count, 7)
        looks.looked(at: start + 3620, report: .init(activity: .idle), saw: .passing)
        XCTAssertEqual(run(&looks, from: 3620.3, to: 3630.3, saw: .held).count, Int((10 / tick).rounded()))
    }

    func testAnotherReportIsLookedAtAtOnce() {
        var looks = L()
        _ = run(&looks, to: 60, saw: .held)
        looks.looked(at: start + 60, report: .init(activity: .idle), saw: .held)
        let next = start + 60 + tick
        XCTAssertFalse(looks.due(at: next, report: .init(activity: .idle)))
        for report in [L.Report(activity: .busy), .init(activity: .needsInput), .init(activity: .idle, subagentRunning: true)] {
            XCTAssertTrue(looks.due(at: next, report: report))
        }
        XCTAssertTrue(looks.due(at: start + 59, report: .init(activity: .idle)), "the clock was set back")
        looks.reset()
        XCTAssertTrue(looks.due(at: next, report: .init(activity: .idle)))
        XCTAssertTrue(L().due(at: start, report: .init()))
    }

    /// A run gives way to its schedule's next firing in two looks (`handOverLead`; the second starts at once).
    func testTheIntervalFitsTheShortestTimeLimit() {
        XCTAssertLessThan(L.interval + 2 * tick, ScheduleRunTiming.handOverLead)
    }

    func testLateLooksAreTwoSecondsApartFromTheFirst() {
        var looks = PaneLooks()
        let start = Date(timeIntervalSince1970: 1_000)
        looks.looked(at: start, report: .init(), saw: .late)
        XCTAssertFalse(looks.due(at: start + 0.3, report: .init()))
        XCTAssertTrue(looks.due(at: start + PaneLooks.interval, report: .init()))
    }
}
