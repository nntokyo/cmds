import XCTest
@testable import CmdsCore

/// The defaults, and what a user's `keybind` lines make of them.
final class VTKeybindsTests: XCTestCase {
    private var keybinds = VTKeybinds.standard
    private var sequence = VTKeySequence()

    /// What a key does; `text`: the character it makes, also the one without modifiers.
    private func press(_ key: VTKey, _ mods: VTKeyMods = [], _ text: String = "") -> VTKeySequence.Step {
        sequence.press(VTKeyEvent(key: key, mods: mods, text: Array(text.utf8), unshiftedCodepoint: text.unicodeScalars.first?.value ?? 0),
                       keybinds)
    }

    private func actions(_ key: VTKey, _ mods: VTKeyMods = [], _ text: String = "") -> [VTKeyBinding] {
        guard case .binding(let binding) = press(key, mods, text) else { return [] }
        return binding.actions
    }

    private func bind(_ lines: String...) {
        keybinds = VTKeybinds()
        for line in lines { keybinds.add(line) }
    }

    func testTheDefaults() {
        let keys: [(VTKey, VTKeyMods, String, VTKeyBinding)] = [
            (.home, .command, "", .top), (.end, .command, "", .bottom), (.pageUp, .command, "", .pages(-1)), (.pageDown, .command, "", .pages(1)),
            (.arrowUp, .command, "", .prompt(-1)), (.arrowUp, [.command, .shift], "", .prompt(-1)),
            (.arrowDown, .command, "", .prompt(1)), (.arrowDown, [.command, .shift], "", .prompt(1)),
            (.arrowLeft, .command, "", .send([0x01])), (.arrowRight, .command, "", .send([0x05])), (.backspace, .command, "", .send([0x15])),
            (.arrowLeft, .alt, "", .send([0x1B, 0x62])), (.arrowRight, .alt, "", .send([0x1B, 0x66])),
            (.arrowLeft, .shift, "", .adjust(.left)), (.arrowRight, .shift, "", .adjust(.right)), (.arrowUp, .shift, "", .adjust(.up)),
            (.arrowDown, .shift, "", .adjust(.down)), (.pageUp, .shift, "", .adjust(.pageUp)), (.pageDown, .shift, "", .adjust(.pageDown)),
            (.home, .shift, "", .adjust(.home)), (.end, .shift, "", .adjust(.end)),
            (.keyJ, .command, "j", .selection), (.keyK, .command, "k", .clear), (.keyE, .command, "e", .searchSelection),
            (.keyF, .command, "f", .search), (.keyG, .command, "g", .navigateSearch(next: true)),
            (.keyG, [.command, .shift], "g", .navigateSearch(next: false)), (.keyC, .command, "c", .copy), (.keyV, .command, "v", .paste),
            (.keyA, .command, "a", .selectAll), (.equal, .command, "=", .changeTextSize(1)), (.equal, .command, "+", .changeTextSize(1)),
            (.minus, .command, "-", .changeTextSize(-1)), (.digit0, .command, "0", .setTextSize(nil)),
        ]
        for (key, mods, text, action) in keys {
            XCTAssertEqual(actions(key, mods, text), [action], "\(key) \(mods.rawValue) \(text)")
            // Lock keys and sides are ignored, other modifiers are not.
            XCTAssertEqual(actions(key, mods.union([.capsLock, .numLock, .rightCommand, .rightShift]), text), [action])
            XCTAssertEqual(actions(key, mods.union(.ctrl), text), [], "\(key)")
        }
        XCTAssertEqual(actions(.home), [])
        let always = keys.filter { key, mods, text, _ in
            if case .binding(let binding) = press(key, mods, text) { !binding.isPerformable } else { true }
        }.map(\.3)
        XCTAssertEqual(Set(always.map { "\($0)" }), Set(keys.map(\.3).filter {
            switch $0 {
            case .top, .bottom, .pages, .prompt, .send, .selectAll, .changeTextSize, .setTextSize: true
            default: false
            }
        }.map { "\($0)" }))
        XCTAssertEqual(actions(.copy), [.copy])
        XCTAssertEqual(actions(.paste), [.paste])
        // Letters go by what is typed: "Dvorak - QWERTY ⌘" gives "j" for another key. Capital with Caps Lock.
        XCTAssertEqual(actions(.keyC, .command, "j"), [.selection])
        XCTAssertEqual(actions(.keyJ, .command, "c"), [.copy])
        XCTAssertEqual(actions(.keyJ, .command, "J"), [.selection])
        // Those with nothing to do go to the program; ⌘Home at the top does not.
        guard case .binding(let selection) = press(.keyJ, .command, "j"), case .binding(let top) = press(.home, .command) else {
            return XCTFail("not bound")
        }
        XCTAssertTrue(selection.isPerformable)
        XCTAssertFalse(top.isPerformable)
        XCTAssertTrue(top.consumes)
    }

