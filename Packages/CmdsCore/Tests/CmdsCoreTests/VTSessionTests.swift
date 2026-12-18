@testable import CmdsCore
import Foundation
import XCTest
#if os(macOS)

/// A session end to end (#1047 stage 3): /bin/sh on a pty, its output on the own terminal, keys typed through the
/// key encoder, replies answered by the terminal.
final class VTSessionTests: XCTestCase {
    private func session(_ script: String) throws -> VTSession {
        let pty = try VTPTY(executable: "/bin/sh", arguments: ["sh", "-c", script],
                            environment: ["PATH=/usr/bin:/bin", "LANG=en_US.UTF-8"], workingDirectory: nil,
                            size: VTPTYSize(rows: 6, columns: 30))
        return VTSession(pty: pty, rows: 6, columns: 30, delegateQueue: DispatchQueue(label: "test.delegate"))
    }

    private func waitForScreen(_ session: VTSession, _ text: String, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if session.withTerminal({ $0.screen.text.contains(text) }) { return }
            usleep(20_000)
        }
        XCTFail("not on screen: \(text)\n\(session.withTerminal { $0.screen.text })", file: file, line: line)
    }

    private func type(_ session: VTSession, _ text: String) {
        for scalar in text.unicodeScalars {
            let character = Array(String(scalar).utf8)
            session.key(VTKeyEvent(key: scalar == "\r" ? .enter : .unidentified, text: scalar == "\r" ? [] : character,
                                   unshiftedCodepoint: scalar.value))
        }
    }

    func testTypingAndOutputGoThroughTheEngine() throws {
        let session = try session("printf 'name? '; read answer; printf '\\033[1;31m%s\\033[0m done\\n' \"$answer\"; sleep 1")
        let exited = expectation(description: "exit")
        session.onExit = { status in
            XCTAssertEqual(status, .exited(0))
            exited.fulfill()
        }
        session.start()
        waitForScreen(session, "name?")
        type(session, "日本 ok\r")
        waitForScreen(session, "日本 ok done")
        let styled = session.withTerminal { $0.screen.styledRows() }
        XCTAssertTrue(styled.contains { row in row.text.contains("日本 ok done") && !row.runs.isEmpty }, "the red run")
        wait(for: [exited], timeout: 10)
    }

    func testRepliesAreAnsweredAndModesFollowTheProgram() throws {
        // The program asks for the cursor position (DSR 6) and reads the reply from its input.
        let session = try session("""
            stty raw -echo; printf 'ab\\033[6n'; reply=$(dd bs=6 count=1 2>/dev/null | od -An -c | tr -d ' \\\\n');\
            stty sane; printf '\\r\\nreply:%s\\n' "$reply"; printf '\\033[?2004h\\033[?1h'; sleep 2
            """)
        session.start()
        waitForScreen(session, "reply:033[1;3R")
        let modes = session.withTerminal { ($0.bracketedPaste, $0.applicationCursorKeys) }
        XCTAssertTrue(modes.0 && modes.1, "modes set by the program")
        session.close()
    }

    func testCloseEndsTheProgram() throws {
        let session = try session("echo up; sleep 30")
        let exited = expectation(description: "exit")
        session.onExit = { status in
            XCTAssertEqual(status, .signaled(SIGHUP))
            exited.fulfill()
        }
        session.start()
        waitForScreen(session, "up")
        session.close()
        wait(for: [exited], timeout: 10)
    }
}
#endif
