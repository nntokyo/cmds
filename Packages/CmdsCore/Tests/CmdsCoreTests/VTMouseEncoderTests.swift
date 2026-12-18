@testable import CmdsCore
import XCTest

/// Mouse, paste and focus encoding (#1047 stage 3): the cases of libghostty's `input/mouse_encode.zig` and
/// `input/paste.zig` tests, ported one for one, plus the terminal modes that choose them.
final class VTMouseEncoderTests: XCTestCase {
    /// libghostty's `testSize()`: 1000 × 1000 pixels of 1-pixel cells, no padding.
    private let size = VTMouseGeometry(width: 1000, height: 1000, cellWidth: 1, cellHeight: 1)

    private func encode(_ event: VTMouseEvent, _ tracking: VTMouseOptions.Tracking, _ format: VTMouseOptions.Format,
                        geometry: VTMouseGeometry? = nil, pressed: Bool = false) -> String {
        var encoder = VTMouseEncoder()
        let bytes = encoder.encode(event, VTMouseOptions(tracking: tracking, format: format,
                                                         geometry: geometry ?? size, anyButtonPressed: pressed))
        return String(decoding: bytes, as: UTF8.self)
    }

    func testShouldReport() {
        func report(_ action: VTMouseEvent.Action, _ button: VTMouseButton?, _ tracking: VTMouseOptions.Tracking) -> Bool {
            VTMouseEncoder.shouldReport(VTMouseEvent(action: action, button: button),
                                        VTMouseOptions(tracking: tracking, geometry: size))
        }
        for action in [VTMouseEvent.Action.press, .release, .motion] { XCTAssertFalse(report(action, .left, .none)) }
        for button in [VTMouseButton.left, .middle, .right] { XCTAssertTrue(report(.press, button, .x10)) }
        XCTAssertFalse(report(.release, .left, .x10))
        XCTAssertFalse(report(.motion, .left, .x10))
        XCTAssertFalse(report(.press, .four, .x10))
        XCTAssertFalse(report(.press, nil, .x10))
        XCTAssertTrue(report(.press, .left, .normal))
        XCTAssertTrue(report(.release, .left, .normal))
        XCTAssertFalse(report(.motion, .left, .normal))
        for action in [VTMouseEvent.Action.press, .release, .motion] {
            XCTAssertTrue(report(action, .left, .button))
            XCTAssertFalse(report(action, nil, .button))
            XCTAssertTrue(report(action, .left, .any))
        }
        XCTAssertTrue(report(.motion, nil, .any))
    }

    func testLibghosttyEncodeCases() {
        let all: VTKeyMods = [.shift, .alt, .ctrl]
        XCTAssertEqual(encode(VTMouseEvent(action: .press, button: .left, mods: all), .x10, .x10), "\u{1B}[M !!",
                       "x10 press left: mods are not sent")
        XCTAssertEqual(encode(VTMouseEvent(action: .release, button: .left), .x10, .x10), "")
        XCTAssertEqual(encode(VTMouseEvent(action: .motion, button: .left), .normal, .sgr), "")
        XCTAssertEqual(encode(VTMouseEvent(action: .motion), .button, .sgr), "")
        XCTAssertEqual(encode(VTMouseEvent(action: .release, button: .right, x: 4, y: 5), .any, .sgr), "\u{1B}[<2;5;6m")
        XCTAssertEqual(encode(VTMouseEvent(action: .motion, x: 1, y: 2), .any, .sgr), "\u{1B}[<35;2;3M")
        XCTAssertEqual(encode(VTMouseEvent(action: .press, button: .left, mods: all, x: 2, y: 3), .any, .urxvt),
                       "\u{1B}[60;3;4M")
        XCTAssertEqual(Array(encode(VTMouseEvent(action: .press, button: .left, x: 300, y: 400), .any, .utf8)
                       .unicodeScalars).map(\.value), [0x1B, 0x5B, 0x4D, 32, 333, 433])
        XCTAssertEqual(encode(VTMouseEvent(action: .press, button: .eight, x: 2, y: 3), .any, .utf8), "\u{1B}[M\u{A0}#$")
        XCTAssertEqual(encode(VTMouseEvent(action: .press, button: .left, x: 223), .x10, .x10), "", "X10 stops at 223")
        for (button, code) in [(VTMouseButton.four, 64), (.five, 65), (.six, 66), (.seven, 67)] {
            XCTAssertEqual(encode(VTMouseEvent(action: .press, button: button), .any, .sgr), "\u{1B}[<\(code);1;1M")
        }
        XCTAssertEqual(encode(VTMouseEvent(action: .release, button: .right, x: 2, y: 3), .any, .urxvt),
                       "\u{1B}[35;3;4M")
        XCTAssertEqual(encode(VTMouseEvent(action: .press, button: .ten, x: 1, y: 1), .any, .sgr), "")
        XCTAssertEqual(encode(VTMouseEvent(action: .press, button: .left, x: 10, y: 20), .any, .sgrPixels),
                       "\u{1B}[<0;10;20M")
        XCTAssertEqual(encode(VTMouseEvent(action: .release, button: .right, x: 10, y: 20), .any, .sgrPixels),
                       "\u{1B}[<2;10;20m")
        let small = VTMouseGeometry(width: 10, height: 10, cellWidth: 2, cellHeight: 2)
        XCTAssertEqual(encode(VTMouseEvent(action: .press, button: .left, x: 10, y: 10), .any, .sgr, geometry: small),
                       "\u{1B}[<0;5;5M", "the boundary is the last cell")
        XCTAssertEqual(encode(VTMouseEvent(action: .motion, button: .left, x: -1, y: -1), .any, .sgr), "")
        XCTAssertEqual(encode(VTMouseEvent(action: .motion, button: .left, x: -1, y: -1), .any, .sgr, pressed: true),
                       "\u{1B}[<32;1;1M")
    }

