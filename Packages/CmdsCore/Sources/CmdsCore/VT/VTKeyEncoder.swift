// The key encoder of the own terminal engine (#1047, docs/internals/terminal-engine.md stage 3): a key event and the
// terminal's modes in, the bytes for the program out. A port of libghostty's `input/key_encode.zig` (legacy keys,
// xterm modifyOtherKeys state 2, fixterms CSI u, the kitty keyboard protocol) with its macOS choices, held to the
// bytes of libghostty's own tests (VTFixtures/key-encode.json).

/// A physical key, whatever the layout, named as libghostty names it (`input/key.zig` `Key`; raw values are those
/// names).
public enum VTKey: String, Sendable, CaseIterable {
    case unidentified, backquote, backslash, bracketLeft = "bracket_left", bracketRight = "bracket_right", comma
    case digit0 = "digit_0", digit1 = "digit_1", digit2 = "digit_2", digit3 = "digit_3", digit4 = "digit_4"
    case digit5 = "digit_5", digit6 = "digit_6", digit7 = "digit_7", digit8 = "digit_8", digit9 = "digit_9", equal
    case intlBackslash = "intl_backslash", intlRo = "intl_ro", intlYen = "intl_yen", keyA = "key_a", keyB = "key_b"
    case keyC = "key_c", keyD = "key_d", keyE = "key_e", keyF = "key_f", keyG = "key_g", keyH = "key_h"
    case keyI = "key_i", keyJ = "key_j", keyK = "key_k", keyL = "key_l", keyM = "key_m", keyN = "key_n"
    case keyO = "key_o", keyP = "key_p", keyQ = "key_q", keyR = "key_r", keyS = "key_s", keyT = "key_t"
    case keyU = "key_u", keyV = "key_v", keyW = "key_w", keyX = "key_x", keyY = "key_y", keyZ = "key_z", minus
    case period, quote, semicolon, slash, altLeft = "alt_left", altRight = "alt_right", backspace
    case capsLock = "caps_lock", contextMenu = "context_menu", controlLeft = "control_left"
    case controlRight = "control_right", enter, metaLeft = "meta_left", metaRight = "meta_right"
    case shiftLeft = "shift_left", shiftRight = "shift_right", space, tab, convert, kanaMode = "kana_mode"
    case nonConvert = "non_convert", delete, end, help, home, insert, pageDown = "page_down", pageUp = "page_up"
    case arrowDown = "arrow_down", arrowLeft = "arrow_left", arrowRight = "arrow_right", arrowUp = "arrow_up"
    case numLock = "num_lock", numpad0 = "numpad_0", numpad1 = "numpad_1", numpad2 = "numpad_2"
    case numpad3 = "numpad_3", numpad4 = "numpad_4", numpad5 = "numpad_5", numpad6 = "numpad_6"
    case numpad7 = "numpad_7", numpad8 = "numpad_8", numpad9 = "numpad_9", numpadAdd = "numpad_add"
    case numpadBackspace = "numpad_backspace", numpadClear = "numpad_clear", numpadClearEntry = "numpad_clear_entry"
    case numpadComma = "numpad_comma", numpadDecimal = "numpad_decimal", numpadDivide = "numpad_divide"
    case numpadEnter = "numpad_enter", numpadEqual = "numpad_equal", numpadMemoryAdd = "numpad_memory_add"
    case numpadMemoryClear = "numpad_memory_clear", numpadMemoryRecall = "numpad_memory_recall"
    case numpadMemoryStore = "numpad_memory_store", numpadMemorySubtract = "numpad_memory_subtract"
    case numpadMultiply = "numpad_multiply", numpadParenLeft = "numpad_paren_left"
    case numpadParenRight = "numpad_paren_right", numpadSubtract = "numpad_subtract"
    case numpadSeparator = "numpad_separator", numpadUp = "numpad_up", numpadDown = "numpad_down"
    case numpadRight = "numpad_right", numpadLeft = "numpad_left", numpadBegin = "numpad_begin"
    case numpadHome = "numpad_home", numpadEnd = "numpad_end", numpadInsert = "numpad_insert"
    case numpadDelete = "numpad_delete", numpadPageUp = "numpad_page_up", numpadPageDown = "numpad_page_down"
    case escape, f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, f12, f13, f14, f15, f16, f17, f18, f19, f20, f21, f22
    case f23, f24, f25, fnLock = "fn_lock", printScreen = "print_screen", scrollLock = "scroll_lock", pause
    case browserBack = "browser_back", browserFavorites = "browser_favorites", browserForward = "browser_forward"
    case browserHome = "browser_home", browserRefresh = "browser_refresh", browserSearch = "browser_search"
    case browserStop = "browser_stop", eject, launchApp1 = "launch_app_1", launchApp2 = "launch_app_2"
    case launchMail = "launch_mail", mediaPlayPause = "media_play_pause", mediaSelect = "media_select"
    case mediaStop = "media_stop", mediaTrackNext = "media_track_next", mediaTrackPrevious = "media_track_previous"
    case power, sleep, audioVolumeDown = "audio_volume_down", audioVolumeMute = "audio_volume_mute"
    case audioVolumeUp = "audio_volume_up", wakeUp = "wake_up", copy, cut, paste

