/// The keys a person holds down, as far as releases need them: a program that asked for releases (Kitty's keyboard protocol) gets none
/// for a key that did something here, and those of the key pressed last and of the held modifiers when the view loses the keyboard
/// (`Surface.zig`, `last_trigger`, `pressed_key`). Better than there: the key pressed last stays so when another is let go, and a
/// key that did something here is known also when its modifiers were let go first.
public struct VTHeldKeys: Sendable {
    /// Keys whose last press did something here.
    private var taken: Set<VTKey> = []
    /// The release of the key pressed last, with the modifiers of the last event; `.unidentified` once it was let go.
    private var last: VTKeyEvent?

    public init() {}

    /// The press of this key did something here and was not sent.
    public mutating func take(_ key: VTKey) { taken.insert(key) }

    /// An event for the program. False: the release of a key that did something here.
    public mutating func send(_ event: VTKeyEvent) -> Bool {
        guard event.action != .release else {
            // Not forgotten until the next press: macOS may send a release twice.
            if event.key != .unidentified, taken.contains(event.key) { return false }
            if let last { note(last.key == event.key ? .unidentified : last.key, event.mods, last.unshiftedCodepoint) }
            return true
        }
        // Text of no key.
        guard event.key != .unidentified else { return true }
        // The input method has the key: the program is not told of it.
        if event.composing {
            taken.insert(event.key)
            return true
        }
        taken.remove(event.key)
        note(event.key, event.mods, event.unshiftedCodepoint)
        return true
    }

    private mutating func note(_ key: VTKey, _ mods: VTKeyMods, _ codepoint: UInt32) {
        last = key == .unidentified && mods.binding.isEmpty
            ? nil : VTKeyEvent(action: .release, key: key, mods: mods, unshiftedCodepoint: codepoint)
    }

    /// The releases of what is held: nothing is heard of it once another view has the keyboard. Of a modifier both sides.
    public mutating func releaseAll() -> [VTKeyEvent] {
        guard var event = last else { return [] }
        last = nil
        let key = event.key
        var releases = key == .unidentified ? [] : [event]
        let sides: [(VTKeyMods, [VTKey])] = [(.shift, [.shiftRight, .shiftLeft]), (.ctrl, [.controlRight, .controlLeft]),
                                             (.alt, [.altRight, .altLeft]), (.command, [.metaRight, .metaLeft])]
        event.unshiftedCodepoint = 0
        for (mod, keys) in sides where event.mods.contains(mod) {
            event.mods.remove(mod)
            for side in keys where side != key {
                event.key = side
                releases.append(event)
            }
        }
        return releases
    }
}