    func testMotionIsSentOncePerCellExceptPixels() {
        var encoder = VTMouseEncoder()
        let move = VTMouseEvent(action: .motion, button: .left, x: 5, y: 6)
        let sgr = VTMouseOptions(tracking: .any, format: .sgr, geometry: size)
        XCTAssertFalse(encoder.encode(move, sgr).isEmpty)
        XCTAssertTrue(encoder.encode(move, sgr).isEmpty)
        let pixels = VTMouseOptions(tracking: .any, format: .sgrPixels, geometry: size)
        XCTAssertFalse(encoder.encode(move, pixels).isEmpty)
    }

    func testPaddingAndOddPositionsNeverTrap() {
        var geometry = VTMouseGeometry(width: 100, height: 50, cellWidth: 10, cellHeight: 10)
        geometry.paddingLeft = 5
        geometry.paddingTop = 5
        XCTAssertEqual(encode(VTMouseEvent(action: .press, button: .left, x: 16, y: 16), .any, .sgr, geometry: geometry),
                       "\u{1B}[<0;2;2M")
        XCTAssertEqual(encode(VTMouseEvent(action: .press, button: .left, x: 16, y: 16), .any, .sgrPixels,
                              geometry: geometry), "\u{1B}[<0;11;11M", "pixels are counted from inside the padding")
        for value in [Float.nan, .infinity, -.infinity, 1e30, -1e30] {
            _ = encode(VTMouseEvent(action: .motion, button: .left, x: value, y: value), .any, .sgrPixels,
                       geometry: geometry, pressed: true)
            _ = encode(VTMouseEvent(action: .release, button: .left, x: value, y: value), .any, .utf8, geometry: geometry)
        }
        let empty = VTMouseGeometry(width: 0, height: 0, cellWidth: 0, cellHeight: 0)
        _ = encode(VTMouseEvent(action: .release, button: .left, x: 3, y: 3), .any, .x10, geometry: empty)
    }

    // MARK: Paste (libghostty's paste.zig tests)