    /// The character the key stands for on a US layout; nil for keys that do not print.
    var codepoint: UInt32? {
        switch self {
        case .keyA, .keyB, .keyC, .keyD, .keyE, .keyF, .keyG, .keyH, .keyI, .keyJ, .keyK, .keyL, .keyM, .keyN, .keyO,
             .keyP, .keyQ, .keyR, .keyS, .keyT, .keyU, .keyV, .keyW, .keyX, .keyY, .keyZ:
            return UInt32(rawValue.utf8.last!)
        case .digit0, .digit1, .digit2, .digit3, .digit4, .digit5, .digit6, .digit7, .digit8, .digit9,
             .numpad0, .numpad1, .numpad2, .numpad3, .numpad4, .numpad5, .numpad6, .numpad7, .numpad8, .numpad9:
            return UInt32(rawValue.utf8.last!)
        case .semicolon: return 0x3B
        case .space: return 0x20
        case .quote: return 0x27
        case .comma: return 0x2C
        case .backquote: return 0x60
        case .period, .numpadDecimal: return 0x2E
        case .slash, .numpadDivide: return 0x2F
        case .minus, .numpadSubtract: return 0x2D
        case .equal, .numpadEqual: return 0x3D
        case .bracketLeft: return 0x5B
        case .bracketRight: return 0x5D
        case .backslash: return 0x5C
        case .tab: return 0x09
        case .numpadMultiply: return 0x2A
        case .numpadAdd: return 0x2B
        default: return nil
        }
    }
}

/// Modifier keys held during a key event, with the same bits as libghostty's `Mods`: the four keys, the two locks,
/// and which side each key was pressed on (set: the right one).
public struct VTKeyMods: OptionSet, Sendable, Hashable {
    public let rawValue: UInt16
    public init(rawValue: UInt16) { self.rawValue = rawValue }

    public static let shift = VTKeyMods(rawValue: 1 << 0)
    public static let ctrl = VTKeyMods(rawValue: 1 << 1)
    public static let alt = VTKeyMods(rawValue: 1 << 2)
    /// Command on a Mac.
    public static let command = VTKeyMods(rawValue: 1 << 3)
    public static let capsLock = VTKeyMods(rawValue: 1 << 4)
    public static let numLock = VTKeyMods(rawValue: 1 << 5)
    public static let rightShift = VTKeyMods(rawValue: 1 << 6)
    public static let rightCtrl = VTKeyMods(rawValue: 1 << 7)
    public static let rightAlt = VTKeyMods(rawValue: 1 << 8)
    public static let rightCommand = VTKeyMods(rawValue: 1 << 9)

