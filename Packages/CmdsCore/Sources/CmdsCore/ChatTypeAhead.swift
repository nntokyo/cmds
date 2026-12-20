import Foundation

/// A key pressed while a text of the chat view's conversation has the keys (text clicked or selected, #1028): whether
/// it is typing meant for the message box. Typing and ⌘V go to the box (the conversation's texts take no input, so
/// the key would be lost); ⌘C, ⌘A, the arrows (moving or growing the selection), Page Up / Down, Home / End, Esc,
/// Tab, Return, Delete and other shortcuts stay where they are.
public enum ChatTypeAhead {
    /// - Parameters:
    ///   - characters: the key's text (`NSEvent.characters`); empty for a dead key (⌥E before the vowel).
    ///   - ignoringModifiers: the key's text without its modifiers but Shift (`charactersIgnoringModifiers`).
    ///   - keyCode: the key's position (`NSEvent.keyCode`): ⌘ with the V key of a non-Latin layout (Russian, Greek…),
    ///     whose text is not "v", is still a paste.
    ///   - command: ⌘ held. Only ⌘V (and ⇧⌘V, ⌥⇧⌘V: paste and match style) goes to the box.
    ///   - control: ⌃ held: an editing or terminal shortcut, never typing.
    public static func goesToMessageBox(characters: String?, ignoringModifiers: String?, keyCode: UInt16,
                                        command: Bool, control: Bool) -> Bool {
        if control { return false }
        if command {
            // What the key gives with ⌘ first: "Dvorak – QWERTY ⌘" gives "v" with ⌘ where its "." key is.
            guard let text = characters?.isEmpty == false ? characters : ignoringModifiers, !text.isEmpty else { return false }
            if text.lowercased() == "v" { return true }
            // The V key's position counts only when the layout gives no Latin letter there (Dvorak's "." there is ⌘.).
            return keyCode == vKeyCode && !text.unicodeScalars.contains(where: \.isASCII)
        }
        // A dead key gives no text yet: what it starts (the accent) is typing when its key is.
        let text = characters?.isEmpty == false ? characters : ignoringModifiers
        guard let text, !text.isEmpty else { return false }
        return text.unicodeScalars.allSatisfy(isTyped)
    }

    /// The V key on an ANSI / ISO keyboard (kVK_ANSI_V).
    static let vKeyCode: UInt16 = 9

    /// Space with the message box empty: the conversation pages (⇧Space back), as in a reader, instead of a blank
    /// starting a message.
    public static func pagesConversation(characters: String?, command: Bool, control: Bool, option: Bool,
                                         boxEmpty: Bool) -> Bool {
        boxEmpty && characters == " " && !command && !control && !option
    }

    /// Text, not a control character (Esc, Tab, Return, Delete, Enter) or one of AppKit's function keys (arrows,
    /// Page Up / Down, Home / End, F1…, forward delete: U+F700–U+F8FE; U+F8FF is the Apple logo, ⌥⇧K).
    private static func isTyped(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0..<0x20, 0x7F, 0x80..<0xA0, 0xF700...0xF8FE: false
        default: true
        }
    }
}
