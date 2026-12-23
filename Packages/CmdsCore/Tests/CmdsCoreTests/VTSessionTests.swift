@testable import CmdsCore
import Foundation
import XCTest
#if os(macOS)

/// A session end to end (#1047 stage 3): /bin/sh on a pty, its output on the own terminal, keys typed through the
/// key encoder, replies answered by the terminal.
final class VTSessionTests: XCTestCase {
    private func session(_ script: String, queue: DispatchQueue = .init(label: "test.delegate"),
                         scrollbackLimit: Int = 10_000) throws -> VTSession {
        let pty = try VTPTY(executable: "/bin/sh", arguments: ["sh", "-c", script],
                            environment: ["PATH=/usr/bin:/bin", "LANG=en_US.UTF-8"], workingDirectory: nil,
                            size: VTPTYSize(rows: 6, columns: 30))
        return VTSession(pty: pty, rows: 6, columns: 30, scrollbackLimit: scrollbackLimit, delegateQueue: queue)
    }

    /// A program that sets mode 2026 and never unsets it holds the screen for a second.
    func testSynchronizedOutputEnds() throws {
        let session = try session("printf '\\033[?2026hheld'; sleep 5")
        defer { session.close() }
        session.start()
        waitForScreen(session, "held")
        XCTAssertTrue(session.withTerminal(\.synchronizedOutput))
        let shown = expectation(description: "shown again")
        session.onOutput = { if !session.withTerminal(\.synchronizedOutput) { shown.fulfill() } }
        wait(for: [shown], timeout: 4)
    }

    /// With modes 2048 and 1004 the program reads each new size and the focus, but no size it already has.
    func testTheProgramIsToldTheSizeAndTheFocus() throws {
        let session = try session("stty raw -echo; printf '\\033[?2048h\\033[?1004hready'; exec cat -v")
        defer { session.close() }
        session.start()
        waitForScreen(session, "ready")
        session.resize(rows: 6, columns: 120, cellWidth: 9, cellHeight: 18)
        session.resize(rows: 6, columns: 120, cellWidth: 9, cellHeight: 18)
        session.focus(true)
        session.resize(rows: 6, columns: 120, cellWidth: 10, cellHeight: 20)
        session.focus(false)
        waitForScreen(session, "^[[48;6;120;108;1080t^[[I^[[48;6;120;120;1200t^[[O")
        session.resize(rows: 5, columns: 120, cellWidth: 10, cellHeight: 20)
        waitForScreen(session, "^[[O^[[48;5;120;100;1200t")
        session.resize(rows: 5, columns: 119, cellWidth: 10, cellHeight: 20)
        waitForScreen(session, "^[[48;5;119;100;1190t")
    }

    /// With mode 2033 the program reads when the view hides and shows again, once each.
    func testTheProgramIsToldWhetherTheViewShows() throws {
        let session = try session("stty raw -echo; printf '\\033[?2033hready'; exec cat -v")
        defer { session.close() }
        session.resize(rows: 6, columns: 120)
        session.start()
        waitForScreen(session, "ready^[[?999;1n")
        session.show(true)
        session.show(false)
        session.show(false)
        session.show(true)
        waitForScreen(session, "ready^[[?999;1n^[[?999;2n^[[?999;1n")
        // Without the mode it is told nothing.
        let other = try self.session("stty raw -echo; printf ready; exec cat -v")
        defer { other.close() }
        other.start()
        waitForScreen(other, "ready")
        other.show(false)
        other.send(Array("x".utf8))
        waitForScreen(other, "readyx")
        XCTAssertFalse(other.withTerminal(\.isVisible))
    }

    /// Another number each time output came, the time of it; a new size changes nothing.
    func testTheOutputStamp() throws {
        let before = UInt64(Date().timeIntervalSince1970) * 1_000_000_000
        let session = try session("stty raw -echo; printf ready; exec cat -v")
        defer { session.close() }
        XCTAssertEqual(session.outputStamp, 0)
        session.start()
        waitForScreen(session, "ready")
        let first = session.outputStamp
        XCTAssertGreaterThanOrEqual(first, before)
        XCTAssertLessThan(first, before + 60_000_000_000)
        session.resize(rows: 6, columns: 40)
        XCTAssertEqual(session.outputStamp, first)
        session.send(Array("x".utf8))
        waitForScreen(session, "readyx")
        XCTAssertGreaterThan(session.outputStamp, first)
        XCTAssertEqual(VTSession.stamp(after: 100, now: 50), 101, "the clock was set back")
        XCTAssertEqual(VTSession.stamp(after: 100, now: 150), 150)
    }

