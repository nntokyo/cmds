// xterm PC-style function keys for the key encoder (#1047): a port of libghostty's `input/function_keys.zig`.
// Entries are tried in order; the first whose modes and mods match gives the bytes.

struct FunctionKeyEntry {
    enum Mode { case any, normal, application }
    enum ModifyOtherKeys { case any, set, setOther }

    var mods: VTKeyMods = []
    /// No mods in the entry matches any mods (else: only none).
    var modsEmptyIsAny = true
    var cursor = Mode.any
    var keypad = Mode.any
    /// `.set`: only without modifyOtherKeys state 2; `.setOther`: only with it.
    var modifyOtherKeys = ModifyOtherKeys.any
    var sequence: [UInt8]
    /// The bytes with DECBKM (mode 67) on, if they differ.
    var decbkmSequence: [UInt8]?

    init(mods: VTKeyMods = [], modsEmptyIsAny: Bool = true, cursor: Mode = .any, keypad: Mode = .any,
         modifyOtherKeys: ModifyOtherKeys = .any, _ sequence: String, decbkm: String? = nil) {
        self.mods = mods
        self.modsEmptyIsAny = modsEmptyIsAny
        self.cursor = cursor
        self.keypad = keypad
        self.modifyOtherKeys = modifyOtherKeys
        self.sequence = Array(sequence.utf8)
        decbkmSequence = decbkm.map { Array($0.utf8) }
    }
}

/// The 15 modifier sets in xterm's order (their parameter is 2 + the index).
let xtermModifierSets: [VTKeyMods] = (1...15).map { bits in
    var mods = VTKeyMods()
    if bits & 1 != 0 { mods.insert(.shift) }
    if bits & 2 != 0 { mods.insert(.alt) }
    if bits & 4 != 0 { mods.insert(.ctrl) }
    if bits & 8 != 0 { mods.insert(.command) }
    return mods
}