    func testPasteSafety() {
        for safe in ["hello", "hello\tworld"] { XCTAssertTrue(VTPaste.isSafe(Array(safe.utf8)), safe) }
        for unsafe in ["hello\n", "hello\nworld", "he\u{1B}[201~llo", "hello\r", "hello\rworld", "hello\r\nworld", "\r"] {
            XCTAssertFalse(VTPaste.isSafe(Array(unsafe.utf8)), unsafe)
        }
        for safe in ["hello", "hello\nworld", "hello\rworld", "hello\r\nworld"] {
            XCTAssertTrue(VTPaste.isSafe(Array(safe.utf8), bracketed: true), safe)
        }
        for unsafe in ["he\u{1B}[201~llo", "hello\n\u{1B}[201~"] {
            XCTAssertFalse(VTPaste.isSafe(Array(unsafe.utf8), bracketed: true), unsafe)
        }
        XCTAssertTrue(VTPaste.isSafe(Array("hello".utf8), bracketed: false))
        XCTAssertFalse(VTPaste.isSafe(Array("hello\nworld".utf8), bracketed: false))
    }

    func testPasteEncoding() {
        func paste(_ text: String, bracketed: Bool) -> String {
            String(decoding: VTPaste.encode(Array(text.utf8), bracketed: bracketed), as: UTF8.self)
        }
        XCTAssertEqual(paste("hello", bracketed: false), "hello")
        XCTAssertEqual(paste("hello\nworld", bracketed: false), "hello\rworld")
        XCTAssertEqual(paste("a\r\nb", bracketed: false), "a\r\rb", "as xterm")
        XCTAssertEqual(paste("hello\nworld", bracketed: true), "\u{1B}[200~hello\nworld\u{1B}[201~")
        let unsafe = "a\u{00}b\u{08}c\u{05}d\u{04}e\u{1B}f\u{7F}g\u{03}h\u{1C}i\u{15}j\u{1A}k\u{11}l\u{13}m\u{17}n\u{16}o\u{12}p\u{0F}q"
        XCTAssertEqual(paste(unsafe, bracketed: false), "a b c d e f g h i j k l m n o p q")
        XCTAssertEqual(paste("x\u{1B}[201~y", bracketed: true), "\u{1B}[200~x [201~y\u{1B}[201~",
                       "an end marker inside the paste loses its ESC")
        XCTAssertEqual(paste("tab\tstays", bracketed: false), "tab\tstays")
    }

    // MARK: Terminal modes

    func testTerminalChoosesTheReports() {
        var terminal = VTTerminal(rows: 4, columns: 10)
        XCTAssertEqual(terminal.mouseOptions(geometry: size, anyButtonPressed: false).tracking, .none)
        XCTAssertEqual(terminal.paste(Array("a\nb".utf8)), Array("a\rb".utf8))
        XCTAssertEqual(terminal.focusReport(focused: true), [])

        _ = terminal.feed(Array("\u{1B}[?1002h\u{1B}[?1006h\u{1B}[?2004h\u{1B}[?1004h".utf8))
        let options = terminal.mouseOptions(geometry: size, anyButtonPressed: true)
        XCTAssertEqual(options.tracking, .button)
        XCTAssertEqual(options.format, .sgr)
        XCTAssertTrue(options.anyButtonPressed)
        XCTAssertEqual(terminal.paste(Array("a\nb".utf8)), Array("\u{1B}[200~a\nb\u{1B}[201~".utf8))
        XCTAssertEqual(terminal.focusReport(focused: true), Array("\u{1B}[I".utf8))
        XCTAssertEqual(terminal.focusReport(focused: false), Array("\u{1B}[O".utf8))

        for (mode, tracking) in [(9, VTMouseOptions.Tracking.x10), (1000, .normal), (1003, .any)] {
            _ = terminal.feed(Array("\u{1B}[?\(mode)h".utf8))
            XCTAssertEqual(terminal.mouseOptions(geometry: size, anyButtonPressed: false).tracking, tracking)
        }
        for (mode, format) in [(1005, VTMouseOptions.Format.utf8), (1015, .urxvt), (1016, .sgrPixels)] {
            _ = terminal.feed(Array("\u{1B}[?\(mode)h".utf8))
            XCTAssertEqual(terminal.mouseOptions(geometry: size, anyButtonPressed: false).format, format)
        }
    }

    func testHugePaddingLeavesOneCell() {
        var geometry = VTMouseGeometry(width: 100, height: 100, cellWidth: 10, cellHeight: 10)
        geometry.paddingLeft = .max
        geometry.paddingRight = 1
        XCTAssertEqual(geometry.grid.columns, 1, "the padding sum saturates instead of wrapping to 0")
        XCTAssertEqual(geometry.grid.rows, 10)
    }
}
