import XCTest
@testable import CmdsCore

final class VTKeyBindingTests: XCTestCase {
    private let j = UInt32(("j" as Unicode.Scalar).value)

    func testBindingsMatchLibghosttysMacDefaults() {
        XCTAssertEqual(VTKeyBinding.binding(key: .home, mods: [.command], character: 0), .top)
        XCTAssertEqual(VTKeyBinding.binding(key: .end, mods: [.command], character: 0), .bottom)
        XCTAssertEqual(VTKeyBinding.binding(key: .pageUp, mods: [.command], character: 0), .page(up: true))
        XCTAssertEqual(VTKeyBinding.binding(key: .pageDown, mods: [.command], character: 0), .page(up: false))
        XCTAssertEqual(VTKeyBinding.binding(key: .arrowUp, mods: [.command], character: 0), .prompt(-1))
        XCTAssertEqual(VTKeyBinding.binding(key: .arrowUp, mods: [.command, .shift], character: 0), .prompt(-1))
        XCTAssertEqual(VTKeyBinding.binding(key: .arrowDown, mods: [.command], character: 0), .prompt(1))
        XCTAssertEqual(VTKeyBinding.binding(key: .arrowDown, mods: [.command, .shift], character: 0), .prompt(1))
        XCTAssertEqual(VTKeyBinding.binding(key: .keyJ, mods: [.command], character: j), .selection)
        for (letter, binding) in [("k", VTKeyBinding.clear), ("e", .searchSelection)] {
            XCTAssertEqual(VTKeyBinding.binding(key: .unidentified, mods: [.command], character: Unicode.Scalar(letter)!.value), binding)
            XCTAssertEqual(VTKeyBinding.binding(key: .unidentified, mods: [.command, .capsLock],
                                                character: Unicode.Scalar(letter.uppercased())!.value), binding)
            XCTAssertNil(VTKeyBinding.binding(key: .unidentified, mods: [], character: Unicode.Scalar(letter)!.value))
        }
        let sent: [(VTKey, VTKeyMods, String)] = [(.arrowLeft, .command, "\u{1}"), (.arrowRight, .command, "\u{5}"),
                                                  (.backspace, .command, "\u{15}"), (.arrowLeft, .alt, "\u{1B}b"),
                                                  (.arrowRight, .alt, "\u{1B}f")]
        for (key, mods, text) in sent {
            XCTAssertEqual(VTKeyBinding.binding(key: key, mods: mods, character: 0), .send(Array(text.utf8)))
            XCTAssertNil(VTKeyBinding.binding(key: key, mods: mods.union(.shift), character: 0))
        }
        let moves: [(VTKey, VTSelection.Adjustment)] = [(.arrowLeft, .left), (.arrowRight, .right), (.arrowUp, .up), (.arrowDown, .down),
                                                        (.pageUp, .pageUp), (.pageDown, .pageDown), (.home, .home), (.end, .end)]
        for (key, move) in moves {
            XCTAssertEqual(VTKeyBinding.binding(key: key, mods: [.shift], character: 0), .adjust(move))
            XCTAssertNil(VTKeyBinding.binding(key: key, mods: [.shift, .ctrl], character: 0))
        }
        // Lock keys are ignored.
        XCTAssertEqual(VTKeyBinding.binding(key: .home, mods: [.command, .capsLock, .numLock], character: 0), .top)
    }

    func testOtherKeysGoToTheProgram() {
        XCTAssertNil(VTKeyBinding.binding(key: .home, mods: [], character: 0))
        XCTAssertNil(VTKeyBinding.binding(key: .pageUp, mods: [.ctrl], character: 0), "Linux's binding")
        XCTAssertNil(VTKeyBinding.binding(key: .home, mods: [.command, .shift], character: 0))
        XCTAssertNil(VTKeyBinding.binding(key: .arrowUp, mods: [.command, .alt], character: 0))
        XCTAssertNil(VTKeyBinding.binding(key: .arrowUp, mods: [.ctrl, .shift], character: 0), "Linux's binding")
        XCTAssertNil(VTKeyBinding.binding(key: .keyJ, mods: [.command, .shift], character: j))
        // ⌘J goes by the character typed with ⌘: "Dvorak - QWERTY ⌘" gives "j" for the J key, "c" for the C key.
        XCTAssertNil(VTKeyBinding.binding(key: .keyJ, mods: [.command], character: UInt32(("c" as Unicode.Scalar).value)))
        XCTAssertEqual(VTKeyBinding.binding(key: .keyC, mods: [.command], character: j), .selection)
    }
}

