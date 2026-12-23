// The Mac's virtual key codes as libghostty maps them (input/keycodes.zig, its `raw_entries` table: the macOS
// column to the W3C code, the code to the key). Generated from that table; keys it marks as having no Mac code
// (0xFFFF) are left out.

extension VTKey {
    /// The key of the Mac virtual key code `keyCode` (`NSEvent.keyCode`); nil for a code libghostty does not map.
    public init?(macKeyCode keyCode: UInt16) {
        guard let key = Self.macKeyCodes[keyCode] else { return nil }
        self = key
    }

    static let macKeyCodes: [UInt16: VTKey] = [
        0x00: .keyA,
        0x01: .keyS,
        0x02: .keyD,
        0x03: .keyF,
        0x04: .keyH,
        0x05: .keyG,
        0x06: .keyZ,
        0x07: .keyX,
        0x08: .keyC,
        0x09: .keyV,
        0x0A: .intlBackslash,
        0x0B: .keyB,
        0x0C: .keyQ,
        0x0D: .keyW,
        0x0E: .keyE,
        0x0F: .keyR,
        0x10: .keyY,
        0x11: .keyT,
        0x12: .digit1,
        0x13: .digit2,
        0x14: .digit3,
        0x15: .digit4,
        0x16: .digit6,
        0x17: .digit5,
        0x18: .equal,
        0x19: .digit9,
        0x1A: .digit7,
        0x1B: .minus,
        0x1C: .digit8,
        0x1D: .digit0,
        0x1E: .bracketRight,
        0x1F: .keyO,
        0x20: .keyU,
        0x21: .bracketLeft,
        0x22: .keyI,
        0x23: .keyP,
        0x24: .enter,
        0x25: .keyL,
        0x26: .keyJ,
        0x27: .quote,
        0x28: .keyK,
        0x29: .semicolon,
        0x2A: .backslash,
        0x2B: .comma,
        0x2C: .slash,
        0x2D: .keyN,
        0x2E: .keyM,
        0x2F: .period,
        0x30: .tab,
        0x31: .space,
        0x32: .backquote,
        0x33: .backspace,
        0x35: .escape,
        0x36: .metaRight,
        0x37: .metaLeft,
        0x38: .shiftLeft,
        0x39: .capsLock,
        0x3A: .altLeft,
        0x3B: .controlLeft,
        0x3C: .shiftRight,
        0x3D: .altRight,
        0x3E: .controlRight,
        0x40: .f17,
        0x41: .numpadDecimal,
        0x43: .numpadMultiply,
        0x45: .numpadAdd,
        0x47: .numLock,
        0x4B: .numpadDivide,
        0x4C: .numpadEnter,
        0x4E: .numpadSubtract,
        0x4F: .f18,
        0x50: .f19,
        0x51: .numpadEqual,
        0x52: .numpad0,
        0x53: .numpad1,
        0x54: .numpad2,
        0x55: .numpad3,
        0x56: .numpad4,
        0x57: .numpad5,
        0x58: .numpad6,
        0x59: .numpad7,
        0x5A: .f20,
        0x5B: .numpad8,
        0x5C: .numpad9,
        0x5D: .intlYen,
        0x5E: .intlRo,
        0x60: .f5,
        0x61: .f6,
        0x62: .f7,
        0x63: .f3,
        0x64: .f8,
        0x65: .f9,
        0x67: .f11,
        0x69: .f13,
        0x6A: .f16,
        0x6B: .f14,
        0x6D: .f10,
        0x6E: .contextMenu,
        0x6F: .f12,
        0x71: .f15,
        0x72: .insert,
        0x73: .home,
        0x74: .pageUp,
        0x75: .delete,
        0x76: .f4,
        0x77: .end,
        0x78: .f2,
        0x79: .pageDown,
        0x7A: .f1,
        0x7B: .arrowLeft,
        0x7C: .arrowRight,
        0x7D: .arrowDown,
        0x7E: .arrowUp,
    ]
}

