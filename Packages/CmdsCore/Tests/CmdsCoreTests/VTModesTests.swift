@testable import CmdsCore
import XCTest

/// The pointer's shape (OSC 22), visibility reports (mode 2033), text for a status line (DECSASD), clusters switched off
/// (mode 2027) and modes that are only remembered.
final class VTModesTests: XCTestCase {
    private let e = "\u{1B}"
    private var terminal = VTTerminal(rows: 4, columns: 10)

    override func setUp() { terminal = VTTerminal(rows: 4, columns: 10) }

    @discardableResult
    private func feed(_ text: String) -> [VTEvent] { terminal.feed(Array(text.utf8)) }

    private func replies(_ text: String) -> [String] {
        feed(text).compactMap { if case .reply(let bytes) = $0 { String(decoding: bytes, as: UTF8.self) } else { nil } }
    }

    private func scalars(_ row: Int, _ column: Int) -> [UInt32] {
        terminal.screen.grid[row].cells[column].text.unicodeScalars.map(\.value)
    }

    // MARK: Pointer

    func testPointerShape() {
        XCTAssertEqual(terminal.pointerShape, .text)
        XCTAssertEqual(feed("\(e)]22;pointer\u{7}"), [.pointerShape(.pointer)])
        // Told only when it changes; an unknown name changes nothing.
        XCTAssertEqual(feed("\(e)]22;pointer\(e)\\\(e)]22;nonsense\u{7}\(e)]22;Pointer\u{7}"), [])
        XCTAssertEqual(feed("\(e)]22;nwse-resize\u{7}"), [.pointerShape(.nwseResize)])
        XCTAssertEqual(feed("\(e)]22;left_ptr\u{7}"), [.pointerShape(.default)])
        XCTAssertEqual(feed("\(e)]22;\u{7}"), [.pointerShape(.text)])
        XCTAssertEqual(feed("\(e)]22;wait\u{7}\(e)]22;\u{7}"), [])
    }

    func testPointerWhileTheProgramFollowsTheMouse() {
        for mode in [9, 1000, 1002, 1003] {
            XCTAssertEqual(feed("\(e)[?\(mode)h"), [.pointerShape(.default)])
            XCTAssertEqual(feed("\(e)]22;help\u{7}"), [.pointerShape(.help)])
            XCTAssertEqual(feed("\(e)]22;\u{7}"), [.pointerShape(.default)])
            XCTAssertEqual(feed("\(e)[?\(mode)l"), [.pointerShape(.text)])
        }
        // The formats have nothing to do with it.
        XCTAssertEqual(feed("\(e)[?1006h"), [])
        feed("\(e)[?1000h")
        XCTAssertEqual(feed("\(e)c"), [.pointerShape(.text)])
    }

    func testPointerWhileSelecting() {
        func shape(_ shift: Bool, _ option: Bool, _ reports: Bool) -> VTPointerShape? {
            .whileSelecting(shift: shift, option: option, reportsMouse: reports)
        }
        XCTAssertNil(shape(false, false, false))
        XCTAssertEqual(shape(true, false, false), .text)
        XCTAssertEqual(shape(false, true, false), .crosshair)
        XCTAssertEqual(shape(true, true, false), .crosshair)
        // The program gets the mouse unless Shift takes it back.
        XCTAssertNil(shape(false, true, true))
        XCTAssertEqual(shape(true, false, true), .text)
        XCTAssertEqual(shape(true, true, true), .crosshair)
    }

    // MARK: Visibility

    func testVisibility() {
        XCTAssertEqual(replies("\(e)[?998n"), ["\(e)[?999;1n"])
        XCTAssertEqual(replies("\(e)[?2033h"), ["\(e)[?999;1n"])
        XCTAssertTrue(terminal.reportsVisibility)
        terminal.isVisible = false
        XCTAssertEqual(replies("\(e)[?998n"), ["\(e)[?999;2n"])
        XCTAssertEqual(replies("\(e)[?2033l\(e)[?2033$p"), ["\(e)[?2033;2$y"])
        // The view does not show because the program resets the terminal.
        XCTAssertEqual(replies("\(e)c\(e)[?998n"), ["\(e)[?999;2n"])
    }

