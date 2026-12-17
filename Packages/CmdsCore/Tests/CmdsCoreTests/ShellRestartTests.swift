import XCTest
@testable import CmdsCore

final class ShellRestartTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 1_000_000)

    func testShellCutOffUnderAnAgentRestarts() {
        XCTAssertTrue(ShellRestart.shouldRestart(localTerminal: true, agentOnScreen: true, lastRestart: nil, now: now))
    }

    func testExitAtAnIdlePromptCloses() {
        XCTAssertFalse(ShellRestart.shouldRestart(localTerminal: true, agentOnScreen: false, lastRestart: nil, now: now))
    }

    func testSSHPanesAreLeftToTheirOverlay() {
        XCTAssertFalse(ShellRestart.shouldRestart(localTerminal: false, agentOnScreen: true, lastRestart: nil, now: now))
    }

    func testAtMostOnceAMinute() {
        let recent = now.addingTimeInterval(-(ShellRestart.minimumInterval - 1))
        let old = now.addingTimeInterval(-ShellRestart.minimumInterval)
        XCTAssertFalse(ShellRestart.shouldRestart(localTerminal: true, agentOnScreen: true, lastRestart: recent, now: now))
        XCTAssertTrue(ShellRestart.shouldRestart(localTerminal: true, agentOnScreen: true, lastRestart: old, now: now))
    }
}