    /// Only the four keys: no locks, no sides.
    var binding: VTKeyMods { intersection([.shift, .ctrl, .alt, .command]) }

    /// The xterm modifier parameter (1 + shift 1, alt 2, ctrl 4, command 8) of the four keys.
    var xtermCode: Int {
        1 + (contains(.shift) ? 1 : 0) + (contains(.alt) ? 2 : 0) + (contains(.ctrl) ? 4 : 0)
            + (contains(.command) ? 8 : 0)
    }
}

/// A key press, repeat or release as the view reports it.
public struct VTKeyEvent: Sendable {
    public enum Action: Sendable { case press, release, repeated }

    public var action: Action
    public var key: VTKey
    public var mods: VTKeyMods
    /// The mods the layout used up to make `text` (Option for "é"); meaningless without text.
    public var consumedMods: VTKeyMods
    /// In the middle of a dead-key or input-method composition.
    public var composing: Bool
    /// The text the key made, as UTF-8 (may be empty, and is not trusted to be valid).
    public var text: [UInt8]
    /// The character of the key without shift (shift+a: "a"); 0: none.
    public var unshiftedCodepoint: UInt32

    public init(action: Action = .press, key: VTKey = .unidentified, mods: VTKeyMods = [],
                consumedMods: VTKeyMods = [], composing: Bool = false, text: [UInt8] = [],
                unshiftedCodepoint: UInt32 = 0) {
        self.action = action
        self.key = key
        self.mods = mods
        self.consumedMods = consumedMods
        self.composing = composing
        self.text = text
        self.unshiftedCodepoint = unshiftedCodepoint
    }

    /// The mods that count for the encoding: those the text did not use up.
    var effectiveMods: VTKeyMods { text.isEmpty ? mods : mods.subtracting(consumedMods) }
}

/// What the key encoding depends on: the terminal's modes and the person's Option-as-Alt setting.
public struct VTKeyOptions: Sendable, Equatable {
    /// Which Option keys act as Alt (sending ESC-prefixed keys) instead of typing characters.
    public enum OptionAsAlt: Sendable { case no, yes, left, right }

    /// DECCKM (mode 1).
    public var cursorKeyApplication = false
    /// DECKPAM / mode 66.
    public var keypadKeyApplication = false
    /// DECBKM (mode 67): backspace sends BS instead of DEL.
    public var backarrowKeyMode = false
    /// Mode 1035.
    public var ignoreKeypadWithNumlock = false
    /// Mode 1036.
    public var altEscPrefix = false
    /// xterm modifyOtherKeys state 2 (CSI > 4 ; 2 m).
    public var modifyOtherKeysState2 = false
    /// Kitty keyboard flags (0: legacy keys).
    public var kittyFlags = 0
    public var optionAsAlt = OptionAsAlt.no

    public init() {}
}

/// Kitty keyboard protocol flags (CSI > flags u).
enum VTKittyFlag {
    static let disambiguate = 1, reportEvents = 2, reportAlternates = 4, reportAll = 8, reportAssociated = 16
}

public enum VTKeyEncoder {
    /// The bytes for the event (often none: releases, dead keys, Command shortcuts).
    public static func encode(_ event: VTKeyEvent, _ options: VTKeyOptions) -> [UInt8] {
        // The protocol has 5 flags (libghostty's is a u5): other bits do not turn it on.
        var options = options
        options.kittyFlags &= 0x1F
        return options.kittyFlags != 0 ? kitty(event, options) : legacy(event, options)
    }

    // MARK: Kitty

