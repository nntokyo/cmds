import Foundation

/// The key bindings of a pane on the own engine: libghostty's defaults and the user's `keybind` lines (`Binding.zig`, `Keybinds` in
/// `Config.zig`). Not read: key tables (`name/…`). `global:` and `all:` work in the pane the key is pressed in only.
public struct VTKeybinds: Equatable, Sendable {
    enum Key: Hashable, Sendable {
        case physical(VTKey)
        /// The character a key makes, lower case.
        case character(UInt32)
        /// `catch_all`.
        case any

        static func folded(_ character: UInt32) -> Key {
            let lower = Unicode.Scalar(character).map { $0.properties.lowercaseMapping.unicodeScalars }
            return .character(lower?.count == 1 ? lower!.first!.value : character)
        }
    }

    struct Trigger: Hashable, Sendable {
        var key: Key
        var mods: VTKeyMods
    }

    public struct Binding: Equatable, Sendable {
        /// More than one with `chain=`.
        public var actions: [VTKeyBinding]
        /// Without `unconsumed:` the program does not get the key.
        public var consumes = true
        /// With nothing to do the key goes to the program.
        public var isPerformable = false
    }

    indirect enum Entry: Equatable, Sendable {
        case binding(Binding)
        /// The first keys of a sequence (`ctrl+a>n`).
        case sequence([Trigger: Entry])
    }

    private(set) var entries: [Trigger: Entry] = [:]
    /// Where a `chain=` line adds its action.
    private var last: [Trigger]?

    /// Those of the defaults that do something in cmds; the main menu gets its keys before them.
    public static let standard: VTKeybinds = {
        var keybinds = VTKeybinds()
        for line in [
            "copy=copy_to_clipboard", "paste=paste_from_clipboard", "performable:super+c=copy_to_clipboard",
            "performable:super+v=paste_from_clipboard", "super+a=select_all",
            "super+==increase_font_size:1", "super++=increase_font_size:1", "super+-=decrease_font_size:1", "super+0=reset_font_size",
            "performable:super+f=start_search", "performable:super+e=search_selection", "performable:super+g=navigate_search:next",
            "performable:super+shift+g=navigate_search:previous",
            "performable:super+k=clear_screen", "performable:super+j=scroll_to_selection",
            "super+home=scroll_to_top", "super+end=scroll_to_bottom", "super+page_up=scroll_page_up", "super+page_down=scroll_page_down",
            "super+arrow_up=jump_to_prompt:-1", "super+arrow_down=jump_to_prompt:1",
            "super+shift+arrow_up=jump_to_prompt:-1", "super+shift+arrow_down=jump_to_prompt:1",
            "super+arrow_right=text:\\x05", "super+arrow_left=text:\\x01", "super+backspace=text:\\x15", "alt+arrow_left=esc:b",
            "alt+arrow_right=esc:f",
            "performable:shift+arrow_left=adjust_selection:left", "performable:shift+arrow_right=adjust_selection:right",
            "performable:shift+arrow_up=adjust_selection:up", "performable:shift+arrow_down=adjust_selection:down",
            "performable:shift+page_up=adjust_selection:page_up", "performable:shift+page_down=adjust_selection:page_down",
            "performable:shift+home=adjust_selection:home", "performable:shift+end=adjust_selection:end",
        ] { keybinds.add(line) }
        keybinds.last = nil
        return keybinds
    }()

    // MARK: Lookup

    /// The key by its place, the character it made, the one without modifiers, then `catch_all`.
    static func find(_ entries: [Trigger: Entry], _ event: VTKeyEvent) -> Entry? {
        let mods = event.mods.binding
        var keys: [Key] = event.key == .unidentified ? [] : [.physical(event.key)]
        let text = String(decoding: event.text, as: UTF8.self).unicodeScalars
        if text.count == 1, let character = text.first { keys.append(.folded(character.value)) }
        if event.unshiftedCodepoint > 0 { keys.append(.folded(event.unshiftedCodepoint)) }
        for key in keys + [.any] {
            if let entry = entries[Trigger(key: key, mods: mods)] { return entry }
        }
        return entries[Trigger(key: .any, mods: [])]
    }

