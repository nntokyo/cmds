import XCTest
@testable import CmdsCore

final class LimitWarningTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 24 * 3600

    /// `daysLeft` of a 7-day window.
    private func week(_ used: Double, daysLeft: Double = 5, account: String? = "work") -> AgentLimits {
        AgentLimits(agent: .claude, limits: [UsageLimit(id: UsageLimit.sevenDay, usedPercent: used,
                                                        resetsAt: now.addingTimeInterval(daysLeft * day))],
                    updatedAt: now, account: account)
    }

    private func short(_ used: Double, resetsIn: TimeInterval = 3600) -> AgentLimits {
        AgentLimits(agent: .claude, limits: [UsageLimit(id: UsageLimit.fiveHour, usedPercent: used,
                                                        resetsAt: now.addingTimeInterval(resetsIn), windowMinutes: 300)],
                    updatedAt: now, account: "work")
    }

    func testWeekWarnsOnceAtEachLevel() {
        var warnings = LimitWarnings()
        XCTAssertEqual(warnings.warnings(for: week(59), now: now), [])
        let first = warnings.warnings(for: week(60), now: now)
        XCTAssertEqual(first.map(\.usedPercent), [60])
        XCTAssertEqual(first.first?.displayName, "\(AgentKind.claude.displayName) · work")
        XCTAssertEqual(warnings.warnings(for: week(70), now: now), [])
        XCTAssertEqual(warnings.warnings(for: week(80), now: now).count, 1)
        XCTAssertEqual(warnings.warnings(for: week(95), now: now), [])
        // Another pane's older figures do not start it again.
        XCTAssertEqual(warnings.warnings(for: week(61), now: now), [])
        XCTAssertEqual(warnings.warnings(for: week(85), now: now), [])
    }

    func testAJumpOverBothLevelsWarnsOnce() {
        var warnings = LimitWarnings()
        XCTAssertEqual(warnings.warnings(for: week(90), now: now).count, 1)
        XCTAssertEqual(warnings.warnings(for: week(65), now: now), [])
    }

    func testTheFirstLevelIsQuietWhenThePaceLastsToTheReset() {
        var warnings = LimitWarnings()
        // 6 of 7 days are over: 65% is less than the time that passed.
        XCTAssertEqual(warnings.warnings(for: week(65, daysLeft: 1), now: now), [])
        XCTAssertEqual(warnings.warnings(for: week(80, daysLeft: 1), now: now).count, 1)
    }

    func testTheShortWindowWarnsOnlyLate() {
        var warnings = LimitWarnings()
        XCTAssertEqual(warnings.warnings(for: short(79), now: now), [])
        XCTAssertEqual(warnings.warnings(for: short(80), now: now).map(\.window), [UsageLimit.fiveHour])
    }

    func testANewWindowAndAnotherAccountWarnAgain() {
        var warnings = LimitWarnings()
        XCTAssertEqual(warnings.warnings(for: short(85), now: now).count, 1)
        // The same reset, rounded differently.
        XCTAssertEqual(warnings.warnings(for: short(86, resetsIn: 3660), now: now), [])
        XCTAssertEqual(warnings.warnings(for: short(85, resetsIn: 3600 + 5 * 3600), now: now).count, 1)
        XCTAssertEqual(warnings.warnings(for: week(85), now: now).count, 1)
        XCTAssertEqual(warnings.warnings(for: week(85, account: nil), now: now).count, 1)
    }

    func testAgyWindowsAreKnownByTheirLength() {
        func agy(_ id: String, _ used: Double, minutes: Int) -> AgentLimits {
            AgentLimits(agent: .antigravity, limits: [UsageLimit(id: id, usedPercent: used, resetsAt: now.addingTimeInterval(4 * 3600),
                                                                 windowMinutes: minutes)], updatedAt: now)
        }
        var warnings = LimitWarnings()
        let week = warnings.warnings(for: agy("gemini-weekly", 95, minutes: 10_080), now: now)
        XCTAssertEqual(week.map(\.weekly), [true])
        XCTAssertEqual(week.first?.displayName, "\(AgentKind.antigravity.displayName) Gemini")
        XCTAssertEqual(warnings.warnings(for: agy("3p-5h", 81, minutes: 300), now: now).map(\.weekly), [false])
        XCTAssertEqual(warnings.warnings(for: agy("gemini-daily", 95, minutes: 1440), now: now), [])
    }

    func testTwoSignInsUnderOneNameDoNotWarnInTurns() {
        var warnings = LimitWarnings()
        XCTAssertEqual(warnings.warnings(for: week(85, daysLeft: 2), now: now).count, 1)
        XCTAssertEqual(warnings.warnings(for: week(90, daysLeft: 5), now: now).count, 1)
        XCTAssertEqual(warnings.warnings(for: week(85, daysLeft: 2), now: now), [])
        XCTAssertEqual(warnings.warnings(for: week(90, daysLeft: 5), now: now), [])
    }

    func testNoWarningForAUsedUpUnknownOrPastWindow() {
        var warnings = LimitWarnings()
        XCTAssertEqual(warnings.warnings(for: week(100), now: now), [])
        // Nor afterwards, from a pane that still reports less.
        XCTAssertEqual(warnings.warnings(for: week(97), now: now), [])
        XCTAssertEqual(warnings.warnings(for: short(90, resetsIn: -60), now: now), [])
        let other = AgentLimits(agent: .codex, limits: [UsageLimit(id: UsageLimit.spend, usedPercent: 90, resetsAt: now.addingTimeInterval(day)),
                                                        UsageLimit(id: UsageLimit.sevenDay, usedPercent: 90)], updatedAt: now)
        XCTAssertEqual(warnings.warnings(for: other, now: now), [])
    }

    func testWhatWasToldIsKeptAndPastWindowsAreDropped() throws {
        var warnings = LimitWarnings()
        _ = warnings.warnings(for: week(85), now: now)
        var restored = try JSONDecoder().decode(LimitWarnings.self, from: JSONEncoder().encode(warnings))
        XCTAssertEqual(restored, warnings)
        XCTAssertEqual(restored.warnings(for: week(86), now: now), [])
        _ = restored.warnings(for: short(10), now: now.addingTimeInterval(6 * day))
        XCTAssertEqual(restored.told, [:])
    }
}
