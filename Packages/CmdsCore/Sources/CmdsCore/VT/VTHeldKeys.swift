/// The keys a person holds down, as far as releases need them: a program that asked for releases (Kitty's keyboard protocol) gets none
/// for a key it was not told of, and all of them when the view loses the keyboard (`Surface.zig`, `last_trigger`, `pressed_key`).
public struct VTHeldKeys: Sendable {
    /// Keys whose last press did something here.
    private var taken: Set<VTKey> = []
    /// The release of the key pressed last, with the modifiers of the last event; `.unidentified` once it was let go.
    private var last: VTKeyEvent?

    public init() {}

    /// The press of this key did something here and was not sent.
    public mutating func take(_ key: VTKey) { taken.insert(key) }

    /// An event for the program. False: the release of a key it was not told of.
    public mutating func send(_ event: VTKeyEvent) -> Bool {
        guard event.action != .release else {
            // Not forgotten until the next press: macOS may send a release twice.
            if event.key != .unidentified, taken.contains(event.key) { return false }
            if let last { note(last.key == event.key ? .unidentified : last.key, event.mods, last.unshiftedCodepoint) }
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

    /// The releases of all that is held: nothing is heard of them once another view has the keyboard. Of a modifier both sides.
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