    func testUserLines() {
        var config = VTUserConfig()
        XCTAssertEqual(config.keybinds, .standard)
        config.set("keybind", "super+k=unbind")
        config.set("keybind", "ctrl+shift+f=start_search")
        config.set("keybind", nil)
        keybinds = config.keybinds
        XCTAssertEqual(actions(.keyK, .command, "k"), [])
        XCTAssertEqual(actions(.keyF, [.ctrl, .shift], "F"), [.search])
        XCTAssertEqual(actions(.home, .command), [.top])
        config.set("keybind", "clear")
        XCTAssertEqual(config.keybinds, VTKeybinds())
        config.set("keybind", "")
        XCTAssertEqual(config.keybinds, .standard)
    }

    /// As in `Binding.zig`'s tests.
    func testTriggers() {
        typealias Trigger = VTKeybinds.Trigger
        let triggers: [(String, Trigger)] = [
            ("a", .init(key: .character(0x61), mods: [])), ("A", .init(key: .character(0x61), mods: [])),
            ("shift+a", .init(key: .character(0x61), mods: .shift)), ("a+shift", .init(key: .character(0x61), mods: .shift)),
            ("cmd+control+opt+shift+a", .init(key: .character(0x61), mods: [.command, .ctrl, .alt, .shift])),
            ("command+a", .init(key: .character(0x61), mods: .command)), ("option+a", .init(key: .character(0x61), mods: .alt)),
            ("ö", .init(key: .character(0xF6), mods: [])), ("+", .init(key: .character(0x2B), mods: [])),
            ("ctrl++", .init(key: .character(0x2B), mods: .ctrl)), ("=", .init(key: .character(0x3D), mods: [])),
            ("=+ctrl", .init(key: .character(0x3D), mods: .ctrl)), ("ctrl+=", .init(key: .character(0x3D), mods: .ctrl)),
            ("ctrl+/", .init(key: .character(0x2F), mods: .ctrl)), ("/", .init(key: .character(0x2F), mods: [])),
            ("key_a", .init(key: .physical(.keyA), mods: [])), ("KeyA", .init(key: .physical(.keyA), mods: [])),
            ("Digit1", .init(key: .physical(.digit1), mods: [])), ("ArrowUp", .init(key: .physical(.arrowUp), mods: [])),
            ("F12", .init(key: .physical(.f12), mods: [])), ("Enter", .init(key: .physical(.enter), mods: [])),
            ("one", .init(key: .character(0x31), mods: [])), ("physical:one", .init(key: .physical(.digit1), mods: [])),
            ("up", .init(key: .physical(.arrowUp), mods: [])), ("grave_accent", .init(key: .physical(.backquote), mods: [])),
            ("left_bracket", .init(key: .physical(.bracketLeft), mods: [])), ("apostrophe", .init(key: .character(0x27), mods: [])),
            ("physical:apostrophe", .init(key: .physical(.quote), mods: [])), ("plus", .init(key: .character(0x2B), mods: [])),
            ("kp_add", .init(key: .physical(.numpadAdd), mods: [])), ("kp_page_up", .init(key: .physical(.numpadPageUp), mods: [])),
            ("left_super", .init(key: .physical(.metaLeft), mods: [])), ("right_control", .init(key: .physical(.controlRight), mods: [])),
            ("shift+catch_all", .init(key: .any, mods: .shift)), ("right_bracket", .init(key: .physical(.bracketRight), mods: [])),
            ("physical:up", .init(key: .physical(.arrowUp), mods: [])), ("right_shift", .init(key: .physical(.shiftRight), mods: [])),
            ("super+Page_Up", .init(key: .physical(.pageUp), mods: .command)), ("KEY_A", .init(key: .physical(.keyA), mods: [])),
        ]
        for (text, trigger) in triggers {
            bind("\(text)=ignore")
            XCTAssertEqual(Array(keybinds.entries.keys), [trigger], text)
        }
        for wrong in ["=ignore", "a", "a=", "a=nothing", "a+b=ignore", "shift+shift+a=ignore", "foo=ignore", "shift=ignore", "a>=ignore",
                      ">a=ignore", "unconsumed:unconsumed:a=ignore", "global:a>b=ignore", "unidentified=ignore", "physical:plus=ignore",
                      "table/a=ignore", "table/", "chain=ignore", "a=ignore:1", "a=text", "a=jump_to_prompt", "a=jump_to_prompt:x",
                      "a=adjust_selection:x", "a=scroll_to_row:-1", "a=copy_to_clipboard:x", "a=increase_font_size:nan", "++=ignore", "Keya=ignore",
                      "all:a>b=ignore", "a=jump_to_prompt:40000", "a=goto_tab", "a=goto_tab:x", "a=quit:1", "a=new_split:x",
                      "a=resize_split:up", "a=resize_split:up,1,2", "a=write_screen_file", "a=write_screen_file:copy,x", "a=search"] {
            bind(wrong)
            XCTAssertEqual(keybinds, VTKeybinds(), wrong)
        }
    }

