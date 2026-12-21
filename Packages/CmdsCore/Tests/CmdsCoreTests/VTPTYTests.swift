@testable import CmdsCore
import Darwin
import XCTest
#if os(macOS)

/// The pty and the shell command line (#1047 stage 3), with /bin/sh as the program (login(1) itself is not run:
/// it would add login records).
final class VTPTYTests: XCTestCase {
    /// Output until `marker` appears (or 10 s pass).
    private func read(_ pty: VTPTY, until marker: String) -> String {
        var output = [UInt8](), buffer = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline, !String(decoding: output, as: UTF8.self).contains(marker) {
            var pending = pollfd(fd: pty.masterFD, events: Int16(POLLIN), revents: 0)
            guard poll(&pending, 1, 100) > 0 else { continue }
            let count = Darwin.read(pty.masterFD, &buffer, buffer.count)
            if count <= 0 { break }
            output += buffer[0..<count]
        }
        return String(decoding: output, as: UTF8.self)
    }

    private func shell(_ script: String, size: VTPTYSize = VTPTYSize(rows: 24, columns: 80),
                       environment: [String] = ["PATH=/usr/bin:/bin", "LANG=en_US.UTF-8"],
                       workingDirectory: String? = nil) throws -> VTPTY {
        try VTPTY(executable: "/bin/sh", arguments: ["sh", "-c", script], environment: environment,
                  workingDirectory: workingDirectory, size: size)
    }