    // MARK: Parsing

    /// A `keybind` line's value. A wrong one changes nothing.
    mutating func add(_ value: String) {
        if value.isEmpty { return self = .standard }
        if value == "clear" { return self = VTKeybinds() }
        var rest = Substring(value), flags = Set<Substring>()
        while let colon = rest.firstIndex(of: ":"), ["all", "global", "unconsumed", "performable"].contains(rest[..<colon]) {
            guard flags.insert(rest[..<colon]).inserted else { return }
            rest = rest[rest.index(after: colon)...]
        }
        // The first `=` that is not itself a key ("=+ctrl", "ctrl+==action").
        guard let equals = rest.indices.first(where: {
            let next = rest.index(after: $0)
            return rest[$0] == "=" && (next == rest.endIndex || !"+=".contains(rest[next]))
        }), let action = VTKeyBinding(ghostty: rest[rest.index(after: equals)...]) else { return }
        let keys = rest[..<equals]
        if keys == "chain" {
            guard flags.isEmpty, action != .unbind, let last else { return }
            Self.change(&entries, last[...]) {
                guard case .binding(var binding) = $0 else { return $0 }
                binding.actions.append(action)
                return .binding(binding)
            }
            return
        }
        // A key table: "name/keys".
        if let slash = keys.firstIndex(of: "/"), slash != keys.startIndex, !keys[..<slash].contains(where: { "+>".contains($0) }) {
            last = nil
            return
        }
        let parts = keys.split(separator: ">", omittingEmptySubsequences: false), path = parts.compactMap(Self.trigger)
        guard path.count == parts.count, path.count == 1 || flags.isDisjoint(with: ["all", "global"]) else { return }
        last = action == .unbind ? nil : path
        let binding = Binding(actions: [action], consumes: !flags.contains("unconsumed") || !flags.isDisjoint(with: ["all", "global"]),
                              isPerformable: flags.contains("performable") && flags.isDisjoint(with: ["all", "global"]))
        Self.change(&entries, path[...]) { _ in action == .unbind ? nil : .binding(binding) }
    }

    /// Changes the entry at the end of `path`; what is left empty by that goes.
    private static func change(_ entries: inout [Trigger: Entry], _ path: ArraySlice<Trigger>, _ change: (Entry?) -> Entry?) {
        guard let first = path.first else { return }
        let old = entries[first]
        guard path.count > 1 else { return entries[first] = change(old) }
        var inner: [Trigger: Entry] = [:]
        if case .sequence(let entries) = old { inner = entries }
        Self.change(&inner, path.dropFirst(), change)
        if !inner.isEmpty { entries[first] = .sequence(inner) } else if case .sequence = old { entries[first] = nil }
    }

    private static func trigger(_ text: Substring) -> Trigger? {
        guard !text.isEmpty else { return nil }
        var mods: VTKeyMods = [], key: Key?
        var parts = text.split(separator: "+", omittingEmptySubsequences: false)
        // "ctrl++" is the key + with a separator before it, not two keys.
        if parts.last == "" { parts.removeLast() }
        for part in parts {
            if let mod = modifiers[part] {
                guard mods.insert(mod).inserted else { return nil }
                continue
            }
            guard key == nil else { return nil }
            if part.isEmpty { key = .folded(0x2B) } else {
                guard let found = Self.key(part) else { return nil }
                key = found
            }
        }
        return key.map { Trigger(key: $0, mods: mods) }
    }

    private static let modifiers: [Substring: VTKeyMods] = [
        "shift": .shift, "ctrl": .ctrl, "control": .ctrl, "alt": .alt, "opt": .alt, "option": .alt, "super": .command, "cmd": .command,
        "command": .command,
    ]

