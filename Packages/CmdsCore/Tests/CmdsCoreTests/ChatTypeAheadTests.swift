import XCTest
@testable import CmdsCore

/// Keys pressed while text in the chat's conversation is selected (#1028): typing goes to the message box.
final class ChatTypeAheadTests: XCTestCase {
    private func goes(_ characters: String?, _ ignoring: String? = nil, command: Bool = false, control: Bool = false) -> Bool {
        ChatTypeAhead.goesToMessageBox(characters: characters, ignoringModifiers: ignoring ?? characters,
                                       command: command, control: control)
    }

    func testTypingGoesToTheBox() {
        for text in ["a", "Z", "1", " ", "?", "/", "é", "å", "あ", "ア", "😀"] {
            XCTAssertTrue(goes(text), text)
        }
        // ⌥ characters (⌥A: å) are typing too.
        XCTAssertTrue(goes("å", "a"))
    }

    /// A dead key (⌥E) has no text yet; the accent it starts is typed in the box.
    func testDeadKeyGoesToTheBox() {
        XCTAssertTrue(goes("", "e"))
        XCTAssertFalse(goes("", ""))
        XCTAssertFalse(goes(nil, nil))
    }

    func testPasteGoesToTheBox() {
        XCTAssertTrue(goes("v", command: true))
        XCTAssertTrue(goes("V", "V", command: true)) // ⇧⌘V: paste and match style
    }

    func testShortcutsStay() {
        for key in ["c", "a", "f", "g", "x", "z", "w", "+", "0"] {
            XCTAssertFalse(goes(key, command: true), "⌘\(key)")
        }
        XCTAssertFalse(goes("\u{01}", "a", control: true)) // ⌃A
        XCTAssertFalse(goes("\u{16}", "v", control: true)) // ⌃V is not a paste
        XCTAssertFalse(goes("v", command: true, control: true))
    }

    func testControlAndFunctionKeysStay() {
        // AppKit's arrows, F1, Home, End, Page Up / Down, forward delete.
        let functionKeys: [UInt32] = [0xF700, 0xF701, 0xF702, 0xF703, 0xF704, 0xF729, 0xF72B, 0xF72C, 0xF72D, 0xF728]
        for key in functionKeys {
            XCTAssertFalse(goes(String(UnicodeScalar(key)!)), String(key, radix: 16))
        }
        for text in ["\u{1B}", "\t", "\r", "\n", "\u{03}", "\u{7F}", "\u{19}"] { // Esc, Tab, Return, Enter, Delete, ⇧Tab
            XCTAssertFalse(goes(text), text.debugDescription)
        }
    }
}