    func testActions() {
        let all: [(String, VTKeyBinding)] = [
            ("text:a=b:c", .send(Array("a=b:c".utf8))), ("text:\\x1b\\n\\r\\t\\\\\\'\\\"\\u{3042}あ", .send(Array("\u{1B}\n\r\t\\'\"ああ".utf8))),
            ("text:\\xff", .send([0xFF])), ("text:", .send([])), ("text:\\x1", .unsupported), ("text:\\q", .unsupported), ("text:a\\", .unsupported),
            ("text:\\u{110000}", .unsupported), ("text:\\u{", .unsupported), ("text:\\x+1", .unsupported),
            ("csi:0m", .send(Array("\u{1B}[0m".utf8))), ("esc:d", .send(Array("\u{1B}d".utf8))),
            ("scroll_page_fractional:-0.5", .pages(-0.5)), ("scroll_page_lines:-3", .rows(-3)), ("scroll_to_row:7", .row(7)),
            ("jump_to_prompt:-2", .prompt(-2)), ("adjust_selection:end_of_line", .adjust(.endOfLine)),
            ("copy_to_clipboard", .copy), ("copy_to_clipboard:html", .copy), ("set_font_size:15.5", .setTextSize(15.5)),
            ("decrease_font_size:2", .changeTextSize(-2)), ("increase_font_size:-2", .changeTextSize(0)), ("scroll_page_fractional:+0.5", .pages(0.5)), ("navigate_search:previous", .navigateSearch(next: false)),
            ("reset", .reset), ("new_split:right", .unsupported), ("new_split", .unsupported), ("goto_tab:1", .unsupported), ("move_tab:-1", .unsupported),
            ("resize_split:up,10", .unsupported), ("write_screen_file:copy,vt", .unsupported), ("search:x", .unsupported), ("goto_split:top", .unsupported),
            ("end_key_sequence", .endSequence), ("quit", .unsupported),
        ]
        for (text, action) in all {
            bind("a=\(text)")
            XCTAssertEqual(actions(.keyA, [], "a"), [action], text)
        }
    }