/// ⌘K.
final class VTClearTests: XCTestCase {
    private func terminal(_ text: String) -> VTTerminal {
        var terminal = VTTerminal(rows: 4, columns: 10, scrollbackLimit: 100)
        _ = terminal.feed(Array(text.replacingOccurrences(of: "~", with: "\u{1B}").utf8))
        return terminal
    }

    func testARunningProgramKeepsTheCursorsRowAndThoseBelow() {
        // One, two and three in the history, the cursor on the second row of the screen.
        var terminal = terminal("one\r\ntwo\r\nthree\r\nfour\r\nfive\r\nsix\r\nseven~[2;3H")
        terminal.screen.scrollViewport(.top)
        terminal.screen.selection = VTSelection(start: .init(row: 0, column: 0), end: .init(row: 1, column: 1))
        XCTAssertEqual(terminal.screen.clearAll(), false)
        XCTAssertEqual(terminal.screen.viewportText, "five\nsix\nseven\n")
        XCTAssertEqual(terminal.screen.historyRowCount, 0)
        XCTAssertNil(terminal.screen.selection)
        XCTAssertEqual(terminal.screen.removedRows, 4, "three of the history and one of the screen")
        XCTAssertEqual([terminal.screen.cursorRow, terminal.screen.cursorColumn], [0, 2])
        // Again: nothing above it.
        XCTAssertEqual(terminal.screen.clearAll(), false)
        XCTAssertEqual(terminal.screen.viewportText, "five\nsix\nseven\n")
    }

    func testAtAPromptAllGoes() {
        var terminal = terminal("one\r\ntwo\r\nthree\r\nfour\r\n~]133;A~\\$ ~]133;B~\\ls")
        XCTAssertEqual(terminal.screen.clearAll(), true)
        XCTAssertEqual(terminal.screen.viewportText, "\n\n\n")
        XCTAssertEqual(terminal.screen.historyRowCount, 0, "in libghostty the screen of the prompt stays in it")
        // A command that has written nothing yet is no prompt.
        var running = self.terminal("~]133;A~\\$ ~]133;B~\\sleep~]133;C~\\\r\n")
        XCTAssertEqual(running.screen.clearAll(), false)
    }

    func testTheAlternateScreenStays() {
        var terminal = terminal("one~[?1049htwo")
        XCTAssertNil(terminal.screen.clearAll())
        XCTAssertTrue(terminal.screen.viewportText.contains("two"))
    }

    func testImagesGo() {
        for cursor in ["", "\u{1B}[H"] {
            var terminal = terminal("")
            terminal.resize(rows: 4, columns: 10, cellSize: (10, 20))
            _ = terminal.feed(Array("\r\n\u{1B}_Ga=T,i=1,s=1,v=1,q=2;/wAA/w==\u{1B}\\\(cursor)".utf8))
            XCTAssertEqual(terminal.screen.images.placements.count, 1)
            XCTAssertEqual(terminal.screen.clearAll(), false)
            XCTAssertEqual(terminal.screen.images.placements.count, 0)
            XCTAssertEqual(terminal.screen.images.images.count, 0)
        }
    }
}

#if os(macOS)
final class VTSessionKeyBindingTests: XCTestCase {
    /// A session of 4 rows whose program writes `output` (`printf`) and then shows what it is sent.
    private func echo(_ output: String) throws -> VTSession {
        let pty = try VTPTY(executable: "/bin/sh", arguments: ["sh", "-c", "stty raw -echo; printf '\(output)'; exec cat -v"],
                            environment: ["PATH=/usr/bin:/bin"], workingDirectory: nil, size: VTPTYSize(rows: 4, columns: 20))
        let session = VTSession(pty: pty, rows: 4, columns: 20, delegateQueue: DispatchQueue(label: "test.keybindings"))
        session.start()
        return session
    }