extension VTKey {
    /// A modifier itself; not Caps Lock, as in libghostty (`Key.modifier`).
    public var isModifier: Bool {
        switch self {
        case .shiftLeft, .shiftRight, .controlLeft, .controlRight, .altLeft, .altRight, .metaLeft, .metaRight: true
        default: false
        }
    }

    /// An arrow that made an input method commit its text also goes to the program, except a bare left one, which the input method
    /// has used itself.
    public func goesOnAfterCommit(_ mods: VTKeyMods) -> Bool {
        switch self {
        case .arrowUp, .arrowDown, .arrowRight: true
        case .arrowLeft: !mods.binding.isEmpty
        default: false
        }
    }
}

extension VTKeyMods {
    /// `NSEvent.ModifierFlags.rawValue`, whose lower bits say which side a key is on (`NX_DEVICERSHIFTKEYMASK` and the like).
    public init(macFlags flags: UInt) {
        let bits: [(UInt, VTKeyMods)] = [(1 << 16, .capsLock), (1 << 17, .shift), (1 << 18, .ctrl), (1 << 19, .alt), (1 << 20, .command),
                                         (0x4, .rightShift), (0x2000, .rightCtrl), (0x40, .rightAlt), (0x10, .rightCommand)]
        self = bits.reduce(into: []) { if flags & $1.0 != 0 { $0.insert($1.1) } }
    }
}

extension VTKeyEvent {
    /// A modifier key's own event (`flagsChanged`; `flags` as for `VTKeyMods(macFlags:)`), where macOS says only what is held after it: a
    /// press if this key is. libghostty takes a left one let go while the right one is held for a press. nil: not a modifier key.
    public static func modifierKey(macKeyCode: UInt16, flags: UInt) -> VTKeyEvent? {
        // The modifier, this key's own bit and the one of the other side.
        let bits: (held: UInt, own: UInt, other: UInt)
        guard let key = VTKey(macKeyCode: macKeyCode) else { return nil }
        switch key {
        case .capsLock: bits = (1 << 16, 0, 0)
        case .shiftLeft: bits = (1 << 17, 0x2, 0x4)
        case .shiftRight: bits = (1 << 17, 0x4, 0x2)
        case .controlLeft: bits = (1 << 18, 0x1, 0x2000)
        case .controlRight: bits = (1 << 18, 0x2000, 0x1)
        case .altLeft: bits = (1 << 19, 0x20, 0x40)
        case .altRight: bits = (1 << 19, 0x40, 0x20)
        case .metaLeft: bits = (1 << 20, 0x8, 0x10)
        case .metaRight: bits = (1 << 20, 0x10, 0x8)
        default: return nil
        }
        // An event made by a program may say no side.
        let isHeld = flags & bits.held != 0 && (flags & bits.own != 0 || flags & bits.other == 0)
        return VTKeyEvent(action: isHeld ? .press : .release, key: key, mods: VTKeyMods(macFlags: flags))
    }
}

extension VTKeyOptions.OptionAsAlt {
    /// Without `macos-option-as-alt`: Option types characters, except on the US layouts, where hardly anybody needs them
    /// (`keyboard.zig`, `detectOptionAsAlt`). `layout`: the ID of the keyboard layout.
    public static func standard(layout: String?) -> Self {
        layout == "com.apple.keylayout.US" || layout == "com.apple.keylayout.USInternational" ? .yes : .no
    }

    /// The held Option key is Alt: the text of the key is then that without Option (`Mods.translation`).
    public func isAlt(_ mods: VTKeyMods) -> Bool {
        guard mods.contains(.alt) else { return false }
        switch self {
        case .no: return false
        case .yes: return true
        case .left: return !mods.contains(.rightAlt)
        case .right: return mods.contains(.rightAlt)
        }
    }
}