    static func kitty(_ event: VTKeyEvent, _ options: VTKeyOptions) -> [UInt8] {
        let flags = options.kittyFlags
        if flags == 0 { return legacy(event, options) }
        func has(_ flag: Int) -> Bool { flags & flag != 0 }

        // Only presses, unless events are reported; enter, backspace and tab release only with "report all".
        if event.action == .release {
            guard has(VTKittyFlag.reportEvents) else { return [] }
            if !has(VTKittyFlag.reportAll), [.enter, .backspace, .tab].contains(event.key) { return [] }
        }

        let allMods = event.mods
        let bindingMods = event.effectiveMods.binding

        // The functional keys' table first, else the key's unshifted character.
        var entry = kittyEntries[event.key]
        if entry == nil, event.unshiftedCodepoint > 0 {
            entry = KittyEntry(code: event.unshiftedCodepoint, final: UInt8(ascii: "u"), modifier: false)
        }

        if event.composing {
            // While composing only plain modifiers are sent.
            guard entry?.modifier == true else { return [] }
        } else {
            // An input method's confirming enter still sends its text.
            if !event.text.isEmpty, event.key == .enter || event.key == .backspace, !isControl(event.text) {
                return event.key == .backspace ? [] : event.text
            }
            if !has(VTKittyFlag.reportAll) {
                // Enter, tab and backspace stay legacy, so a shell can still be used after a crash left the mode on.
                if bindingMods.isEmpty {
                    switch event.key {
                    case .enter: return [0x0D]
                    case .tab: return [0x09]
                    case .backspace: return [0x7F]
                    default: break
                    }
                }
                // Unmodified printable text goes as it is (releases are encoded below).
                if !event.text.isEmpty, bindingMods.isEmpty, event.action != .release,
                   let scalars = scalars(event.text), !scalars.contains(where: isControl) {
                    return event.text
                }
            }
        }

        guard let entry else {
            // No key to report: plain text (composed or from an input method) still reaches the program.
            if event.action == .release || event.text.isEmpty { return [] }
            return event.text
        }
        if entry.modifier, !has(VTKittyFlag.reportAll) { return [] }

        var sequence = KittySequence(key: entry.code, final: entry.final, mods: KittyMods(allMods))
        if has(VTKittyFlag.reportEvents) {
            switch event.action {
            case .press: sequence.event = .press
            case .repeated: sequence.event = .repeated
            case .release: sequence.event = .release
            }
        }
        if has(VTKittyFlag.reportAlternates), !isControl(sequence.key), let scalars = scalars(event.text) {
            if let first = scalars.first {
                if first != sequence.key, sequence.mods.contains(.shift) { sequence.shifted = first }
                if let base = event.key.codepoint, base != sequence.key, first != base, scalars.count == 1 {
                    sequence.base = base
                }
            } else if let base = event.key.codepoint, base != sequence.key {
                sequence.base = base
            }
        }
        if has(VTKittyFlag.reportAssociated), sequence.event != .release {
            // Option types characters on a Mac unless it is set to act as Alt.
            let altPreventsText: Bool
            switch options.optionAsAlt {
            case .left: altPreventsText = !allMods.contains(.rightAlt)
            case .right: altPreventsText = allMods.contains(.rightAlt)
            case .yes: altPreventsText = true
            case .no: altPreventsText = false
            }
            if !sequence.mods.preventsText(altPreventsText: altPreventsText) { sequence.text = event.text }
        }
        return sequence.encoded()
    }

    // MARK: Legacy

