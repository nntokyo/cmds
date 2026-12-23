@testable import CmdsCore
import XCTest

/// Modes saved and restored (XTSAVE, XTRESTORE), and what a program is told about the size and the focus.
final class VTReportTests: XCTestCase {
    private let e = "\u{1B}"

    private func replies(_ terminal: inout VTTerminal, _ input: String) -> String {
        terminal.feed(Array(input.utf8)).map { event in
            guard case .reply(let bytes) = event else { return "<\(event)>" }
            return String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: e, with: "ESC")
        }.joined(separator: " ")
    }

    private func isOn(_ terminal: inout VTTerminal, _ mode: Int) -> Bool {
        let reply = replies(&terminal, "\(e)[?\(mode)$p")
        XCTAssertTrue(["ESC[?\(mode);1$y", "ESC[?\(mode);2$y"].contains(reply), reply)
        return reply.hasSuffix(";1$y")
    }

    func testModesAreSavedAndRestored() {
        var terminal = VTTerminal(rows: 4, columns: 10)
        XCTAssertEqual(replies(&terminal, "\(e)[?1h\(e)[?1;7;2004s\(e)[?1l\(e)[?7l\(e)[?2004h\(e)[?25l"), "")
        _ = replies(&terminal, "\(e)[?1;7;2004r")
        XCTAssertTrue(isOn(&terminal, 1))
        XCTAssertTrue(isOn(&terminal, 7))
        XCTAssertFalse(isOn(&terminal, 2004))
        XCTAssertFalse(isOn(&terminal, 25), "not named")
        // The value is kept, and saved anew by the next.
        _ = replies(&terminal, "\(e)[?1l\(e)[?1r")
        XCTAssertTrue(isOn(&terminal, 1))
        _ = replies(&terminal, "\(e)[?1l\(e)[?1s\(e)[?1h\(e)[?1r")
        XCTAssertFalse(isOn(&terminal, 1))
        // Every mode named is saved, with the value it has.
        _ = replies(&terminal, "\(e)[?1;7l\(e)[?2004h\(e)[?1;7;2004s\(e)[?1;7h\(e)[?2004l\(e)[?1;7;2004r")
        XCTAssertEqual([1, 7, 2004].map { isOn(&terminal, $0) }, [false, false, true])
    }

    /// One never saved, or saved before a reset, goes back to what it is at the start.
    func testModesThatWereNotSaved() {
        var terminal = VTTerminal(rows: 4, columns: 10)
        let modes = [1, 5, 6, 7, 25, 45, 66, 67, 69, 1004, 1007, 1035, 1036, 1045, 2004, 2026, 2031, 2048]
        let start = modes.map { isOn(&terminal, $0) }
        let list = modes.map(String.init).joined(separator: ";")
        for (mode, on) in zip(modes, start) { _ = replies(&terminal, "\(e)[?\(mode)\(on ? "l" : "h")") }
        XCTAssertEqual(modes.map { isOn(&terminal, $0) }, start.map(!))
        _ = replies(&terminal, "\(e)[?\(list)r")
        XCTAssertEqual(modes.map { isOn(&terminal, $0) }, start)
        _ = replies(&terminal, "\(e)[?1h\(e)[?1s\(e)c\(e)[?1h\(e)[?1r")
        XCTAssertFalse(isOn(&terminal, 1))
        XCTAssertEqual(replies(&terminal, "\(e)[?9999s\(e)[?9999r\(e)[?s\(e)[?r"), "", "unknown or none")
    }

    /// Restoring does what setting the mode does: origin mode takes the cursor home, the screens change.
    func testRestoringHasTheModesEffects() {
        var terminal = VTTerminal(rows: 4, columns: 10)
        _ = replies(&terminal, "\(e)[?6s\(e)[3;3H\(e)[?6r")
        XCTAssertEqual([terminal.screen.cursorRow, terminal.screen.cursorColumn], [0, 0])
        _ = replies(&terminal, "\(e)[?1049s\(e)[?1049h")
        XCTAssertTrue(terminal.screen.onAlternateScreen)
        _ = replies(&terminal, "\(e)[?1049r")
        XCTAssertFalse(terminal.screen.onAlternateScreen)
        // Mode 1048 restored to off is the cursor restored.
        _ = replies(&terminal, "\(e)c\(e)[3;3H\(e)[?1048h\(e)[H\(e)[?1048r")
        XCTAssertEqual([terminal.screen.cursorRow, terminal.screen.cursorColumn], [2, 2])
        XCTAssertEqual(replies(&terminal, "\(e)[?1004;2048h\(e)[?1004;2048s\(e)[?1004;2048l"), "ESC[O ESC[48;4;10;0;0t")
        XCTAssertEqual(replies(&terminal, "\(e)[?1004;2048r"), "ESC[O ESC[48;4;10;0;0t")
    }

    /// The cursor blinks at the start, but mode 12 that was not saved is off.
    func testMode12ThatWasNotSaved() {
        var terminal = VTTerminal(rows: 4, columns: 10)
        XCTAssertTrue(isOn(&terminal, 12))
        _ = replies(&terminal, "\(e)[?12r")
        XCTAssertFalse(isOn(&terminal, 12))
    }

    /// Without `?` these are still the margins and the cursor.
    func testTheSequencesWithoutTheMarker() {
        var terminal = VTTerminal(rows: 4, columns: 10)
        _ = replies(&terminal, "\(e)[2;3H\(e)[s\(e)[4;4H\(e)[u")
        XCTAssertEqual([terminal.screen.cursorRow, terminal.screen.cursorColumn], [1, 2])
        _ = replies(&terminal, "\(e)[2;3r")
        XCTAssertEqual([terminal.screen.scrollTop, terminal.screen.scrollBottom], [1, 2])
    }

    func testSizeReports() {
        var terminal = VTTerminal(rows: 4, columns: 10)
        XCTAssertEqual(replies(&terminal, "\(e)[14t"), "ESC[4;0;0t", "a cell's size is not known yet")
        terminal.resize(rows: 24, columns: 80, cellSize: (9, 18))
        XCTAssertEqual(replies(&terminal, "\(e)[14t\(e)[16t\(e)[18t\(e)[19t"), "ESC[4;432;720t ESC[6;18;9t ESC[8;24;80t ESC[9;24;80t")
        terminal.resize(rows: 24, columns: 40)
        XCTAssertEqual(replies(&terminal, "\(e)[14t"), "ESC[4;432;360t", "the cell stays")
        XCTAssertEqual(replies(&terminal, "\(e)c\(e)[16t"), "ESC[6;18;9t", "also after a reset")
        terminal.resize(rows: 24, columns: 40, cellSize: (-1, -1))
        XCTAssertEqual(replies(&terminal, "\(e)[16t"), "ESC[6;0;0t")
        // Moving or resizing the window, the title, a mode's number, more than was asked.
        XCTAssertEqual(replies(&terminal, "\(e)[8;10;10t\(e)[3;1;1t\(e)[21t\(e)[2048t\(e)[14;2t\(e)[t\(e)[?14t"), "")
        XCTAssertEqual([terminal.screen.rows, terminal.screen.columns], [24, 40])
    }

    func testMode2048TellsTheSizeAtOnce() {
        var terminal = VTTerminal(rows: 4, columns: 10)
        terminal.resize(rows: 24, columns: 80, cellSize: (9, 18))
        XCTAssertEqual(replies(&terminal, "\(e)[?2048h"), "ESC[48;24;80;432;720t")
        XCTAssertEqual(replies(&terminal, "\(e)[?2048l"), "")
    }

    func testMode1004TellsTheFocusAtOnce() {
        var terminal = VTTerminal(rows: 4, columns: 10)
        XCTAssertEqual(replies(&terminal, "\(e)[?1004h"), "ESC[O")
        terminal.isFocused = true
        XCTAssertEqual(replies(&terminal, "\(e)[?1004l\(e)[?1004h"), "ESC[I")
        XCTAssertEqual(replies(&terminal, "\(e)c\(e)[?1004h"), "ESC[I", "a reset does not take the focus")
    }

    /// XTVERSION: the same as TERM_PROGRAM and TERM_PROGRAM_VERSION.
    func testVersion() {
        var terminal = VTTerminal(rows: 4, columns: 10)
        XCTAssertEqual(replies(&terminal, "\(e)[>q"), "ESCP>|ghostty 1.4.1ESC\\")
        XCTAssertEqual(replies(&terminal, "\(e)[>0q"), "ESCP>|ghostty 1.4.1ESC\\")
        XCTAssertEqual(replies(&terminal, "\(e)[>1;2q"), "ESCP>|ghostty 1.4.1ESC\\")
        XCTAssertEqual(replies(&terminal, "\(e)[q\(e)[?q\(e)[> q"), "")
        let env = VTShellEnvironment.build(base: [:], command: "/bin/sh",
                                           options: .init(resourcesDirectory: nil, executableDirectory: nil)).environment
        XCTAssertEqual([env["TERM_PROGRAM"], env["TERM_PROGRAM_VERSION"]], ["ghostty", "1.4.1"])
    }
}