    /// Mode 5522: a program that wants it is told of a paste; others get the text, line breaks only with a question or in brackets.
    func testPastes() throws {
        let paste = VTClipboardPaste(changeCount: 1, program: nil)
        let session = try session("stty raw -echo; printf '\\033[?5522h\\033[?2004hready'; exec cat -v")
        defer { session.close() }
        session.resize(rows: 6, columns: 200)
        session.start()
        waitForScreen(session, "ready")
        XCTAssertTrue(session.paste("a\nb", ifSafe: true))
        waitForScreen(session, "ready^[[200~a")
        XCTAssertFalse(session.paste("a\u{1B}[201~", ifSafe: true))
        XCTAssertTrue(session.reportsPastes)
        XCTAssertTrue(session.reportPaste(["text/plain"], paste))
        waitForScreen(session, "^[]5522;type=read:status=OK:pw=")

        let other = try self.session("stty raw -echo; printf ready; exec cat -v")
        defer { other.close() }
        other.start()
        waitForScreen(other, "ready")
        XCTAssertFalse(other.reportPaste(["text/plain"], paste))
        XCTAssertTrue(other.withTerminal { $0.clipboard.passwords.isEmpty })
        XCTAssertFalse(other.paste("a\nb", ifSafe: true))
        XCTAssertTrue(other.paste("safe", ifSafe: true))
        other.paste("c\nd")
        waitForScreen(other, "readysafec^Md")
    }

    /// The focus the view had before the program asked, and no size without mode 2048.
    func testTheFocusIsKnownBeforeTheProgramAsks() throws {
        let session = try session("stty raw -echo; printf '\\033[?1004hready'; exec cat -v")
        defer { session.close() }
        session.focus(true)
        session.start()
        waitForScreen(session, "ready^[[I")
        session.resize(rows: 6, columns: 60, cellWidth: 9, cellHeight: 18)
        session.focus(false)
        waitForScreen(session, "ready^[[I^[[O")
    }

    /// The second is counted from the last time the program set the mode.
    func testSynchronizedOutputSetAgain() throws {
        let session = try session("printf '\\033[?2026hheld'; sleep 0.7; printf '\\033[?2026h'; sleep 5")
        defer { session.close() }
        session.start()
        waitForScreen(session, "held")
        let start = Date(), shown = expectation(description: "shown again")
        shown.assertForOverFulfill = false
        session.onOutput = { if !session.withTerminal(\.synchronizedOutput) { shown.fulfill() } }
        wait(for: [shown], timeout: 5)
        XCTAssertGreaterThan(Date().timeIntervalSince(start), 1.3)
    }

    /// Whoever holds the lock most of the time still lets the others in.
    func testAFloodOfOutputLetsOthersIn() {
        let lock = VTSessionLock(), done = DispatchSemaphore(value: 0)
        let stop = UnsafeMutablePointer<Bool>.allocate(capacity: 1)
        stop.initialize(to: false)
        defer { stop.deallocate() }
        Thread.detachNewThread {
            var stops = false
            while !stops { lock.withLockAfterOthers { usleep(2_000); stops = stop.pointee } }
            done.signal()
        }
        usleep(20_000)
        let start = Date()
        for _ in 0..<100 { lock.withLock {} }
        // Each waits for one or two of the 2 ms the other holds it.
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        lock.withLock { stop.pointee = true }
        done.wait()
    }

    /// Every event is delivered once and in order, and `onOutput` after the last output, though calls are gathered.
    func testEventsDuringAFlood() throws {
        let queue = DispatchQueue(label: "test.delegate")
        let session = try session("i=0; while [ $i -lt 3000 ]; do i=$((i+1)); printf '\\033]0;%d\\007' $i; done; printf end",
                                  queue: queue)
        defer { session.close() }
        let ended = expectation(description: "the last output")
        ended.assertForOverFulfill = false
        var titles: [String] = [], calls = 0
        session.onEvents = { for case .title(let title) in $0 { titles.append(title) } }
        session.onOutput = {
            calls += 1
            if session.withTerminal({ $0.screen.text.contains("end") }) { ended.fulfill() }
        }
        // The queue is busy meanwhile: all the output becomes one call.
        queue.suspend()
        session.start()
        for _ in 0..<1000 where !session.withTerminal({ $0.screen.text.contains("end") }) { usleep(10_000) }
        queue.resume()
        wait(for: [ended], timeout: 10)
        XCTAssertEqual(titles, (1...3000).map(String.init))
        XCTAssertEqual(calls, 1)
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
        // The program asks for the cursor position (DSR 6) and reads the reply from its input; the modes come
        // before the line the test waits for.
        let session = try session("""
            stty raw -echo; printf 'ab\\033[6n'; reply=$(dd bs=1 count=6 2>/dev/null | od -An -c | tr -d ' \\n');\
            stty sane; printf '\\033[?2004h\\033[?1h\\r\\nreply:%s\\n' "$reply"; sleep 2
            """)
        let exited = expectation(description: "exit")
        session.onExit = { _ in exited.fulfill() }
        session.start()
        waitForScreen(session, "reply:033[1;3R")
        let modes = session.withTerminal { ($0.bracketedPaste, $0.applicationCursorKeys) }
        XCTAssertTrue(modes.0 && modes.1, "modes set by the program")
        session.close()
        wait(for: [exited], timeout: 10)
    }

