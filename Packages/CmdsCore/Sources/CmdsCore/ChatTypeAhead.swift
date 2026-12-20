import Foundation

/// A key pressed while a text of the chat view's conversation has the keys (text clicked or selected, #1028): whether
/// it is typing meant for the message box. Typing and ⌘V go to the box (the conversation's texts take no input, so
/// the key would be lost); ⌘C, ⌘A, the arrows (moving or growing the selection), Page Up / Down, Home / End, Esc,
/// Tab, Return, Delete and other shortcuts stay where they are.
public enum ChatTypeAhead {
    /// - Parameters:
    ///   - characters: the key's text (`NSEvent.characters`); empty for a dead key (⌥E before the vowel).
    ///   - ignoringModifiers: the key's text without its modifiers but Shift (`charactersIgnoringModifiers`).
    ///   - command: ⌘ held. Only ⌘V (and ⇧⌘V, ⌥⇧⌘V: paste and match style) goes to the box.
    ///   - control: ⌃ held: an editing or terminal shortcut, never typing.
    public static func goesToMessageBox(characters: String?, ignoringModifiers: String?,
                                        command: Bool, control: Bool) -> Bool {
        if control { return false }
        if command { return ignoringModifiers?.lowercased() == "v" }
        // A dead key gives no text yet: what it starts (the accent) is typing when its key is.
        let text = characters?.isEmpty == false ? characters : ignoringModifiers
        guard let text, !text.isEmpty else { return false }
        return text.unicodeScalars.allSatisfy(isTyped)
    }

    /// Text, not a control character (Esc, Tab, Return, Delete, Enter) or one of AppKit's function keys (arrows,
    /// Page Up / Down, Home / End, F1…, forward delete: U+F700–U+F8FF).
    private static func isTyped(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0..<0x20, 0x7F, 0x80..<0xA0, 0xF700...0xF8FF: false
        default: true
        }
    }
}
