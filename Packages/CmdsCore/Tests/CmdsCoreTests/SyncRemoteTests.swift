import Foundation
import XCTest
@testable import CmdsCore

/// Remote access via SSH, Mac side (docs/internals/sync-protocol.md "Remote access via SSH").
final class SyncRemoteTests: XCTestCase {
    func testSSHArgumentsForwardLoopbackOnly() {
        let settings = SyncRemote.Settings(enabled: true, host: "home", relayPort: 47_824)
        let args = SyncRemote.sshArguments(settings: settings, ingressPort: 50_123)
        XCTAssertEqual(args.suffix(2), ["--", "home"])
        let r = args.firstIndex(of: "-R").map { args[$0 + 1] }
        XCTAssertEqual(r, "127.0.0.1:47824:127.0.0.1:50123")
        for option in ["BatchMode=yes", "ExitOnForwardFailure=yes", "ServerAliveInterval=15", "ControlPath=none"] {
            XCTAssertTrue(args.contains(option), option)
        }
        XCTAssertTrue(args.contains("-N"))
        XCTAssertFalse(args.contains("-F"))
        let withConfig = SyncRemote.sshArguments(settings: settings, ingressPort: 1, configFile: "/tmp/x/ssh_config")
        XCTAssertEqual(Array(withConfig.prefix(2)), ["-F", "/tmp/x/ssh_config"])
    }

    func testHostValidation() {
        XCTAssertTrue(SyncRemote.isValidHost("home"))
        XCTAssertTrue(SyncRemote.isValidHost("me@relay.example.com"))
        XCTAssertFalse(SyncRemote.isValidHost(""))
        XCTAssertFalse(SyncRemote.isValidHost("-oProxyCommand=evil"))
        XCTAssertFalse(SyncRemote.isValidHost("host; rm -rf ~"))
        XCTAssertFalse(SyncRemote.isValidHost("a@b@c"))
        XCTAssertFalse(SyncRemote.Settings(enabled: true, host: "", relayPort: 1).isActive)
        XCTAssertFalse(SyncRemote.Settings(enabled: false, host: "home").isActive)
        XCTAssertTrue(SyncRemote.Settings(enabled: true, host: "home").isActive)
    }

