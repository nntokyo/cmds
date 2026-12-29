import XCTest
@testable import CmdsCore

/// Short rows in the sidebar (#1365).
final class SidebarRowLinesTests: XCTestCase {
    private let full = SidebarRowLines(status: true, host: true, branch: true, ports: true, usage: true, agent: true, notification: true)

    func testAShortRowHasItsTitleAndTheBranch() {
        let short = full.short(disconnected: false, calls: false)
        XCTAssertEqual([short.status, short.host, short.branch, short.ports, short.usage, short.agent, short.notification], [false, false, true, false, false, false, false])
        var noBranch = full
        noBranch.branch = false
        let other = noBranch.short(disconnected: false, calls: false)
        XCTAssertEqual([other.status, other.host, other.branch, other.ports, other.usage, other.agent, other.notification], [true, false, false, false, false, false, false],
                       "what the agent does instead")
        XCTAssertEqual(short.height(.init(scale: 1)), 41)
    }

    func testWhatThePersonHasToKnowStays() {
        XCTAssertTrue(full.short(disconnected: true, calls: false).host)
        XCTAssertTrue(full.short(disconnected: false, calls: true).notification)
        var off = full
        // Turned off by the person: not brought back.
        off.notification = false
        XCTAssertFalse(off.short(disconnected: false, calls: true).notification)
    }

    /// 13 workspaces in a window of 800 points: its title bar and the sidebar's footer take up to 160 points, the shown row is in full.
    /// Between two rows the sidebar leaves 2 points.
    func testThirteenRowsFit() {
        let metrics = SidebarRowLines.Metrics(scale: 1)
        let short: Double = full.short(disconnected: false, calls: false).height(metrics)
        var usual = full
        (usual.host, usual.ports, usual.usage) = (false, false, false)
        let shown: Double = usual.height(metrics, notificationLines: 1)
        let gaps: Double = 13 * 2
        let list: Double = 12 * short + gaps + shown
        let room: Double = 800 - 160
        XCTAssertLessThanOrEqual(list, room)
        let inFull: Double = 13 * usual.height(metrics)
        XCTAssertGreaterThan(inFull, 800, "in full they do not")
    }

    /// The heights of the full rows are as they were.
    func testHeights() {
        let metrics = SidebarRowLines.Metrics(scale: 1)
        // In steps with a type: an older compiler gave up on the sum in one expression.
        let details: Double = 9 * 14
        let gaps: Double = 8 * 2
        let expected: Double = 17 + details + gaps + 12
        XCTAssertEqual(full.height(metrics, notificationLines: 2), expected)
        XCTAssertEqual(SidebarRowLines(status: false, host: false, branch: false, ports: false, usage: false, agent: false, notification: false).height(metrics), 29)
        XCTAssertEqual(SidebarRowLines.Metrics(scale: 1.25).detail, 18)
    }
}