    /// The user's config reaches the program: its colours when it asks, the appearance when it wants to be told, once.
    func testTheConfigReachesTheProgram() throws {
        let session = try session("stty -echo raw; printf '\\033[?2031hready'; dd bs=1 count=10 2>/dev/null | od -An -tx1 | tr -d ' \\n'")
        defer { session.close() }
        session.start()
        waitForScreen(session, "ready")
        var config = VTUserConfig()
        config.colorReplies = .narrow
        config.cursorBlinks = false
        config.cursorStyle = .bar
        let dark = session.withTerminal(\.isDark)
        session.configure(config, isDark: !dark)
        session.configure(config, isDark: !dark)
        config.fontSize = 20
        session.configure(config, isDark: !dark)
        XCTAssertTrue(session.send(Array("x".utf8)))
        // CSI ? 997 ; 1 n for dark, 2 for light; then the x.
        waitForScreen(session, dark ? "3b326e78" : "3b316e78")
        XCTAssertEqual(session.withTerminal(\.colorReplies), .narrow)
        XCTAssertEqual(session.withTerminal(\.cursorBlinkDefault), false)
        XCTAssertEqual(session.withTerminal(\.cursorStyleDefault), .bar)
        XCTAssertEqual(session.withTerminal(\.isDark), !dark)
    }

    func testRepliesFlowWhileTheProgramIsNotReading() throws {
        // Thousands of queries before the program reads any reply: more than the tty's input holds. Replies wait on
        // the write queue, the output keeps being read, and the program gets to its end.
        let session = try session("""
            stty raw -echo; i=0; while [ $i -lt 3000 ]; do printf '\\033[6n'; i=$((i+1)); done;\
            printf 'flood done'; cat </dev/tty >/dev/null & sleep 1; kill $!; stty sane
            """)
        let exited = expectation(description: "exit")
        session.onExit = { status in
            XCTAssertEqual(status, .exited(0))
            exited.fulfill()
        }
        session.start()
        waitForScreen(session, "flood done")
        wait(for: [exited], timeout: 15)
    }

    func testTheEndIsReportedWhileABackgroundProgramKeepsTheTty() throws {
        // The tty stays open (no EOF) while `sleep` runs; the end of the program itself is still reported.
        let session = try session("echo bye; sleep 20 & exit 3")
        let exited = expectation(description: "exit")
        session.onExit = { status in
            XCTAssertEqual(status, .exited(3))
            exited.fulfill()
        }
        session.start()
        wait(for: [exited], timeout: 5)
        XCTAssertTrue(session.withTerminal { $0.screen.text.contains("bye") }, "output before the end is shown first")
        // The background sleep shares the program's process group.
        killpg(session.pty.pid, SIGKILL)
    }

    /// macOS tells the end once, maybe before the program can be reaped (#1213). Here it is told while the program
    /// surely still runs, and nothing else watches it (the session is not started).
    func testAnEndToldTooEarlyIsNotLost() throws {
        let session = try session("sleep 30"), exited = expectation(description: "exited")
        session.onExit = { status in
            XCTAssertEqual(status, .signaled(SIGTERM))
            exited.fulfill()
        }
        session.parseQueue.sync { session.exitTold() }
        session.pty.signal(SIGTERM)
        withExtendedLifetime(session) { wait(for: [exited], timeout: 30) }
    }

    /// The same with output: an ending program waits until it is read, on the queue that was told.
    func testAnEndToldTooEarlyDoesNotStopTheReading() throws {
        let session = try session("read x; echo bye; exit 3"), exited = expectation(description: "exited")
        session.onExit = { status in
            XCTAssertEqual(status, .exited(3))
            exited.fulfill()
        }
        session.start()
        let told = DispatchSemaphore(value: 0)
        session.parseQueue.async { told.signal(); session.exitTold() }
        told.wait()
        XCTAssertTrue(session.send([0x0A]))
        wait(for: [exited], timeout: 30)
        XCTAssertTrue(session.withTerminal { $0.screen.text.contains("bye") }, "its output is shown first")
    }