    /// Traditional keys plus xterm's modifyOtherKeys and fixterms' CSI u: extensions that change nothing a program
    /// relies on, so they combine.
    static func legacy(_ event: VTKeyEvent, _ options: VTKeyOptions) -> [UInt8] {
        let allMods = event.mods
        let bindingMods = event.effectiveMods.binding
        guard event.action == .press || event.action == .repeated, !event.composing else { return [] }

        if let sequence = pcStyleFunctionKey(event.key, allMods, options) {
            // With text, backspace, enter and escape belong to the input method (Japanese escape cancels, Korean
            // backspace deletes one preedit character): backspace sends nothing, enter and escape send the text.
            if !event.text.isEmpty, [.backspace, .enter, .escape].contains(event.key), !isControl(event.text) {
                if event.key == .backspace { return [] }
            } else {
                return sequence
            }
        }

        // modifyOtherKeys state 2: CSI 27 for a character with modifiers, before Ctrl+<char> becomes a C0 byte.
        if options.modifyOtherKeysState2, let scalars = scalars(event.text), scalars.count == 1 {
            let codepoint = scalars[0]
            var mods = event.mods.binding
            switch options.optionAsAlt {
            case .no: mods.remove(.alt)
            case .yes: break
            case .left: if event.mods.contains(.rightAlt) { mods.remove(.alt) }
            case .right: if !event.mods.contains(.rightAlt) { mods.remove(.alt) }
            }
            // xterm's ModifyOtherKeys: control-range input, anything but shift, or shift+space.
            let modify = (0x40...0x7F).contains(codepoint) || !mods.subtracting(.shift).isEmpty || codepoint == 0x20
            if modify, !mods.isEmpty { return Array("\u{1B}[27;\(mods.xtermCode);\(codepoint)~".utf8) }
        }

        if let byte = ctrlSequence(event.key, event.text, event.unshiftedCodepoint, allMods) {
            return bindingMods.contains(.alt) ? [0x1B, byte] : [byte]
        }

        // Without text only the Alt prefix of the unshifted character is left.
        if event.text.isEmpty { return legacyAltPrefix(event, bindingMods, allMods, options) ?? [] }

        // fixterms CSI u for ctrl with a character Ctrl did not turn into a C0 byte.
        if event.mods.contains(.ctrl), let scalars = scalars(event.text), scalars.count == 1 {
            var mods = event.mods.intersection([.shift, .alt, .ctrl])
            var char = scalars[0]
            // Shifted letters go lowercase (as kitty, not fixterms) so programs see shift+letter plainly.
            if (0x41...0x5A).contains(char), mods.contains(.shift) { char += 0x20 }
            // Shift counts only when it did not make the character.
            if event.unshiftedCodepoint != char { mods.remove(.shift) }
            let code = 1 + (mods.contains(.shift) ? 1 : 0) + (mods.contains(.alt) ? 2 : 0) + (mods.contains(.ctrl) ? 4 : 0)
            return Array("\u{1B}[\(char);\(code)u".utf8)
        }

        if let prefixed = legacyAltPrefix(event, bindingMods, allMods, options) { return prefixed }

        // Command+key types nothing on a Mac (TextEdit, Terminal and iTerm2 alike).
        if allMods.contains(.command) { return [] }
        return event.text
    }

    /// ESC and the character for Alt+key when mode 1036 is on and Option acts as Alt; nil: not this case.
    private static func legacyAltPrefix(_ event: VTKeyEvent, _ bindingMods: VTKeyMods, _ mods: VTKeyMods,
                                        _ options: VTKeyOptions) -> [UInt8]? {
        guard bindingMods.contains(.alt), options.altEscPrefix else { return nil }
        switch options.optionAsAlt {
        case .no: return nil
        case .left: if mods.contains(.rightAlt) { return nil }
        case .right: if !mods.contains(.rightAlt) { return nil }
        case .yes: break
        }
        // One byte is already the text to prefix (keeps shifted punctuation).
        if event.text.count == 1 { return [0x1B] + event.text }
        // Option may have turned the key into another character: use the physical key's unshifted one.
        if event.unshiftedCodepoint > 0 {
            guard let scalar = Unicode.Scalar(event.unshiftedCodepoint) else { return nil }
            return [0x1B] + Array(String(Character(scalar)).utf8)
        }
        if !event.text.isEmpty { return [0x1B] + event.text }
        return nil
    }