let functionKeys: [VTKey: [FunctionKeyEntry]] = {
    let esc = "\u{1B}"
    /// One entry per modifier set, `{}` replaced by its parameter.
    func pcStyle(_ format: String, keypad: FunctionKeyEntry.Mode = .any) -> [FunctionKeyEntry] {
        xtermModifierSets.map { mods in
            FunctionKeyEntry(mods: mods, keypad: keypad, format.replacingOccurrences(of: "{}", with: "\(mods.xtermCode)"))
        }
    }
    func cursorKey(_ normal: String, _ application: String) -> [FunctionKeyEntry] {
        [FunctionKeyEntry(cursor: .normal, normal), FunctionKeyEntry(cursor: .application, application)]
    }
    func plain(_ sequence: String) -> [FunctionKeyEntry] { [FunctionKeyEntry(sequence)] }
    /// Keypad keys: SS3 forms in application mode, the character otherwise.
    func keypadKey(_ suffix: String, _ normal: String) -> [FunctionKeyEntry] {
        [FunctionKeyEntry(modsEmptyIsAny: false, keypad: .application, esc + "O" + suffix)]
            + pcStyle(esc + "O{}" + suffix, keypad: .application)
            + [FunctionKeyEntry(keypad: .normal, normal)]
    }
    /// Shift, Alt… +key for enter, escape and tab: CSI 27 ; mods ; code ~.
    func csi27(_ code: Int, from: Int = 0) -> [FunctionKeyEntry] {
        xtermModifierSets[from...].map { FunctionKeyEntry(mods: $0, "\(esc)[27;\($0.xtermCode);\(code)~") }
    }
    func mods(_ list: VTKeyMods...) -> VTKeyMods { list.reduce(into: VTKeyMods()) { $0.formUnion($1) } }

    var table: [VTKey: [FunctionKeyEntry]] = [:]
    for (key, letter) in [(VTKey.arrowUp, "A"), (.arrowDown, "B"), (.arrowRight, "C"), (.arrowLeft, "D"),
                          (.home, "H"), (.end, "F"), (.numpadUp, "A"), (.numpadDown, "B"), (.numpadRight, "C"),
                          (.numpadLeft, "D"), (.numpadBegin, "E"), (.numpadHome, "H"), (.numpadEnd, "F")] {
        table[key] = pcStyle("\(esc)[1;{}\(letter)") + cursorKey("\(esc)[\(letter)", "\(esc)O\(letter)")
    }
    for (key, code) in [(VTKey.insert, 2), (.delete, 3), (.pageUp, 5), (.pageDown, 6), (.help, 28),
                        (.contextMenu, 29), (.numpadInsert, 2), (.numpadDelete, 3), (.numpadPageUp, 5),
                        (.numpadPageDown, 6)] {
        table[key] = pcStyle("\(esc)[\(code);{}~") + plain("\(esc)[\(code)~")
    }
    table[.f1] = pcStyle("\(esc)[1;{}P") + plain("\(esc)OP")
    table[.f2] = pcStyle("\(esc)[1;{}Q") + plain("\(esc)OQ")
    table[.f3] = pcStyle("\(esc)[13;{}~") + plain("\(esc)OR")
    table[.f4] = pcStyle("\(esc)[1;{}S") + plain("\(esc)OS")
    let tilde: [(VTKey, Int)] = [(.f5, 15), (.f6, 17), (.f7, 18), (.f8, 19), (.f9, 20), (.f10, 21), (.f11, 23),
                                 (.f12, 24), (.f13, 25), (.f14, 26), (.f15, 28), (.f16, 29), (.f17, 31), (.f18, 32),
                                 (.f19, 33), (.f20, 34), (.f21, 42), (.f22, 43), (.f23, 44), (.f24, 45), (.f25, 46)]
    for (key, code) in tilde { table[key] = pcStyle("\(esc)[\(code);{}~") + plain("\(esc)[\(code)~") }

    for (key, suffix, normal) in [(VTKey.numpad0, "p", "0"), (.numpad1, "q", "1"), (.numpad2, "r", "2"),
                                  (.numpad3, "s", "3"), (.numpad4, "t", "4"), (.numpad5, "u", "5"),
                                  (.numpad6, "v", "6"), (.numpad7, "w", "7"), (.numpad8, "x", "8"),
                                  (.numpad9, "y", "9"), (.numpadDecimal, "n", "."), (.numpadDivide, "o", "/"),
                                  (.numpadMultiply, "j", "*"), (.numpadSubtract, "m", "-"), (.numpadAdd, "k", "+"),
                                  (.numpadEnter, "M", "\r")] {
        table[key] = keypadKey(suffix, normal)
    }

    // Backspace: without modifyOtherKeys the legacy bytes, with it CSI 27; ctrl alone is BS (DEL with DECBKM).
    let backspaceLegacy: [(VTKeyMods, String)] = [
        (.shift, "\u{7F}"), (.alt, "\(esc)\u{7F}"), (mods(.alt, .shift), "\(esc)\u{7F}"), (mods(.ctrl, .shift), "\u{08}"),
        (mods(.alt, .ctrl), "\(esc)\u{08}"), (mods(.alt, .shift, .ctrl), "\(esc)\u{08}"), (.command, "\u{7F}"),
        (mods(.command, .shift), "\u{7F}"), (mods(.alt, .command), "\(esc)\u{7F}"),
        (mods(.alt, .command, .shift), "\(esc)\u{7F}"), (mods(.command, .ctrl), "\u{08}"),
        (mods(.command, .ctrl, .shift), "\u{08}"), (mods(.alt, .command, .ctrl), "\(esc)\u{08}"),
        (mods(.alt, .command, .ctrl, .shift), "\(esc)\u{08}"),
    ]
    table[.backspace] = backspaceLegacy.map { FunctionKeyEntry(mods: $0.0, modifyOtherKeys: .set, $0.1) }
        + xtermModifierSets.filter { $0 != .ctrl }.map {
            FunctionKeyEntry(mods: $0, modifyOtherKeys: .setOther, "\(esc)[27;\($0.xtermCode);127~")
        }
        + [FunctionKeyEntry(mods: .ctrl, "\u{08}", decbkm: "\u{7F}"), FunctionKeyEntry("\u{7F}", decbkm: "\u{08}")]

    // Tab: shift+tab is CSI Z and alt+tab ESC tab without modifyOtherKeys.
    table[.tab] = [FunctionKeyEntry(mods: .shift, modifyOtherKeys: .set, "\(esc)[Z"),
                   FunctionKeyEntry(mods: .alt, modifyOtherKeys: .set, "\(esc)\t"),
                   FunctionKeyEntry(mods: .shift, modifyOtherKeys: .setOther, "\(esc)[27;2;9~"),
                   FunctionKeyEntry(mods: .alt, modifyOtherKeys: .setOther, "\(esc)[27;3;9~")]
        + csi27(9, from: 2) + plain("\t")

    // Enter and escape: shift always CSI 27; alt is ESC-prefixed without modifyOtherKeys.
    for (key, code, byte) in [(VTKey.enter, 13, "\r"), (.escape, 27, esc)] {
        table[key] = [FunctionKeyEntry(mods: .shift, "\(esc)[27;2;\(code)~"),
                      FunctionKeyEntry(mods: .alt, modifyOtherKeys: .set, esc + byte),
                      FunctionKeyEntry(mods: .alt, modifyOtherKeys: .setOther, "\(esc)[27;3;\(code)~")]
            + csi27(code, from: 2) + plain(byte)
    }
    return table
}()
