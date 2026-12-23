import XCTest
@testable import CmdsCore

final class VTBehaviourTests: XCTestCase {
    private func behaviour(_ lines: String...) -> VTBehaviour {
        VTUserConfig(VTConfigFile.entries(Array(lines.joined(separator: "\n").utf8))).behaviour
    }

    func testEachKey() {
        func check<T: Equatable>(_ key: String, _ path: KeyPath<VTBehaviour, T>, _ values: [(String, T)], wrong: String = "x",
                                 line: UInt = #line) {
            let standard = VTBehaviour()[keyPath: path]
            for (text, value) in values {
                XCTAssertEqual(behaviour("\(key) = \(text)")[keyPath: path], value, "\(key) = \(text)", line: line)
                XCTAssertEqual(behaviour("\(key) = \(text)", "\(key) = \(wrong)")[keyPath: path], value, "\(key): wrong", line: line)
                // After another value, so that one not known at all is seen.
                let other = values.first { $0.1 != value } ?? (wrong, standard)
                XCTAssertEqual(behaviour("\(key) = \(other.0)", "\(key) = \(text)")[keyPath: path], value, "\(key) = \(text) after \(other.0)", line: line)
                XCTAssertEqual(behaviour("\(key) = \(text)", "\(key) =")[keyPath: path], standard, "\(key): empty", line: line)
            }
            XCTAssertTrue(values.contains { $0.1 != standard }, "\(key): only the default is tested", line: line)
        }
        check("cursor-click-to-move", \.clickMovesCursor, [("false", false), ("true", true)])
        check("mouse-reporting", \.reportsMouse, [("false", false)])
        check("mouse-shift-capture", \.shiftCapture, [("true", .yes), ("false", .no), ("always", .always), ("never", .never)])
        check("mouse-hide-while-typing", \.hidesPointerWhileTyping, [("true", true)])
        check("middle-click-action", \.middleClickPastes, [("clipboard-paste", true), ("primary-paste", false), ("ignore", false)])
        check("right-click-action", \.rightClick, [("ignore", .ignore), ("paste", .paste), ("copy", .copy), ("copy-or-paste", .copyOrPaste),
                                                   ("context-menu", .menu)])
        check("click-repeat-interval", \.clickInterval, [("250", 0.25), ("0", nil)], wrong: "-1")
        check("selection-clear-on-typing", \.typingClearsSelection, [("false", false)])
        check("selection-clear-on-copy", \.copyClearsSelection, [("true", true)])
        check("copy-on-select", \.selectionCopies, [("true", true), ("clipboard", true), ("both", true), ("false", false), ("none", false),
                                                    ("primary", false)])
        check("selection-word-chars", \.wordBoundaries, [(#"" \t;│\u{3001}""#, ["\u{0}", " ", "\t", ";", "│", "、"])], wrong: #"\q"#)
        check("scroll-to-bottom", \.typingScrollsDown, [("no-keystroke", false), ("false", false), ("output, no-keystroke", false),
                                                       ("no-output", true)])
        check("clipboard-read", \.clipboardRead, [("allow", .allow), ("deny", .deny), ("ask", .ask)])
        check("clipboard-write", \.clipboardWrite, [("ask", .ask), ("deny", .deny), ("allow", .allow)])
        check("clipboard-trim-trailing-spaces", \.copyTrims, [("false", false)])
        check("clipboard-paste-protection", \.asksBeforePaste, [("false", false)])
        check("clipboard-paste-bracketed-safe", \.trustsBracketedPaste, [("false", false)])
        check("link-url", \.findsLinks, [("false", false)])
        check("link-osc8", \.followsLinks, [("false", false)])
        check("mouse-scroll-multiplier", \.precisionMultiplier, [("2", 2), ("precision:0.5", 0.5), ("discrete:5, precision:6", 6), ("0", 0.01),
                                                                 ("99999", 10_000)], wrong: "precision:3,x:1")
        check("mouse-scroll-multiplier", \.discreteMultiplier, [("2", 2), ("discrete:5", 5), ("precision:7,discrete:8", 8)], wrong: "nan")
        XCTAssertEqual(behaviour("mouse-scroll-multiplier = discrete:5", "mouse-scroll-multiplier = precision:2").discreteMultiplier, 5)
    }

    private func terminal(_ bytes: String, rows: Int = 5, columns: Int = 20) -> VTTerminal {
        var terminal = VTTerminal(rows: rows, columns: columns, scrollbackLimit: 100)
        _ = terminal.feed(Array(bytes.utf8))
        return terminal
    }

    func testShift() {
        // The program's wish, the user's setting, the result.
        let cases: [(String, VTBehaviour.ShiftCapture, Bool)] = [
            ("", .no, false), ("", .yes, true), ("", .always, true), ("", .never, false),
            ("\u{1B}[>1s", .no, true), ("\u{1B}[>1s", .never, false), ("\u{1B}[>s", .yes, false), ("\u{1B}[>0s", .yes, false),
            ("\u{1B}[>0s", .always, true), ("\u{1B}[>1s\u{1B}[>2s", .no, true), ("\u{1B}[>1s\u{1B}[>0;1s", .no, true),
            ("\u{1B}[>1s\u{1B}c", .no, false), ("\u{1B}[>0s\u{1B}c", .yes, true), ("\u{1B}[1 s", .no, false),
        ]
        for (bytes, setting, result) in cases {
            var terminal = VTTerminal(rows: 2, columns: 5, scrollbackLimit: 0)
            terminal.behaviour.shiftCapture = setting
            _ = terminal.feed(Array(bytes.utf8))
            XCTAssertEqual(terminal.capturesShift, result, "\(bytes.debugDescription) \(setting)")
            XCTAssertEqual(terminal.behaviour.shiftCapture, setting)
        }
    }

    func testMouseReportsAndPastes() {
        var terminal = terminal("\u{1B}[?1000h")
        XCTAssertTrue(terminal.reportsMouse)
        terminal.behaviour.reportsMouse = false
        XCTAssertFalse(terminal.reportsMouse)

        let line = Array("ls\n".utf8), end = Array("\u{1B}[201~".utf8)
        XCTAssertFalse(terminal.isSafeToPaste(line))
        _ = terminal.feed(Array("\u{1B}[?2004h".utf8))
        XCTAssertTrue(terminal.isSafeToPaste(line))
        XCTAssertFalse(terminal.isSafeToPaste(end))
        terminal.behaviour.trustsBracketedPaste = false
        XCTAssertFalse(terminal.isSafeToPaste(line))
        XCTAssertTrue(terminal.isSafeToPaste(Array("ls".utf8)))
        terminal.behaviour.asksBeforePaste = false
        XCTAssertTrue(terminal.isSafeToPaste(end))
    }

    func testLinksInTheText() {
        var terminal = terminal("https://a.example \u{1B}]8;;https://b.example\u{7}b\u{1B}]8;;\u{7}")
        XCTAssertEqual(terminal.link(at: .init(row: 0, column: 3))?.text, "https://a.example")
        terminal.behaviour.findsLinks = false
        XCTAssertNil(terminal.link(at: .init(row: 0, column: 3)))
        XCTAssertEqual(terminal.link(at: .init(row: 0, column: 18))?.text, "https://b.example")
        terminal.behaviour.followsLinks = false
        XCTAssertNil(terminal.link(at: .init(row: 0, column: 18)))
    }

    // MARK: Clicks in the command line

    private let prompt = "\u{1B}]133;A;cl=line\u{7}> \u{1B}]133;B\u{7}"

    /// Steps for a click: right positive, left negative, nil: the click is not the shell's.
    private func steps(_ terminal: VTTerminal, _ row: Int, _ column: Int) -> Int? {
        terminal.screen.promptClick(at: .init(row: row, column: column), applicationCursorKeys: false).map {
            let text = String(decoding: $0, as: UTF8.self), right = text.components(separatedBy: "\u{1B}[C").count - 1
            let left = text.components(separatedBy: "\u{1B}[D").count - 1
            XCTAssertEqual(text.utf8.count, (left + right) * 3)
            XCTAssertTrue(left == 0 || right == 0)
            return right - left
        }
    }

    /// The tests of `Screen.promptClickMove`.
    func testStepsOnOneLine() {
        let start = terminal(prompt + "hello\u{1B}[1;3H")
        XCTAssertEqual(steps(start, 0, 4), 2)
        XCTAssertEqual(steps(start, 0, 2), 0)
        XCTAssertEqual(steps(start, 0, 12), 5, "past the end: after the last character")
        XCTAssertEqual(steps(start, 3, 1), 5)
        XCTAssertEqual(steps(start, 0, 0), 0)
        let end = terminal(prompt + "hello")
        XCTAssertEqual(steps(end, 0, 3), -4)
        XCTAssertEqual(steps(end, 0, 0), -5)
        XCTAssertEqual(steps(end, 0, 10), 0)
        // What is not typed is no step.
        let gap = "\u{1B}]133;P\u{7}--\u{1B}]133;B\u{7}"
        XCTAssertEqual(steps(terminal(prompt + "ab\(gap)cd\u{1B}[1;3H"), 0, 7), 3)
        XCTAssertEqual(steps(terminal(prompt + "ab\(gap)cd"), 0, 2), -4)
        XCTAssertEqual(steps(terminal(prompt + "ab\(gap)cd"), 0, 4), -2, "before the gap: libghostty goes to the start")
        // Not where the shell takes no keys.
        XCTAssertEqual(steps(terminal(prompt + "hello\u{1B}]133;C\u{7}\u{1B}[1;1H"), 0, 4), 0)
        XCTAssertEqual(steps(terminal(prompt + "hello\u{1B}]133;C\u{7}\u{1B}[1;3H"), 0, 4), 2)
        let history = "1\r\n2\r\n3\r\n4\r\n5\r\n"
        XCTAssertEqual(steps(terminal(history + prompt + "hello", rows: 3), 5, 3), -4)
    }

    func testWideCharactersAreOneStep() {
        let text = prompt + "a日本語b"
        XCTAssertEqual(steps(terminal(text), 0, 3), -4)
        XCTAssertEqual(steps(terminal(text), 0, 4), -4, "its right half")
        XCTAssertEqual(steps(terminal(text + "\u{1B}[1;3H"), 0, 7), 3)
        XCTAssertEqual(steps(terminal(text + "\u{1B}[1;3H"), 0, 8), 3)
        XCTAssertEqual(steps(terminal(text + "\u{1B}[1;4H"), 0, 4), 0, "on the character the cursor is on")
    }

    func testStepsOverLines() {
        // Ten columns: "> abcdefgh", "ijkl".
        let wrapped = prompt + "abcdefghijkl"
        XCTAssertEqual(steps(terminal(wrapped, columns: 10), 0, 2), -12)
        XCTAssertEqual(steps(terminal(wrapped, columns: 10), 1, 1), -3)
        XCTAssertEqual(steps(terminal(wrapped + "\u{1B}[1;3H", columns: 10), 1, 1), 9)
        XCTAssertEqual(steps(terminal(wrapped + "\r\u{1B}]133;P\u{7}\u{1B}[1;3H", columns: 10), 1, 1), 7, "another prompt")
        XCTAssertEqual(steps(terminal(prompt + "abcdefg日", columns: 10), 0, 2), -8, "a wide character that did not fit")
        XCTAssertEqual(steps(terminal(prompt + "abcdefg日x\u{1B}[1;3H", columns: 10), 1, 0), 7)
        // Another line is not reached.
        let two = prompt + "ab\r\n\u{1B}]133;P;k=c\u{7}\u{1B}]133;B\u{7}cdef"
        XCTAssertEqual(steps(terminal(two), 0, 2), -4)
        XCTAssertEqual(steps(terminal(two + "\u{1B}[1;3H"), 1, 2), 2)
    }

    func testWhenTheShellGetsTheClick() {
        XCTAssertNil(steps(terminal("> \u{1B}]133;A\u{7}\u{1B}]133;B\u{7}ab"), 1, 0), "it does not ask for clicks")
        XCTAssertNil(steps(terminal("out\r\n" + prompt + "ab"), 0, 1), "above the prompt")
        XCTAssertNil(steps(terminal(prompt + "ab\r\n\u{1B}]133;C\u{7}out"), 1, 1), "a command runs")
        XCTAssertNil(steps(terminal(prompt + "ab\u{1B}[?1049h"), 0, 1), "alternate screen")
        XCTAssertNil(steps(terminal(prompt + "ab\u{1B}c\u{1B}]133;A\u{7}\u{1B}]133;B\u{7}ab"), 0, 1), "RIS")
        XCTAssertNil(steps(terminal(prompt + "ab"), 9, 1), "not on the screen")
        let plain = "\u{1B}]133;A\u{7}\u{1B}]133;B\u{7}ab"
        XCTAssertNil(steps(terminal("\u{1B}[?1049h\u{1B}]133;A;cl=line\u{7}\u{1B}[?1049l" + plain), 0, 0), "asked for on the other screen")
        XCTAssertEqual(steps(terminal("\u{1B}]133;N;cl=line\u{7}" + plain), 0, 0), -2, "asked for once")
        XCTAssertEqual(terminal(prompt + "ab").screen.promptClick(at: .init(row: 0, column: 3), applicationCursorKeys: true), Array("\u{1B}OD".utf8))
    }

    func testTheClickItself() {
        func click(_ options: String, _ row: Int, _ column: Int) -> String? {
            let lines = "1\r\n2\r\n3\r\n4\r\n5\r\n"
            // Rows 5 to 7 are shown: "6", the prompt, its second line.
            return terminal(lines + "6\u{1B}]133;A;\(options)\u{7}> \u{1B}]133;B\u{7}ab\r\n\u{1B}]133;P;k=c\u{7}", rows: 3).screen
                .promptClick(at: .init(row: row, column: column), applicationCursorKeys: false).map { String(decoding: $0, as: UTF8.self) }
        }
        XCTAssertEqual(click("click_events=1", 6, 3), "\u{1B}[<0;4;2M")
        XCTAssertEqual(click("click_events=2", 6, 3), "\u{1B}[<0;4;1M")
        XCTAssertEqual(click("click_events=2", 7, 0), "\u{1B}[<0;1;2M")
        XCTAssertEqual(click("cl=line;click_events=1", 7, 0), "\u{1B}[<0;1;3M", "also below")
        XCTAssertEqual(click("click_events=0;cl=m", 6, 3)?.contains("<"), false)
        XCTAssertNil(click("click_events=1", 5, 3))
        XCTAssertNil(click("click_events=3;cl=x", 6, 3))
    }
}

#if os(macOS)
final class VTSessionBehaviourTests: XCTestCase {
    private func session(_ output: String, _ config: String) throws -> VTSession {
        let pty = try VTPTY(executable: "/bin/sh", arguments: ["sh", "-c", "stty raw -echo; printf '\(output)'; exec cat -v"],
                            environment: ["PATH=/usr/bin:/bin"], workingDirectory: nil, size: VTPTYSize(rows: 4, columns: 20))
        let session = VTSession(pty: pty, rows: 4, columns: 20, delegateQueue: DispatchQueue(label: "test.behaviour"))
        session.configure(VTUserConfig(VTConfigFile.entries(Array(config.utf8))), isDark: true)
        session.start()
        return session
    }

    private func wait(_ session: VTSession, for text: String, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if session.withTerminal({ $0.screen.text.contains(text) }) { return }
            usleep(20_000)
        }
        XCTFail("not on screen: \(text)", line: line)
    }

    func testClicksAndCopies() throws {
        let output = "\\033[?1000ha-b  \\r\\n\\033]133;A;cl=line\\007> \\033]133;B\\007ab ready"
        let session = try session(output, "selection-word-chars = -\nclipboard-trim-trailing-spaces = false")
        defer { session.close() }
        wait(session, for: "ready")
        XCTAssertTrue(session.reportsMouse(shift: false))
        XCTAssertFalse(session.reportsMouse(shift: true))
        XCTAssertTrue(session.shiftOverridesMouse)
        XCTAssertEqual(session.wheelTarget, .program)
        XCTAssertTrue(session.selectWordUnlessSelected(viewport: .init(row: 0, column: 2)))
        XCTAssertEqual(session.selectionText(), "b  ")
        XCTAssertFalse(session.promptClick(viewport: .init(row: 1, column: 2)), "with a selection")
        session.clearSelection()
        XCTAssertFalse(session.promptClick(viewport: .init(row: 0, column: 1)))
        XCTAssertTrue(session.promptClick(viewport: .init(row: 1, column: 8)))
        wait(session, for: "ready^[[D^[[D")

        session.configure(VTUserConfig(VTConfigFile.entries(Array("cursor-click-to-move = false\nmouse-reporting = false".utf8))), isDark: true)
        XCTAssertFalse(session.promptClick(viewport: .init(row: 1, column: 2)))
        XCTAssertFalse(session.reportsMouse(shift: false))
        XCTAssertEqual(session.wheelTarget, .viewport)
    }

    func testInAProgramThatWantsShift() throws {
        let session = try session("1\\r\\n2\\r\\n3\\r\\na-b c\\r\\n\\033]133;A;cl=line\\007> \\033]133;B\\007\\033[?1000h\\033[>1sready", "selection-word-chars = -")
        defer { session.close() }
        wait(session, for: "ready")
        XCTAssertTrue(session.reportsMouse(shift: true))
        XCTAssertFalse(session.shiftOverridesMouse)
        // Row 4 of the screen is the last of the four shown.
        XCTAssertFalse(session.promptClick(viewport: .init(row: 2, column: 1)))
        XCTAssertTrue(session.promptClick(viewport: .init(row: 3, column: 6)))
        wait(session, for: "ready^[[D")

        var gesture = VTSelectionGesture()
        for time in [1.0, 1.1] {
            session.selectionPress(&gesture, viewport: .init(row: 2, column: 2), time: time, x: 25, y: 25, maxDistance: 10, repeatInterval: 0.5)
            session.selectionRelease(&gesture, viewport: .init(row: 2, column: 2))
        }
        XCTAssertEqual(session.selectionText(), "b c")

        let editor = try self.session("\\033[?1049h\\033[?1000hready", "mouse-reporting = false")
        defer { editor.close() }
        wait(editor, for: "ready")
        XCTAssertEqual(editor.wheelTarget, .cursorKeys)
    }
}
#endif