    func testFlagsAndChains() {
        bind("unconsumed:performable:a=reset", "chain=clear_screen", "all:unconsumed:b=reset", "c=reset", "c=clear_screen", "c=unbind", "chain=ignore")
        XCTAssertEqual(press(.keyA, [], "a"), .binding(.init(actions: [.reset, .clear], consumes: false, isPerformable: true)))
        XCTAssertEqual(press(.keyB, [], "b"), .binding(.init(actions: [.reset], consumes: true)))
        XCTAssertEqual(press(.keyC, [], "c"), .none)
        // `global:` always takes the key.
        bind("global:unconsumed:performable:a=reset")
        XCTAssertEqual(press(.keyA, [], "a"), .binding(.init(actions: [.reset])))
        // The line before the last wrong one counts; one that is no binding of ours takes none.
        bind("a=reset", "a=nope", "a>b=unbind", "chain=unbind", "unconsumed:chain=ignore")
        XCTAssertEqual(actions(.keyA, [], "a"), [.reset])
        bind("a=reset", "a=nope", "chain=ignore")
        XCTAssertEqual(actions(.keyA, [], "a"), [.reset, .ignore])
        bind("a=reset", "b=unbind", "chain=ignore", "t/b=ignore", "chain=ignore")
        XCTAssertEqual(actions(.keyA, [], "a"), [.reset])
        // Not to one of the defaults.
        keybinds = .standard
        keybinds.add("chain=ignore")
        XCTAssertEqual(keybinds, .standard)
    }

    /// The place of the key, then its character, the one without modifiers, and at last any key.
    func testTheOrder() {
        bind("key_a=text:1", "a=text:2", "b=text:3", "ctrl+catch_all=text:4", "catch_all=text:5")
        XCTAssertEqual(actions(.keyA, [], "a"), [.send([0x31])])
        XCTAssertEqual(actions(.keyQ, [], "a"), [.send([0x32])])
        XCTAssertEqual(sequence.press(VTKeyEvent(key: .keyB, text: Array("∫".utf8), unshiftedCodepoint: 0x62), keybinds),
                       .binding(.init(actions: [.send([0x33])])))
        XCTAssertEqual(actions(.keyZ, .ctrl, "z"), [.send([0x34])])
        XCTAssertEqual(actions(.keyZ, .alt, "z"), [.send([0x35])])
        XCTAssertEqual(actions(.unidentified), [.send([0x35])])
        // What was typed comes before the key without Shift.
        bind("a=text:1", "b=text:2", "shift+@=reset")
        func typed(_ key: VTKey, _ mods: VTKeyMods, _ text: String, _ plain: Unicode.Scalar) -> VTKeySequence.Step {
            sequence.press(VTKeyEvent(key: key, mods: mods, text: Array(text.utf8), unshiftedCodepoint: plain.value), keybinds)
        }
        XCTAssertEqual(typed(.digit2, .shift, "@", "2"), .binding(.init(actions: [.reset])))
        XCTAssertEqual(typed(.keyB, [], "a", "b"), .binding(.init(actions: [.send([0x31])])))
        XCTAssertEqual(typed(.keyQ, [], "ab", "q"), .none)
    }

    /// Who gets the keys once a binding was performed.
    func testWhoGetsTheKeys() {
        typealias Binding = VTKeybinds.Binding
        let cases: [(Binding, performed: Bool, isTaken: Bool, typed: Int)] = [
            (Binding(actions: [.copy]), true, true, 0), (Binding(actions: [.copy]), false, true, 0),
            (Binding(actions: [.copy], isPerformable: true), true, true, 0),
            (Binding(actions: [.copy], isPerformable: true), false, false, 1),
            (Binding(actions: [.copy], consumes: false), true, false, 1),
            (Binding(actions: [.copy, .ignore], consumes: false), true, true, 0),
            (Binding(actions: [.endSequence]), false, true, 1),
        ]
        bind("ctrl+a>n=reset")
        for (binding, performed, isTaken, typed) in cases {
            XCTAssertEqual(press(.keyA, .ctrl, "a"), .waits)
            XCTAssertNotEqual(press(.keyN, [], "n"), .none)
            let result = sequence.end(binding, performed: performed)
            XCTAssertEqual(result.isTaken, isTaken, "\(binding)")
            XCTAssertEqual(result.typed.count, typed, "\(binding)")
        }
        // `catch_all=ignore` takes a sequence that comes to nothing.
        keybinds.add("catch_all=ignore")
        XCTAssertEqual(press(.keyA, .ctrl, "a"), .waits)
        XCTAssertEqual(press(.keyX, [], "x"), .ignored)
        XCTAssertEqual(sequence.end().count, 0)
    }

