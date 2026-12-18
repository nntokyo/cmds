@testable import CmdsCore
import Darwin
import XCTest

/// The pty and the shell command line (#1047 stage 3), with /bin/sh as the program (login(1) itself is not run:
/// it would add login records).
final class VTPTYTests: XCTestCase {
    /// Output until `marker` appears (or 10 s pass).
    private func read(_ pty: VTPTY, until marker: String) -> String {
        var output = [UInt8](), buffer = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(10)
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
            ps -o sess= -o tpgid= -p $$; echo END
            """, size: VTPTYSize(rows: 33, columns: 101), environment: ["PATH=/usr/bin:/bin", "VALUE=kept"],
            workingDirectory: folder)
        let output = read(pty, until: "END")
        XCTAssertTrue(output.contains("CTTY"), "the tty is the controlling terminal: \(output)")
        XCTAssertTrue(output.contains("33 101"), output)
        XCTAssertTrue(output.contains("iutf8"), output)
        XCTAssertTrue(output.contains(folder), output)
        XCTAssertTrue(output.contains("v=kept"), output)
        XCTAssertEqual(pty.exitStatus(wait: true), .exited(0))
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
        XCTAssertEqual(pty.exitStatus(wait: true), .exited(0))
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
            XCTAssertEqual((error as? VTPTY.Failure)?.call, "posix_spawn")
        }
    }
}
