@testable import CmdsCore
import XCTest

final class VTHostRequestsTests: XCTestCase {
    func testMacKeyCodes() {
        XCTAssertEqual(VTKey(macKeyCode: 0x00), .keyA)
        XCTAssertEqual(VTKey(macKeyCode: 0x24), .enter)
        XCTAssertEqual(VTKey(macKeyCode: 0x33), .backspace)
        XCTAssertEqual(VTKey(macKeyCode: 0x35), .escape)
        XCTAssertEqual(VTKey(macKeyCode: 0x7E), .arrowUp)
        XCTAssertEqual(VTKey(macKeyCode: 0x5D), .intlYen)
        XCTAssertNil(VTKey(macKeyCode: 0xFFFF))
    }

    func testClipboardTargets() {
        XCTAssertEqual(VTHostRequests.Clipboard(target: "c"), .standard)
        XCTAssertEqual(VTHostRequests.Clipboard(target: ""), .standard)
        XCTAssertEqual(VTHostRequests.Clipboard(target: "s"), .selection)
        XCTAssertEqual(VTHostRequests.Clipboard(target: "p"), .primary)
        XCTAssertEqual(VTHostRequests.Clipboard(target: "0"), .standard)
    }

    func testClipboardReply() {
        XCTAssertEqual(String(decoding: VTHostRequests.clipboardReply(.standard, text: "hi"), as: UTF8.self),
                       "\u{1B}]52;c;aGk=\u{1B}\\")
        XCTAssertEqual(String(decoding: VTHostRequests.clipboardReply(.standard, text: ""), as: UTF8.self),
                       "\u{1B}]52;c;\u{1B}\\")
    }

    func testCommandTimer() {
        var timer = VTHostRequests.CommandTimer()
        let t0 = Date(timeIntervalSince1970: 1000)
        XCTAssertNil(timer.mark("D", exitCode: 0, at: t0), "no command started")
        XCTAssertNil(timer.mark("C", exitCode: nil, at: t0))
        let finished = timer.mark("D", exitCode: 2, at: t0.addingTimeInterval(1.5))
        XCTAssertEqual(finished?.exitCode, 2)
        XCTAssertEqual(finished?.duration ?? 0, 1.5, accuracy: 1e-9)
        XCTAssertNil(timer.mark("D", exitCode: 0, at: t0), "reported once")
        _ = timer.mark("C", exitCode: nil, at: t0)
        XCTAssertEqual(timer.mark("D", exitCode: nil, at: t0)?.exitCode, 0, "none given: 0")
        _ = timer.mark("C", exitCode: nil, at: t0)
        XCTAssertEqual(timer.mark("D", exitCode: 300, at: t0)?.exitCode, 1, "not a byte: 1")
    }
}

final class VTTextInputTests: XCTestCase {
    func testPieces() {
        XCTAssertEqual(VTTextInput.pieces("ls -la\r\n"), [.text("ls -la"), .key(.enter, [], unshifted: 0x0D)])
        XCTAssertEqual(VTTextInput.pieces("a\tb\u{7F}"),
                       [.text("a"), .key(.tab, [], unshifted: 0x09), .text("b"), .key(.backspace, [], unshifted: 0x7F)])
        XCTAssertEqual(VTTextInput.pieces("\u{03}"), [.key(.keyC, .ctrl, unshifted: 0x63)])
        XCTAssertEqual(VTTextInput.pieces("\u{1B}"), [.key(.escape, [], unshifted: 0x1B)])
        XCTAssertEqual(VTTextInput.pieces("\u{1B}\u{1B}[A"),
                       [.key(.escape, [], unshifted: 0x1B), .raw(Array("\u{1B}[A".utf8))])
        XCTAssertEqual(VTTextInput.pieces("\u{1B}[1;5Cx"), [.raw(Array("\u{1B}[1;5C".utf8)), .text("x")])
        XCTAssertEqual(VTTextInput.pieces("\u{1B}OP"), [.raw(Array("\u{1B}OP".utf8))])
        XCTAssertEqual(VTTextInput.pieces("\u{1B}b"), [.raw(Array("\u{1B}b".utf8))])
        XCTAssertEqual(VTTextInput.pieces("\u{1B}["), [.raw(Array("\u{1B}[".utf8))], "cut short: sent as it is")
        XCTAssertEqual(VTTextInput.pieces("日本\u{00}"), [.text("日本"), .raw([0])])
    }
}