    private static func key(_ name: Substring) -> Key? {
        if let key = VTKey(rawValue: name.lowercased()), key != .unidentified { return .physical(key) }
        if name.unicodeScalars.count == 1 { return .folded(name.unicodeScalars.first!.value) }
        // The W3C's name: "KeyA", "ArrowUp".
        if name.utf8.allSatisfy({ (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) }) {
            let snake = name.reduce(into: "") {
                if !$0.isEmpty, $1.isUppercase || $1.isNumber { $0 += "_" }
                $0 += $1.lowercased()
            }
            if let key = VTKey(rawValue: snake), key != .unidentified { return .physical(key) }
        }
        if name == "catch_all" { return .any }
        // The names of Ghostty 1.1.
        let isPhysical = name.hasPrefix("physical:"), old = isPhysical ? name.dropFirst("physical:".count) : name
        if let digit = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine"].firstIndex(of: old) {
            return isPhysical ? VTKey(rawValue: "digit_\(digit)").map { .physical($0) } : .character(0x30 + UInt32(digit))
        }
        switch old {
        case "plus" where !isPhysical: return .character(0x2B)
        case "apostrophe": return isPhysical ? .physical(.quote) : .character(0x27)
        case "grave_accent": return .physical(.backquote)
        case "left_bracket": return .physical(.bracketLeft)
        case "right_bracket": return .physical(.bracketRight)
        case "up", "down", "left", "right": return VTKey(rawValue: "arrow_\(old)").map { .physical($0) }
        case "left_shift", "right_shift", "left_control", "right_control", "left_alt", "right_alt", "left_super", "right_super":
            let parts = old.split(separator: "_")
            return VTKey(rawValue: "\(parts[1] == "super" ? "meta" : parts[1])_\(parts[0])").map { .physical($0) }
        default:
            return old.hasPrefix("kp_") ? VTKey(rawValue: "numpad_\(old.dropFirst(3))").map { .physical($0) } : nil
        }
    }
}

/// The keys of a sequence pressed so far.
public struct VTKeySequence: Sendable {
    public enum Step: Equatable, Sendable {
        /// The key is bound to nothing.
        case none
        case binding(VTKeybinds.Binding)
        /// The first of a sequence, or the next of it.
        case waits
        /// No next key of the sequence, and `catch_all=ignore` takes it all.
        case ignored
    }

    private var entries: [VTKeybinds.Trigger: VTKeybinds.Entry]?
    /// They go to the program if the sequence comes to nothing.
    private var held: [VTKeyEvent] = []

    public init() {}

    public mutating func press(_ event: VTKeyEvent, _ keybinds: VTKeybinds) -> Step {
        let entry = VTKeybinds.find(entries ?? keybinds.entries, event), wasWaiting = entries != nil
        entries = nil
        switch entry {
        case nil:
            guard wasWaiting, case .binding(let rest) = keybinds.entries[.init(key: .any, mods: [])], rest.actions.contains(.ignore)
            else { return .none }
            held = []
            return .ignored
        case .binding(let binding): return .binding(binding)
        case .sequence(let next):
            entries = next
            held.append(event)
            return .waits
        }
    }

    /// Ends the sequence and returns the keys held back until now.
    public mutating func end() -> [VTKeyEvent] {
        defer { held = [] }
        return held
    }

    /// Ends the sequence with its binding, of which some action had something to do (`performed`) or none. `isTaken`: the program
    /// does not get the last key; `typed`: those before it that it gets now.
    public mutating func end(_ binding: VTKeybinds.Binding, performed: Bool) -> (isTaken: Bool, typed: [VTKeyEvent]) {
        let held = end()
        if binding.actions.contains(.endSequence) { return (binding.consumes, held) }
        let isTaken = binding.actions.contains(.ignore) || binding.consumes && (performed || !binding.isPerformable)
        return (isTaken, isTaken ? [] : held)
    }
}