    // MARK: Status line

    func testTextForAStatusLineGoesNowhere() {
        feed("a\(e)[1$}bcd日本e\u{301}\(e)[3b")
        XCTAssertEqual(terminal.screen.text.prefix(2), "a\n")
        XCTAssertEqual(terminal.screen.cursorColumn, 1)
        feed("\(e)[$}\(e)[2$}\(e)[0;0$}x")
        XCTAssertEqual(terminal.screen.cursorColumn, 1)
        feed("\(e)[0$}日\(e)[1$}")
        XCTAssertEqual(terminal.screen.cursorColumn, 3)
        feed("\(e)[!pb\(e)[1$}\(e)cc")
        XCTAssertEqual(terminal.screen.text.prefix(2), "c\n")
    }

    // MARK: Clusters

    func testWithoutClusters() {
        feed("\(e)[?2027l👩\u{200D}🔬")
        XCTAssertEqual(scalars(0, 0), [0x1F469, 0x200D])
        XCTAssertEqual(scalars(0, 2), [0x1F52C])
        XCTAssertEqual(terminal.screen.cursorColumn, 4)
        // A selector stays with an emoji but leaves its width.
        feed("\r\n❤\u{FE0F}x\u{FE0F}e\u{301}")
        XCTAssertEqual(scalars(1, 0), [0x2764, 0xFE0F])
        XCTAssertEqual(scalars(1, 1), [0x78])
        XCTAssertEqual(scalars(1, 2), [0x65, 0x301])
        XCTAssertEqual(terminal.screen.grid[1].cells[0].width, 1)
        feed("\(e)[2;5H👍\u{FE0F}")
        XCTAssertEqual(scalars(1, 4), [0x1F44D])
        // At the edge the character is under the cursor; at the start of a row there is none.
        feed("\r\n\u{301}123456789a\u{301}")
        XCTAssertEqual(scalars(2, 9), [0x61, 0x301])
        XCTAssertEqual(scalars(2, 8), [0x39])
        XCTAssertTrue(terminal.screen.pendingWrap)
        feed("\(e)[?2027h\r\n❤\u{FE0F}")
        XCTAssertEqual(terminal.screen.grid[3].cells[0].width, 2)
    }

    func testAClusterStaysBoundedWithoutClusters() {
        feed("\(e)[?2027le" + String(repeating: "\u{301}", count: 5000))
        XCTAssertEqual(scalars(0, 0).count, VTWidth.maxScalars)
    }

    // MARK: Remembered modes

    func testRememberedModes() {
        for mode in [4, 8, 1039] {
            XCTAssertEqual(replies("\(e)[?\(mode)$p\(e)[?\(mode)h\(e)[?\(mode)$p\(e)[?\(mode)l\(e)[?\(mode)$p"),
                           ["\(e)[?\(mode);2$y", "\(e)[?\(mode);1$y", "\(e)[?\(mode);2$y"])
        }
        XCTAssertEqual(replies("\(e)[?2027$p\(e)[?2027l\(e)[?2027$p\(e)[?2027r\(e)[?2027$p"),
                       ["\(e)[?2027;1$y", "\(e)[?2027;2$y", "\(e)[?2027;1$y"])
        XCTAssertEqual(replies("\(e)[2$p\(e)[12$p\(e)[2h\(e)[12l\(e)[2$p\(e)[12$p"),
                       ["\(e)[2;2$y", "\(e)[12;1$y", "\(e)[2;1$y", "\(e)[12;2$y"])
        XCTAssertEqual(replies("\(e)[!p\(e)[2$p\(e)[12$p"), ["\(e)[2;2$y", "\(e)[12;2$y"])
    }
}