    /// The xterm PC-style function key sequence for the key and modes, if the table has one.
    static func pcStyleFunctionKey(_ key: VTKey, _ mods: VTKeyMods, _ options: VTKeyOptions) -> [UInt8]? {
        let binding = mods.binding
        // With 1035 on the keypad is always numeric.
        let keypadApplication = options.ignoreKeypadWithNumlock ? false : options.keypadKeyApplication
        for entry in functionKeys[key] ?? [] {
            switch entry.cursor {
            case .any: break
            case .normal: if options.cursorKeyApplication { continue }
            case .application: if !options.cursorKeyApplication { continue }
            }
            switch entry.keypad {
            case .any: break
            case .normal: if keypadApplication { continue }
            case .application: if !keypadApplication { continue }
            }
            switch entry.modifyOtherKeys {
            case .any: break
            case .set: if options.modifyOtherKeysState2 { continue }
            case .setOther: if !options.modifyOtherKeysState2 { continue }
            }
            if entry.mods.isEmpty {
                if !binding.isEmpty, !entry.modsEmptyIsAny { continue }
            } else if entry.mods != binding {
                continue
            }
            if options.backarrowKeyMode, let sequence = entry.decbkmSequence { return sequence }
            return entry.sequence
        }
        return nil
    }

    /// The C0 byte for Ctrl+key (Ctrl+C: 0x03), as kitty maps them; nil when the event is not one.
    static func ctrlSequence(_ key: VTKey, _ text: [UInt8], _ unshiftedCodepoint: UInt32, _ mods: VTKeyMods) -> UInt8? {
        guard mods.contains(.ctrl) else { return nil }
        // Alt does not matter here; the ESC prefix is added by the caller.
        var unset = mods.binding
        unset.remove(.alt)
        var char: UInt8
        if text.count == 1 {
            char = text[0]
        } else if let codepoint = key.codepoint, codepoint <= 0xFF {
            // A layout's own letter on a US key (Russian "с" on C) is Ctrl+C, but only with Ctrl alone.
            guard unset == .ctrl else { return nil }
            char = UInt8(codepoint)
        } else {
            return nil
        }
        // Shift outside A-Z made the character (ctrl+shift+- is ctrl+_), except fixterms' '@'.
        if unset.contains(.shift), !(0x41...0x5A).contains(char), char != UInt8(ascii: "@") { unset.remove(.shift) }
        // Caps Lock: use the unshifted letter.
        if (0x41...0x5A).contains(char), unshiftedCodepoint > 0, unshiftedCodepoint <= 0xFF {
            char = UInt8(unshiftedCodepoint)
        }
        guard unset == .ctrl else { return nil }
        switch char {
        case UInt8(ascii: " "), UInt8(ascii: "2"), UInt8(ascii: "@"): return 0
        case UInt8(ascii: "/"), UInt8(ascii: "7"), UInt8(ascii: "_"): return 31
        case UInt8(ascii: "0"): return 48
        case UInt8(ascii: "1"): return 49
        case UInt8(ascii: "3"): return 27
        case UInt8(ascii: "4"), UInt8(ascii: "\\"): return 28
        case UInt8(ascii: "5"), UInt8(ascii: "]"): return 29
        case UInt8(ascii: "6"), UInt8(ascii: "^"), UInt8(ascii: "~"): return 30
        case UInt8(ascii: "8"), UInt8(ascii: "?"): return 127
        case UInt8(ascii: "9"): return 57
        // i, m and [ are left to CSI u (fixterms).
        case UInt8(ascii: "i"), UInt8(ascii: "m"): return nil
        case UInt8(ascii: "a")...UInt8(ascii: "z"): return char - UInt8(ascii: "a") + 1
        default: return nil
        }
    }

    // MARK: Helpers

    /// The scalars of valid UTF-8; nil if it is not valid.
    static func scalars(_ bytes: [UInt8]) -> [UInt32]? {
        var iterator = bytes.makeIterator(), decoder = UTF8(), result: [UInt32] = []
        while true {
            switch decoder.decode(&iterator) {
            case .scalarValue(let scalar): result.append(scalar.value)
            case .emptyInput: return result
            case .error: return nil
            }
        }
    }

    static func isControl(_ codepoint: UInt32) -> Bool { codepoint < 0x20 || codepoint == 0x7F }

    /// One byte that is a control character.
    static func isControl(_ text: [UInt8]) -> Bool { text.count == 1 && isControl(UInt32(text[0])) }
}

