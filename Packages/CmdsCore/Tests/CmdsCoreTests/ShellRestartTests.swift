import XCTest
@testable import CmdsCore

final class ShellRestartTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 1_000_000)

    private func restarts(localShell: Bool = true, agentOnScreen: Bool = true, agentEndedAt: Date? = nil,
                          lastRestart: Date? = nil) -> Bool {
        ShellRestart.shouldRestart(localShell: localShell, agentOnScreen: agentOnScreen, agentEndedAt: agentEndedAt,
                                   lastRestart: lastRestart, now: now)
    }

    func testShellCutOffUnderAnAgentRestarts() {
        XCTAssertTrue(restarts())
    }

    func testAgentHungUpWithItsShellStillRestarts() {
        // A hung-up agent runs its exit hook a moment before the shell's end reaches cmds.
        XCTAssertTrue(restarts(agentEndedAt: now.addingTimeInterval(-1)))
    }

    func testExitAfterQuittingTheAgentCloses() {
        // A shell without its own title kept the agent's: the agent quit first, the user typed `exit` later.
        XCTAssertFalse(restarts(agentEndedAt: now.addingTimeInterval(-ShellRestart.separateExitGap)))
    }

    func testExitAtAnIdlePromptCloses() {
        XCTAssertFalse(restarts(agentOnScreen: false))
    }

    func testPanesStartedWithACommandAndSSHPanesClose() {
        XCTAssertFalse(restarts(localShell: false))
    }

    func testAtMostOnceAMinute() {
        XCTAssertFalse(restarts(lastRestart: now.addingTimeInterval(-(ShellRestart.minimumInterval - 1))))
        XCTAssertTrue(restarts(lastRestart: now.addingTimeInterval(-ShellRestart.minimumInterval)))
    }
}
