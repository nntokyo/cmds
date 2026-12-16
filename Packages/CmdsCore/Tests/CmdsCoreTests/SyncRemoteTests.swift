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
            now += 5  // ssh ran 5 s, past the old 4 s settle time
            delays.append(backoff.exited(ranFor: 5, now: now))
            now += delays.last!
        }
        XCTAssertEqual(delays, [2, 4, 8, 16, 32, 64, 128, 256, 300, 300])
        XCTAssertEqual(backoff.failures, 10)
        _ = backoff.exited(ranFor: SyncRemote.Backoff.upAfter, now: now)
        XCTAssertEqual(backoff.failures, 0, "a connection that stayed up starts afresh")
    }

    /// Network changes and sync-server restarts get one early try per wait, however many updates arrive.
    func testOneEarlyTryPerWait() {
        var backoff = SyncRemote.Backoff()
        for _ in 0..<5 { _ = backoff.exited(ranFor: 1, now: 100) }
        let wait = backoff.nextAllowed
        XCTAssertEqual(wait, 100 + 32)
        XCTAssertTrue(backoff.mayLaunchNow(now: 101), "the wait's early try")
        XCTAssertFalse(backoff.mayLaunchNow(now: 102))
        XCTAssertFalse(backoff.mayLaunchNow(now: 120))
        XCTAssertTrue(backoff.mayLaunchNow(now: wait), "after the wait")
        _ = backoff.exited(ranFor: 1, now: 200)
        XCTAssertTrue(backoff.mayLaunchNow(now: 201), "a new wait has its own early try")
        backoff.reset()
        XCTAssertEqual(backoff.failures, 0)
        XCTAssertTrue(backoff.mayLaunchNow(now: 0))
    }
}