// MARK: Kitty sequences

/// Kitty's modifier bits (shift 1, alt 2, ctrl 4, super 8, hyper 16, meta 32, caps lock 64, num lock 128).
struct KittyMods: OptionSet {
    let rawValue: Int
    static let shift = KittyMods(rawValue: 1), alt = KittyMods(rawValue: 2), ctrl = KittyMods(rawValue: 4)
    static let command = KittyMods(rawValue: 8), hyper = KittyMods(rawValue: 16), meta = KittyMods(rawValue: 32)
    static let capsLock = KittyMods(rawValue: 64), numLock = KittyMods(rawValue: 128)

    init(rawValue: Int) { self.rawValue = rawValue }

    init(_ mods: VTKeyMods) {
        var result = KittyMods()
        if mods.contains(.shift) { result.insert(.shift) }
        if mods.contains(.alt) { result.insert(.alt) }
        if mods.contains(.ctrl) { result.insert(.ctrl) }
        if mods.contains(.command) { result.insert(.command) }
        if mods.contains(.capsLock) { result.insert(.capsLock) }
        if mods.contains(.numLock) { result.insert(.numLock) }
        self = result
    }

    /// Whether the mods stop the key from typing text (Alt only when Option acts as Alt).
    func preventsText(altPreventsText: Bool) -> Bool {
        (contains(.alt) && altPreventsText) || !intersection([.ctrl, .command, .hyper, .meta]).isEmpty
    }
}

/// CSI unicode-key-code:alternate-key-codes ; modifiers:event-type ; text-as-codepoints u
struct KittySequence {
    enum Event: Int { case none = 0, press = 1, repeated = 2, release = 3 }

    var key: UInt32
    var final: UInt8
    var mods = KittyMods()
    var event = Event.none
    var shifted: UInt32?
    var base: UInt32?
    var text: [UInt8] = []

    func encoded() -> [UInt8] {
        let mods = self.mods.rawValue + 1
        guard final == UInt8(ascii: "u") || final == UInt8(ascii: "~") else {
            // Keys with a letter final (arrows, F1-F4, home, end): CSI 1 ; mods letter.
            if event != .none { return Array("\u{1B}[1;\(mods):\(event.rawValue)".utf8) + [final] }
            if mods > 1 { return Array("\u{1B}[1;\(mods)".utf8) + [final] }
            return [0x1B, UInt8(ascii: "["), final]
        }
        var out = "\u{1B}[\(key)"
        if let shifted { out += ":\(shifted)" }
        if let base { out += shifted == nil ? "::\(base)" : ":\(base)" }
        var emittedMods = false
        if event != .none, event != .press {
            out += ";\(mods):\(event.rawValue)"
            emittedMods = true
        } else if mods > 1 {
            out += ";\(mods)"
            emittedMods = true
        }
        if !text.isEmpty, let scalars = VTKeyEncoder.scalars(text) {
            var count = 0
            for scalar in scalars where !VTKeyEncoder.isControl(scalar) {
                out += count == 0 ? (emittedMods ? ";" : ";;") : ":"
                out += "\(scalar)"
                count += 1
            }
        }
        return Array(out.utf8) + [final]
    }
}

struct KittyEntry {
    let code: UInt32
    let final: UInt8
    /// A modifier key itself (shift, ctrl…): reported only with "report all".
    let modifier: Bool
}