    /// Nothing is lost or out of order, and the exit is told after the last of it: line by line (small pieces, parsed as
    /// they are read) and through cat, which writes in large blocks (full pieces: reading runs ahead of parsing).
    func testAFloodIsWholeAndParsedBeforeTheExit() throws {
        for (script, lines) in [("/usr/bin/seq 1 5000; printf last", 5000), ("/usr/bin/seq 1 60000 | /bin/cat; printf last", 60_000)] {
            let session = try session(script, scrollbackLimit: 70_000), exited = expectation(description: "exited")
            session.onExit = { _ in exited.fulfill() }
            session.start()
            wait(for: [exited], timeout: 60)
            let shown = session.withTerminal { $0.screen.scrollback.map(\.text) + $0.screen.text.split(separator: "\n").map(String.init) }
            XCTAssertEqual(shown.count, lines + 1, script)
            XCTAssertTrue(shown == (1...lines).map(String.init) + ["last"], script)
        }
    }

    /// Output that ends with a full piece, then silence: the reader does not wait in read(), so the session can go.
    func testAFullPieceThenSilenceDoesNotHoldTheReader() throws {
        weak var released: VTSession?
        func wait(until done: () -> Bool) {
            let deadline = Date().addingTimeInterval(20)
            while !done(), Date() < deadline { usleep(5_000) }
        }
        try autoreleasepool {
            let session = try session("printf '%01024d' 0; exec /bin/sleep 60")
            released = session
            // All of it is in the pty before the first read (TIOCOUTQ, a macro Swift does not import).
            var queued: Int32 = 0
            wait { ioctl(session.pty.masterFD, 0x4004_7473, &queued) != 0 || queued >= 1024 }
            XCTAssertEqual(queued, 1024)
            session.start()
            func shown() -> Int { session.scrollbackText(maxLines: 100).filter { $0 == "0" }.count }
            wait { shown() >= 1024 }
            XCTAssertEqual(shown(), 1024)
            // No close(): the hangup would end the program and free a reader stuck in read().
        }
        wait { released == nil }
        XCTAssertNil(released, "the reader is stuck in read()")
    }

    /// Letting go of a session in the middle of a flood ends it: the reader does not wait for a parser that is gone.
    func testReleasedDuringAFlood() throws {
        weak var released: VTSession?
        try autoreleasepool {
            let session = try session("exec /usr/bin/yes 0123456789")
            released = session
            session.start()
            waitForScreen(session, "0123456789")
            session.close()
        }
        let start = Date()
        while released != nil, Date().timeIntervalSince(start) < 20 { usleep(10_000) }
        XCTAssertNil(released)
    }

    /// The parser is called for the first piece only, again after it took all; nothing taken comes back.
    func testArrivedOutputCallsTheParserOncePerTake() {
        let arrived = VTArrivedOutput()
        var parsed: [UInt8] = [9]
        XCTAssertTrue(arrived.append([1]))
        XCTAssertFalse(arrived.append([2]))
        arrived.take(into: &parsed)
        XCTAssertEqual(parsed, [1, 2])
        XCTAssertTrue(arrived.append([3]))
        arrived.take(into: &parsed)
        XCTAssertEqual(parsed, [3])
        arrived.take(into: &parsed)
        XCTAssertEqual(parsed, [])
    }

    func testArrivedOutputKeepsItsOrderAndWaitsWhenFull() {
        let arrived = VTArrivedOutput(), piece = 1000, pieces = 2000, appended = DispatchSemaphore(value: 0)
        DispatchQueue(label: "test.reader").async {
            for i in 0..<pieces { _ = arrived.append([UInt8](repeating: UInt8(i % 251), count: piece)[...]) }
            appended.signal()
        }
        XCTAssertEqual(appended.wait(timeout: .now() + 0.3), .timedOut, "it waits for room")
        var parsed: [UInt8] = [], all: [UInt8] = []
        let start = Date()
        while all.count < piece * pieces, Date().timeIntervalSince(start) < 20 {
            arrived.take(into: &parsed)
            XCTAssertLessThan(parsed.count, VTArrivedOutput.limit + piece)
            all += parsed
        }
        XCTAssertEqual(appended.wait(timeout: .now() + 5), .success)
        XCTAssertTrue(all == (0..<pieces).flatMap { [UInt8](repeating: UInt8($0 % 251), count: piece) })
    }

    func testStartTwiceAndCallbacksFromAnyThread() throws {
        let session = try session("echo once; sleep 1")
        let exited = expectation(description: "exit")
        session.start()
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            session.onOutput = {}
            session.onEvents = { _ in }
            session.start()
        }
        session.onExit = { _ in exited.fulfill() }
        waitForScreen(session, "once")
        wait(for: [exited], timeout: 10)
        XCTAssertEqual(session.withTerminal { $0.screen.text.components(separatedBy: "once").count }, 2, "read once")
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