    func testSequences() {
        bind("ctrl+a>n=reset", "ctrl+a>ctrl+b>c=clear_screen", "chain=reset", "x=ignore")
        XCTAssertEqual(press(.keyA, .ctrl, "a"), .waits)
        XCTAssertEqual(actions(.keyN, [], "n"), [.reset])
        XCTAssertEqual(sequence.end().map(\.key), [.keyA])
        XCTAssertEqual(sequence.end().map(\.key), [])
        XCTAssertEqual(press(.keyA, .ctrl, "a"), .waits)
        XCTAssertEqual(press(.keyB, .ctrl, "b"), .waits)
        XCTAssertEqual(actions(.keyC, [], "c"), [.clear, .reset])
        _ = sequence.end()
        // One that comes to nothing was typing; what ends it is not looked up from the start.
        XCTAssertEqual(press(.keyA, .ctrl, "a"), .waits)
        XCTAssertEqual(press(.keyX, [], "x"), .none)
        XCTAssertEqual(sequence.end().map(\.key), [.keyA])
        XCTAssertEqual(actions(.keyX, [], "x"), [.ignore])
        // What a sequence leaves empty goes; a binding of its first key takes its place, and the other way round.
        keybinds.add("ctrl+a>n=unbind")
        XCTAssertEqual(press(.keyA, .ctrl, "a"), .waits)
        _ = press(.keyX, [], "x")
        _ = sequence.end()
        keybinds.add("ctrl+a>ctrl+b>c=unbind")
        XCTAssertEqual(press(.keyA, .ctrl, "a"), .none)
        keybinds.add("x>y=reset")
        XCTAssertEqual(press(.keyX, [], "x"), .waits)
        XCTAssertEqual(actions(.keyY, [], "y"), [.reset])
        keybinds.add("x=reset")
        XCTAssertEqual(actions(.keyX, [], "x"), [.reset])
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
        XCTAssertTrue(session.perform(.pages(1)) == (true, true, false))
        XCTAssertEqual(session.visibleText().components(separatedBy: "\n").first, "line 5")
        XCTAssertTrue(session.perform(.pages(-1)) == (true, true, false))
        XCTAssertEqual(session.visibleText().components(separatedBy: "\n").first, "line 1")
        XCTAssertTrue(session.perform(.pages(0.5)) == (true, true, false))
        XCTAssertEqual(session.visibleText().components(separatedBy: "\n").first, "line 3")
        XCTAssertTrue(session.perform(.rows(-1)) == (true, true, false))
        XCTAssertEqual(session.visibleText().components(separatedBy: "\n").first, "line 2")
        XCTAssertTrue(session.perform(.row(4)) == (true, true, false))
        XCTAssertEqual(session.visibleText().components(separatedBy: "\n").first, "line 5")
        XCTAssertTrue(session.perform(.pages(1e300)).taken)
        XCTAssertTrue(session.perform(.pages(-1e300)).taken)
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
        XCTAssertTrue(session.perform(.ignore) == (true, false, false))
        XCTAssertTrue(session.perform(.unsupported) == (false, false, false))
        XCTAssertTrue(session.perform(.selectAll) == (true, true, false))
        XCTAssertEqual(session.selectionText()?.hasPrefix("line 1\nline 2"), true)
        XCTAssertFalse(session.isSearching)
        session.search("line")
        XCTAssertTrue(session.isSearching)
        XCTAssertTrue(session.perform(.reset) == (true, true, false))
        XCTAssertEqual(session.visibleText().filter { $0 != "\n" }, "")
        session.endSearch()
        XCTAssertFalse(session.isSearching)
    }
}
#endif