    private func wait(_ session: VTSession, for text: String, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if session.withTerminal({ $0.screen.text.contains(text) }) { return }
            usleep(20_000)
        }
        XCTFail("not on screen: \(text)\n\(session.withTerminal { $0.screen.text })", line: line)
    }

    func testWhatTheProgramGets() throws {
        let session = try echo("1\\r\\n2\\r\\n3\\r\\n4\\r\\nready")
        defer { session.close() }
        wait(session, for: "ready")
        XCTAssertTrue(session.perform(.top).changed)
        XCTAssertTrue(session.perform(.send([0x1B, 0x62])) == (true, true, true))
        XCTAssertTrue(session.viewportIsActive)
        wait(session, for: "ready^[b")
        // A running program is not told of ⌘K.
        XCTAssertTrue(session.perform(.clear) == (true, true, false))
        session.send(Array("x".utf8))
        wait(session, for: "ready^[bx")
        XCTAssertEqual(session.visibleText().components(separatedBy: "\n").first, "ready^[bx")

        let shell = try echo("old\\r\\n\\033]133;A\\007ready")
        defer { shell.close() }
        wait(shell, for: "ready")
        XCTAssertTrue(shell.perform(.clear) == (true, true, true))
        wait(shell, for: "^L")
        XCTAssertFalse(shell.scrollbackText(maxLines: 100).contains("old"))

        let editor = try echo("\\033[?1049hready")
        defer { editor.close() }
        wait(editor, for: "ready")
        XCTAssertTrue(editor.perform(.clear) == (false, false, false))
        editor.send(Array("x".utf8))
        wait(editor, for: "readyx")
    }

    func testKeysMoveTheViewport() throws {
        let output = (1...10).map { "line \($0)" }.joined(separator: "\r\n") + "\r\nend"
        let pty = try VTPTY(executable: "/bin/sh", arguments: ["sh", "-c", "printf '%s' \"$1\"; sleep 2", "sh", output],
                            environment: ["PATH=/usr/bin:/bin"], workingDirectory: nil,
                            size: VTPTYSize(rows: 4, columns: 10))
        let session = VTSession(pty: pty, rows: 4, columns: 10, delegateQueue: DispatchQueue(label: "test.keybindings"))
        session.start()
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline, !session.scrollbackText(maxLines: 100).contains("end") { usleep(20_000) }
        defer { session.close() }
        XCTAssertTrue(session.scrollbackText(maxLines: 100).contains("end"))

        XCTAssertTrue(session.perform(.top) == (true, true, false))
        XCTAssertEqual(session.visibleText().components(separatedBy: "\n").first, "line 1")
        XCTAssertTrue(session.perform(.page(up: false)) == (true, true, false))
        XCTAssertEqual(session.visibleText().components(separatedBy: "\n").first, "line 5")
        XCTAssertTrue(session.perform(.page(up: true)) == (true, true, false))
        XCTAssertEqual(session.visibleText().components(separatedBy: "\n").first, "line 1")
        XCTAssertTrue(session.perform(.bottom) == (true, true, false))
        XCTAssertTrue(session.viewportIsActive)
        XCTAssertTrue(session.perform(.bottom) == (true, false, false), "taken even when it does not move")

        XCTAssertTrue(session.perform(.selection) == (false, false, false), "⌘J without a selection goes to the program")
        session.selection = VTSelection(start: .init(row: 2, column: 0), end: .init(row: 3, column: 3))
        XCTAssertTrue(session.perform(.selection) == (true, true, false))
        XCTAssertEqual(session.visibleText().components(separatedBy: "\n").first, "line 3")
        // The end of the selection moves, and stays in sight.
        session.selection = VTSelection(start: .init(row: 2, column: 0), end: .init(row: 2, column: 5))
        for _ in 0..<2 { XCTAssertTrue(session.perform(.adjust(.up)) == (true, true, false)) }
        XCTAssertEqual(session.selection, VTSelection(start: .init(row: 2, column: 0), end: .init(row: 0, column: 5)))
        XCTAssertEqual(session.visibleText().components(separatedBy: "\n").first, "line 1")
        for _ in 0..<4 { XCTAssertTrue(session.perform(.adjust(.down)).taken) }
        XCTAssertEqual(session.visibleText().components(separatedBy: "\n").last, "line 5")
        XCTAssertTrue(session.perform(.adjust(.down)).taken)
        XCTAssertEqual(session.visibleText().components(separatedBy: "\n").last, "line 6")
        session.clearSelection()
        XCTAssertTrue(session.perform(.adjust(.up)) == (false, false, false), "without a selection the key goes to the program")
        // No prompts marked: taken, nothing moves.
        XCTAssertTrue(session.perform(.prompt(-1)) == (true, false, false))
        XCTAssertTrue(session.perform(.searchSelection) == (false, false, false), "the view's")
    }
}
#endif
