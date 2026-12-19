@testable import CmdsCore
import Foundation
import XCTest

/// Claude Code's limits are kept per account (#1095): panes signed in to different accounts report different figures.
final class AgentLimitsAccountTests: XCTestCase {
    private let five = [UsageLimit(id: UsageLimit.fiveHour, usedPercent: 40)]

    func testAccountIsEncodedAndNamed() throws {
        let limits = AgentLimits(agent: .claude, limits: five, updatedAt: Date(timeIntervalSince1970: 1_000), account: "work")
        let decoded = try JSONDecoder().decode(AgentLimits.self, from: JSONEncoder().encode(limits))
        XCTAssertEqual(decoded, limits)
        XCTAssertEqual(decoded.id, "claude/work")
        XCTAssertEqual(decoded.displayName, "Claude · work")
        XCTAssertEqual(AgentLimits(agent: .claude, limits: five).id, "claude", "no account: the kind as before")
        XCTAssertEqual(AgentLimits(agent: .claude, limits: five).displayName, "Claude")
    }

    func testOlderJSONWithoutAccountDecodes() throws {
        let json = #"{"agent":"claude","limits":[{"id":"five_hour","usedPercent":40}],"updatedAt":1000}"#
        let decoded = try JSONDecoder().decode(AgentLimits.self, from: Data(json.utf8))
        XCTAssertNil(decoded.account)
    }

    func testPaneLookupUsesItsAccount() {
        let work = AgentLimits(agent: .claude, limits: five, account: "work")
        let home = AgentLimits(agent: .claude, limits: [UsageLimit(id: UsageLimit.fiveHour, usedPercent: 90)],
                               account: "home")
        let codex = AgentLimits(agent: .codex, limits: five)
        let list = [codex, work, home]
        XCTAssertEqual(list.limits(for: .claude, account: "home"), home)
        XCTAssertEqual(list.limits(for: .claude, account: "work"), work)
        XCTAssertNil(list.limits(for: .claude, account: nil), "another account's figures are never shown")
        XCTAssertNil(list.limits(for: .claude, account: "other"))
        XCTAssertEqual(list.limits(for: .codex, account: "work"), codex, "other agents have one entry")
        // A Mac before #1095 sends one entry without an account.
        let old = [AgentLimits(agent: .claude, limits: five)]
        XCTAssertEqual(old.limits(for: .claude, account: "work"), old[0])
    }
}