    /// The exit status, reading the output meanwhile: a program that leads its session and has the tty as its
    /// controlling terminal waits, as it exits, until what it wrote has been read (the app's session always reads).
    private func exit(_ pty: VTPTY) -> VTPTY.ExitStatus? {
        var buffer = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            if let status = pty.exitStatus() { return status }
            var pending = pollfd(fd: pty.masterFD, events: Int16(POLLIN), revents: 0)
            if poll(&pending, 1, 50) > 0, Darwin.read(pty.masterFD, &buffer, buffer.count) <= 0 { usleep(10_000) }
        }
        return pty.exitStatus()
    }

    func testLoginCommandMatchesLibghostty() {
        // termio/Exec.zig tests "execCommand darwin: shell command" and "direct command".
        XCTAssertEqual(VTShellCommand.login(user: "testuser", hushlogin: false, shell: "foo bar baz"),
                       ["/usr/bin/login", "-flp", "testuser", "/bin/bash", "--noprofile", "--norc", "-c",
                        "exec -l foo bar baz"])
        XCTAssertEqual(VTShellCommand.login(user: "testuser", hushlogin: false, direct: ["foo", "bar baz"]),
                       ["/usr/bin/login", "-flp", "testuser", "foo", "bar baz"])
        XCTAssertEqual(VTShellCommand.login(user: "u", hushlogin: true, direct: ["zsh"]),
                       ["/usr/bin/login", "-q", "-flp", "u", "zsh"])
        XCTAssertNotNil(VTShellCommand.currentUser())
    }

    func testTheProgramOwnsTheTerminal() throws {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
        let pty = try shell("""
            (exec 3</dev/tty) && echo CTTY; stty size; stty -a | grep -o iutf8 | head -1; pwd; echo "v=$VALUE"; \
            echo "tpgid=$(ps -o tpgid= -p $$ | tr -d ' ') tty=$(ps -o tty= -p $$ | tr -d ' ')"; echo END
            """, size: VTPTYSize(rows: 33, columns: 101), environment: ["PATH=/usr/bin:/bin", "VALUE=kept"],
            workingDirectory: folder)
        let output = read(pty, until: "END")
        XCTAssertTrue(output.contains("CTTY"), "the tty is the controlling terminal: \(output)")
        // Its foreground group is the program's, so it gets SIGWINCH, ^C and job control (TIOCSCTTY).
        XCTAssertTrue(output.contains("tpgid=\(pty.pid) tty=ttys"), output)
        XCTAssertTrue(output.contains("33 101"), output)
        XCTAssertTrue(output.contains("iutf8"), output)
        XCTAssertTrue(output.contains(folder), output)
        XCTAssertTrue(output.contains("v=kept"), output)
        XCTAssertEqual(exit(pty), .exited(0))
    }

    func testInputResizeAndForegroundGroup() throws {
        let pty = try shell("trap 'stty size' WINCH; echo READY; while read line; do echo \"got:$line\"; done")
        XCTAssertTrue(read(pty, until: "READY").contains("READY"))
        XCTAssertEqual(pty.foregroundProcessGroup, pty.pid, "the shell leads the foreground group")
        try pty.write(Array("hello\n".utf8))
        XCTAssertTrue(read(pty, until: "got:hello").contains("got:hello"))
        try pty.resize(VTPTYSize(rows: 10, columns: 42))
        try pty.write(Array("x\n".utf8)) // wakes `read` so the trap runs
        XCTAssertTrue(read(pty, until: "10 42").contains("10 42"))
        try pty.write([0x04]) // EOF
        XCTAssertEqual(exit(pty), .exited(0))
    }

    func testExitCodesAndSignals() throws {
        let exits = try shell("exit 3")
        XCTAssertEqual(exits.exitStatus(wait: true), .exited(3))
        XCTAssertEqual(exits.exitStatus(), .exited(3), "the status is kept")

        // SIGINT is back to its default in the child even if this process ignores it.
        let previous = Darwin.signal(SIGINT, SIG_IGN)
        defer { Darwin.signal(SIGINT, previous) }
        let interrupted = try shell("kill -INT $$; sleep 5")
        XCTAssertEqual(interrupted.exitStatus(wait: true), .signaled(SIGINT))

        let hung = try shell("echo UP; sleep 30")
        XCTAssertTrue(read(hung, until: "UP").contains("UP"))
        hung.signal(SIGHUP)
        XCTAssertEqual(hung.exitStatus(wait: true), .signaled(SIGHUP))
    }

    func testFailuresAreThrown() {
        XCTAssertThrowsError(try VTPTY(executable: "/nonexistent/program", arguments: ["x"], environment: [],
                                       workingDirectory: nil, size: VTPTYSize(rows: 2, columns: 2))) { error in
            XCTAssertEqual((error as? VTPTY.Failure)?.code, ENOENT)
        }
        // A folder that is not there: reported, the child reaped.
        XCTAssertThrowsError(try shell("true", workingDirectory: "/nonexistent/folder")) { error in
            XCTAssertEqual((error as? VTPTY.Failure)?.call, "spawn")
            XCTAssertEqual((error as? VTPTY.Failure)?.code, ENOENT)
        }
    }

    func testOnlyTheTerminalIsInherited() throws {
        // A descriptor of this process without close-on-exec does not reach the program.
        let open = Darwin.open("/dev/null", O_RDONLY)
        XCTAssertGreaterThan(open, 2)
        defer { close(open) }
        let pty = try shell("/usr/sbin/lsof -a -p $$ -d 0-99 -F fn | tr '\\n' ' '; echo END")
        let output = read(pty, until: "END")
        XCTAssertTrue(output.contains("f0 ") && output.contains("f2 "), output)
        XCTAssertFalse(output.contains(" f3 ") || output.contains(" f\(open) "), "nothing past 2: \(output)")
        XCTAssertEqual(exit(pty), .exited(0))
    }

    func testWaitStatusDecoding() {
        XCTAssertEqual(VTPTY.decode(0), .exited(0))
        XCTAssertEqual(VTPTY.decode(3 << 8), .exited(3))
        XCTAssertEqual(VTPTY.decode(SIGKILL), .signaled(SIGKILL))
        XCTAssertNil(VTPTY.decode(0x7F | (SIGSTOP << 8)), "a stop is not an end")
    }

    func testSignalDoesNotWaitBehindABlockingWait() throws {
        let pty = try VTPTY(executable: "/bin/sleep", arguments: ["sleep", "30"], environment: [],
                            workingDirectory: nil, size: VTPTYSize(rows: 5, columns: 20))
        let ended = expectation(description: "ended")
        DispatchQueue.global().async {
            XCTAssertEqual(pty.exitStatus(wait: true), .signaled(SIGTERM))
            ended.fulfill()
        }
        usleep(200_000) // the waiter is inside waitid
        pty.signal(SIGTERM)
        wait(for: [ended], timeout: 30)
    }

    func testReleasedWhileRunningIsReapedLater() throws {
        var pty: VTPTY? = try VTPTY(executable: "/bin/sh", arguments: ["sh", "-c", "sleep 0.3"], environment: [],
                                    workingDirectory: nil, size: VTPTYSize(rows: 5, columns: 20))
        let pid = pty!.pid
        pty = nil
        // Allow up to 30 s: on a Mac busy with builds (load averages in the hundreds) the reaper can take seconds to run.
        let deadline = Date().addingTimeInterval(30)
        var gone = false
        while Date() < deadline {
            // kill(pid, 0) fails with ESRCH only once the process is reaped (a zombie still exists).
            if kill(pid, 0) != 0, errno == ESRCH { gone = true; break }
            usleep(50_000)
        }
        XCTAssertTrue(gone, "no zombie left behind")
    }

    func testConcurrentWritesStayWhole() throws {
        let pty = try VTPTY(executable: "/bin/sh", arguments: ["sh", "-c", "stty raw -echo; head -c 40000 > /dev/null; echo done"],
                            environment: ["PATH=/usr/bin:/bin"], workingDirectory: nil,
                            size: VTPTYSize(rows: 5, columns: 20))
        usleep(200_000)
        DispatchQueue.concurrentPerform(iterations: 4) { index in
            try? pty.write([UInt8](repeating: UInt8(ascii: "a") + UInt8(index), count: 10_000))
        }
        XCTAssertEqual(exit(pty), .exited(0))
    }
}
#endif
