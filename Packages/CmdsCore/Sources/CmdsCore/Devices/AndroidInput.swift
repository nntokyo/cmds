import Foundation

/// Input for an Android emulator (#861): taps, swipes, text and keys, as the arguments after `adb -s SERIAL`.
/// Everything is checked here, before adb runs, and goes to the emulator only: `adb shell input` cannot reach the
/// Mac's own windows. Coordinates are the device's pixels, the same as a screenshot's.
public enum AndroidInput {
    public enum Problem: Error, Equatable, CustomStringConvertible, Sendable {
        case coordinate(Int)
        case duration(Int)
        case emptyText
        case textTooLong(Int)
        case textCharacter(Character)
        case percentS
        case key(String)

        public var description: String {
            switch self {
            case .coordinate(let value): "coordinate \(value) is outside 0 to \(AndroidInput.maxCoordinate)"
            case .duration(let ms): "duration \(ms) ms is outside 1 to \(AndroidInput.maxSwipeMilliseconds)"
            case .emptyText: "no text to type"
            case .textTooLong(let count): "text of \(count) characters is longer than \(AndroidInput.maxTextLength)"
            case .textCharacter(let character):
                "\(character.unicodeScalars.map { String(format: "U+%04X", $0.value) }.joined()) cannot be typed: "
                    + "adb types printable ASCII only (letters, digits, punctuation, spaces)"
            case .percentS: "\"%s\" cannot be typed (adb turns it into a space)"
            case .key(let key): "unknown key \(key): use a name (\(AndroidInput.keyNames.keys.sorted().joined(separator: ", "))), KEYCODE_… or a number"
            }
        }
    }

    public static let maxCoordinate = 20_000
    public static let maxSwipeMilliseconds = 10_000
    public static let defaultSwipeMilliseconds = 300
    public static let maxTextLength = 1_000

    /// Friendly key names → Android key codes.
    public static let keyNames: [String: String] = [
        "home": "KEYCODE_HOME", "back": "KEYCODE_BACK", "enter": "KEYCODE_ENTER", "delete": "KEYCODE_DEL",
        "backspace": "KEYCODE_DEL", "forward-delete": "KEYCODE_FORWARD_DEL", "tab": "KEYCODE_TAB",
        "escape": "KEYCODE_ESCAPE", "space": "KEYCODE_SPACE", "menu": "KEYCODE_MENU", "recents": "KEYCODE_APP_SWITCH",
        "up": "KEYCODE_DPAD_UP", "down": "KEYCODE_DPAD_DOWN", "left": "KEYCODE_DPAD_LEFT", "right": "KEYCODE_DPAD_RIGHT",
        "volume-up": "KEYCODE_VOLUME_UP", "volume-down": "KEYCODE_VOLUME_DOWN", "power": "KEYCODE_POWER",
        "search": "KEYCODE_SEARCH",
    ]

    public static func tap(x: Int, y: Int) -> Result<[String], Problem> {
        if let bad = [x, y].first(where: { !(0...maxCoordinate).contains($0) }) { return .failure(.coordinate(bad)) }
        return .success(["shell", "input", "tap", String(x), String(y)])
    }

    public static func swipe(from: (x: Int, y: Int), to: (x: Int, y: Int),
                             milliseconds: Int = defaultSwipeMilliseconds) -> Result<[String], Problem> {
        if let bad = [from.x, from.y, to.x, to.y].first(where: { !(0...maxCoordinate).contains($0) }) {
            return .failure(.coordinate(bad))
        }
        guard (1...maxSwipeMilliseconds).contains(milliseconds) else { return .failure(.duration(milliseconds)) }
        return .success(["shell", "input", "swipe", String(from.x), String(from.y), String(to.x), String(to.y),
                         String(milliseconds)])
    }

    /// `input text` into the focused field. adb joins the arguments into one line for the device's shell, so the
    /// text goes as one single-quoted word; `input` reads `%s` as a space, so spaces are sent as `%s` and a literal
    /// `%s` is refused.
    public static func text(_ text: String) -> Result<[String], Problem> {
        guard !text.isEmpty else { return .failure(.emptyText) }
        guard text.count <= maxTextLength else { return .failure(.textTooLong(text.count)) }
        if let bad = text.first(where: { character in
            !(character.unicodeScalars.count == 1 && character.unicodeScalars.allSatisfy { (0x20...0x7E).contains($0.value) })
        }) {
            return .failure(.textCharacter(bad))
        }
        guard !text.contains("%s") else { return .failure(.percentS) }
        let spaced = text.replacingOccurrences(of: " ", with: "%s")
        let quoted = "'" + spaced.replacingOccurrences(of: "'", with: "'\\''") + "'"
        return .success(["shell", "input", "text", quoted])
    }

    /// A key by name (`home`, `back`, `enter`…), `KEYCODE_…`, or its number (0 to 400).
    public static func key(_ key: String) -> Result<[String], Problem> {
        let trimmed = key.trimmingCharacters(in: .whitespaces)
        let code: String
        if let named = keyNames[trimmed.lowercased()] {
            code = named
        } else if trimmed.uppercased().hasPrefix("KEYCODE_"), trimmed.count <= 60,
                  trimmed.dropFirst("KEYCODE_".count).allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }),
                  trimmed.count > "KEYCODE_".count {
            code = trimmed.uppercased()
        } else if let number = Int(trimmed), (0...400).contains(number), String(number) == trimmed {
            code = String(number)
        } else {
            return .failure(.key(key))
        }
        return .success(["shell", "input", "keyevent", code])
    }
}
