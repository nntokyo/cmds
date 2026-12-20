import XCTest
@testable import CmdsCore

/// Keys pressed while text in the chat's conversation is selected (#1028): typing goes to the message box.
final class ChatTypeAheadTests: XCTestCase {
    private func goes(_ characters: String?, _ ignoring: String? = nil, keyCode: UInt16 = 0, command: Bool = false,
                      control: Bool = false) -> Bool {
        ChatTypeAhead.goesToMessageBox(characters: characters, ignoringModifiers: ignoring ?? characters, keyCode: keyCode,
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
        // A non-Latin layout: the V key gives "м" (Russian) or "ω" (Greek); ⌘ with it is still a paste.
        XCTAssertTrue(goes("м", keyCode: 9, command: true))
        XCTAssertTrue(goes("ω", keyCode: 9, command: true))
        XCTAssertFalse(goes("м", keyCode: 8, command: true)) // another key of that layout
        // Dvorak has "." where V is on QWERTY: ⌘. stays a shortcut.
        XCTAssertFalse(goes(".", keyCode: 9, command: true))
        // "Dvorak – QWERTY ⌘": with ⌘ the keys give QWERTY's letters; what they give with ⌘ counts.
        XCTAssertTrue(goes("v", ".", keyCode: 9, command: true))
        XCTAssertFalse(goes(".", "v", keyCode: 47, command: true))
        // No text at all is no paste, also on the V key.
        XCTAssertFalse(goes("", "", keyCode: 9, command: true))
        XCTAssertFalse(goes(nil, nil, keyCode: 9, command: true))
    }

    /// The Apple logo (⌥⇧K) is the one character just past AppKit's function keys.
    func testAppleLogoGoesToTheBox() {
        XCTAssertTrue(goes("\u{F8FF}", "k"))
        XCTAssertFalse(goes("\u{F8FE}"))
    }

    func testSpacePagesTheConversationWhileTheBoxIsEmpty() {
        func pages(_ text: String?, empty: Bool = true, command: Bool = false, control: Bool = false, option: Bool = false) -> Bool {
            ChatTypeAhead.pagesConversation(characters: text, command: command, control: control, option: option, boxEmpty: empty)
        }
        XCTAssertTrue(pages(" ")) // ⇧Space too: its text is " "
        XCTAssertFalse(pages(" ", empty: false))
        XCTAssertFalse(pages("a"))
        XCTAssertFalse(pages(" ", command: true))
        XCTAssertFalse(pages(" ", control: true))
        XCTAssertFalse(pages(" ", option: true))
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