/// Kitty's functional keys (`input/kitty.zig`).
let kittyEntries: [VTKey: KittyEntry] = {
    let u = UInt8(ascii: "u"), tilde = UInt8(ascii: "~")
    func letter(_ c: Character) -> UInt8 { c.asciiValue! }
    var table: [VTKey: KittyEntry] = [
        .escape: KittyEntry(code: 27, final: u, modifier: false),
        .enter: KittyEntry(code: 13, final: u, modifier: false),
        .tab: KittyEntry(code: 9, final: u, modifier: false),
        .backspace: KittyEntry(code: 127, final: u, modifier: false),
        .insert: KittyEntry(code: 2, final: tilde, modifier: false),
        .delete: KittyEntry(code: 3, final: tilde, modifier: false),
        .arrowLeft: KittyEntry(code: 1, final: letter("D"), modifier: false),
        .arrowRight: KittyEntry(code: 1, final: letter("C"), modifier: false),
        .arrowUp: KittyEntry(code: 1, final: letter("A"), modifier: false),
        .arrowDown: KittyEntry(code: 1, final: letter("B"), modifier: false),
        .pageUp: KittyEntry(code: 5, final: tilde, modifier: false),
        .pageDown: KittyEntry(code: 6, final: tilde, modifier: false),
        .home: KittyEntry(code: 1, final: letter("H"), modifier: false),
        .end: KittyEntry(code: 1, final: letter("F"), modifier: false),
        .capsLock: KittyEntry(code: 57358, final: u, modifier: true),
        .scrollLock: KittyEntry(code: 57359, final: u, modifier: false),
        .numLock: KittyEntry(code: 57360, final: u, modifier: true),
        .printScreen: KittyEntry(code: 57361, final: u, modifier: false),
        .pause: KittyEntry(code: 57362, final: u, modifier: false),
        .f1: KittyEntry(code: 1, final: letter("P"), modifier: false),
        .f2: KittyEntry(code: 1, final: letter("Q"), modifier: false),
        .f3: KittyEntry(code: 13, final: tilde, modifier: false),
        .f4: KittyEntry(code: 1, final: letter("S"), modifier: false),
        .f5: KittyEntry(code: 15, final: tilde, modifier: false),
        .f6: KittyEntry(code: 17, final: tilde, modifier: false),
        .f7: KittyEntry(code: 18, final: tilde, modifier: false),
        .f8: KittyEntry(code: 19, final: tilde, modifier: false),
        .f9: KittyEntry(code: 20, final: tilde, modifier: false),
        .f10: KittyEntry(code: 21, final: tilde, modifier: false),
        .f11: KittyEntry(code: 23, final: tilde, modifier: false),
        .f12: KittyEntry(code: 24, final: tilde, modifier: false),
        .shiftLeft: KittyEntry(code: 57441, final: u, modifier: true),
        .shiftRight: KittyEntry(code: 57447, final: u, modifier: true),
        .controlLeft: KittyEntry(code: 57442, final: u, modifier: true),
        .controlRight: KittyEntry(code: 57448, final: u, modifier: true),
        .metaLeft: KittyEntry(code: 57444, final: u, modifier: true),
        .metaRight: KittyEntry(code: 57450, final: u, modifier: true),
        .altLeft: KittyEntry(code: 57443, final: u, modifier: true),
        .altRight: KittyEntry(code: 57449, final: u, modifier: true),
    ]
    let functions: [VTKey] = [.f13, .f14, .f15, .f16, .f17, .f18, .f19, .f20, .f21, .f22, .f23, .f24, .f25]
    for (offset, key) in functions.enumerated() { table[key] = KittyEntry(code: 57376 + UInt32(offset), final: u, modifier: false) }
    let keypad: [VTKey] = [
        .numpad0, .numpad1, .numpad2, .numpad3, .numpad4, .numpad5, .numpad6, .numpad7, .numpad8, .numpad9,
        .numpadDecimal, .numpadDivide, .numpadMultiply, .numpadSubtract, .numpadAdd, .numpadEnter, .numpadEqual,
        .numpadSeparator, .numpadLeft, .numpadRight, .numpadUp, .numpadDown, .numpadPageUp, .numpadPageDown,
        .numpadHome, .numpadEnd, .numpadInsert, .numpadDelete, .numpadBegin,
    ]
    for (offset, key) in keypad.enumerated() { table[key] = KittyEntry(code: 57399 + UInt32(offset), final: u, modifier: false) }
    return table
}()