    func testSettingsDecodeDefaults() throws {
        let decoded = try JSONDecoder().decode(SyncRemote.Settings.self, from: Data(#"{"enabled":true,"host":"h","relayPort":5}"#.utf8))
        XCTAssertEqual(decoded, SyncRemote.Settings(enabled: true, host: "h", relayPort: 5))
    }

    func testRestartBackoff() {
        XCTAssertEqual(SyncRemote.restartDelay(failures: 0), 2)
        XCTAssertEqual(SyncRemote.restartDelay(failures: 2), 8)
        XCTAssertEqual(SyncRemote.restartDelay(failures: 100), 300)
        XCTAssertEqual(SyncRemote.restartDelay(failures: 100, jitter: 0.5), 240, "jitter only shortens, at most by a fifth")
        XCTAssertEqual(SyncRemote.restartDelay(failures: 100, jitter: 3), 300, "never past the cap")
    }

    func testIdleState() {
        XCTAssertEqual(SyncRemote.idleState(SyncRemote.Settings(enabled: false, host: "home")), .off)
        XCTAssertEqual(SyncRemote.idleState(SyncRemote.Settings(enabled: true, host: "")), .chooseHost)
        XCTAssertEqual(SyncRemote.idleState(SyncRemote.Settings(enabled: true, host: "home", relayPort: 0)), .chooseHost)
        XCTAssertEqual(SyncRemote.idleState(SyncRemote.Settings(enabled: true, host: "home")), .waitingForSync)
    }

    func testSSHRecordRoundTrip() {
        let record = SyncRemote.SSHRecord(pid: 4321, startSeconds: 1_790_000_000, startMicroseconds: 123_456)
        XCTAssertEqual(record.fileText, "4321 1790000000 123456\n")
        XCTAssertEqual(SyncRemote.SSHRecord(fileText: record.fileText), record)
    }

    func testSSHRecordRejectsPidOnlyAndMalformed() {
        // The older pid-only file carries no start time, so it never matches a process.
        XCTAssertNil(SyncRemote.SSHRecord(fileText: "4321\n"))
        XCTAssertNil(SyncRemote.SSHRecord(fileText: "1 1790000000 0\n"))
        XCTAssertNil(SyncRemote.SSHRecord(fileText: "4321 x 0\n"))
        XCTAssertNil(SyncRemote.SSHRecord(fileText: "4321 1790000000 0 9\n"))
        XCTAssertNil(SyncRemote.SSHRecord(fileText: ""))
    }

    func testRemoteSSHConfigOnlyWhenIsolated() {
        XCTAssertNil(CmdsEnv.remoteSSHConfig(environment: ["CMDS_SYNC_REMOTE_SSH_CONFIG": "/tmp/c"]))
        XCTAssertEqual(CmdsEnv.remoteSSHConfig(environment: ["CMDS_SYNC_REMOTE_SSH_CONFIG": "/tmp/c", "CMDS_SUPPORT_DIR": "/tmp/s"]), "/tmp/c")
    }

    func testLoopbackServerAcceptsEveryConnection() throws {
        let server = try SyncLoopback.Server()
        defer { server.close() }
        let accepted = expectation(description: "accepted")
        accepted.expectedFulfillmentCount = 3
        server.start { fd in
            close(fd)
            accepted.fulfill()
        }
        var fds: [Int32] = []
        for _ in 0..<3 { fds.append(try SyncLoopback.connect(port: server.port) { _ in }) }
        wait(for: [accepted], timeout: 5)
        fds.forEach { close($0) }
    }

    /// A connection hanging at a ban stays alive a few seconds: that is a failure, so retries slow down (#858).
    func testBackoffCountsShortRunsAsFailures() {
        var backoff = SyncRemote.Backoff()
        var now = 1_000.0
        var delays: [TimeInterval] = []
        for _ in 0..<10 {
            backoff.launched(now: now)
            now += 5  // ssh ran 5 s, past the old 4 s settle time
            delays.append(backoff.ended(now: now))
            now += delays.last!
        }
        XCTAssertEqual(delays, [2, 4, 8, 16, 32, 64, 128, 256, 300, 300])
        XCTAssertEqual(backoff.failures, 10)
        backoff.launched(now: now)
        backoff.ended(now: now + SyncRemote.Backoff.upAfter)
        XCTAssertEqual(backoff.failures, 0, "a connection that stayed up starts afresh")
    }

    /// Network changes, wakes and sync-server restarts: one early try between two tries on schedule, and a failed
    /// early try earns no other (review of #858).
    func testOneEarlyTryBetweenScheduledTries() {
        var backoff = SyncRemote.Backoff()
        var now = 100.0
        for _ in 0..<5 { now = max(now, backoff.nextAllowed); backoff.launched(now: now); now += 1; backoff.ended(now: now) }
        let wait = backoff.nextAllowed
        XCTAssertEqual(wait, now + 32)
        XCTAssertTrue(backoff.mayLaunchNow(now: now + 1), "the wait's early try")
        backoff.launched(now: now + 1)
        backoff.ended(now: now + 2)  // the early try failed at once
        for t in stride(from: now + 3, to: backoff.nextAllowed, by: 1) {
            XCTAssertFalse(backoff.mayLaunchNow(now: t), "a flapping network gets nothing more before the scheduled try (\(t))")
        }
        let scheduled = backoff.nextAllowed
        XCTAssertTrue(backoff.mayLaunchNow(now: scheduled))
        backoff.launched(now: scheduled)
        backoff.ended(now: scheduled + 1)
        XCTAssertTrue(backoff.mayLaunchNow(now: scheduled + 2), "after a try on schedule, the next wait has its early try")
    }

    /// No early try when the scheduled one is close anyway.
    func testNoEarlyTryNearTheScheduledOne() {
        var backoff = SyncRemote.Backoff()
        backoff.launched(now: 0)
        backoff.ended(now: 1)  // waits 2 s
        XCTAssertFalse(backoff.mayLaunchNow(now: 1.5))
        XCTAssertTrue(backoff.mayLaunchNow(now: 3))
    }

    /// A sync server restarting every few seconds stops ssh each time: each stop is an attempt (review of #858).
    func testStoppedRunsCount() {
        var backoff = SyncRemote.Backoff()
        var now = 0.0
        var launches = 0
        while now < 600 {
            if backoff.mayLaunchNow(now: now) {
                backoff.launched(now: now)
                launches += 1
            }
            now += 3
            if backoff.launchedAt != nil { backoff.ended(now: now) }  // stopped by the restart
        }
        XCTAssertLessThanOrEqual(launches, 20, "not one every 3 s (\(launches))")
        backoff.reset()
        XCTAssertEqual(backoff.failures, 0)
        XCTAssertTrue(backoff.mayLaunchNow(now: now))
    }
}
