import Foundation

/// The viewport keys of a pane on the own engine (#1047 stage 4), libghostty's default macOS key bindings
/// (`Config.zig`, "Viewport scrolling" and "Semantic prompts"): they move the viewport and are never sent to the
/// program, except ⌘J without a selection (`scroll_to_selection` is "performable": with nothing to scroll to, the key
/// goes on).
public enum VTScrollKey: Equatable, Sendable {
    /// ⌘Home: the oldest history row at the top (`scroll_to_top`).
    case top
    /// ⌘End: follow the output (`scroll_to_bottom`).
    case bottom
    /// ⌘Page Up / ⌘Page Down: a screen's rows up or down (`scroll_page_up`, `scroll_page_down`).
    case page(up: Bool)
    /// ⌘↑ / ⌘↓ and ⇧⌘↑ / ⇧⌘↓: the previous or next prompt of the shell integration (`jump_to_prompt`).
    case prompt(Int)
    /// ⌘J: the selection's top row at the top (`scroll_to_selection`).
    case selection

    /// The binding of a key, nil for every other key. `mods` as the key event has them (lock keys and sides are
    /// ignored, as libghostty's binding lookup ignores them); `unshifted`: the key's character without modifiers
    /// (⌘J is bound by its character, the others by their physical key).
    public static func binding(key: VTKey, mods: VTKeyMods, unshifted: UInt32) -> VTScrollKey? {
        let mods = mods.intersection([.shift, .ctrl, .alt, .command])
        switch (key, mods) {
        case (.home, [.command]): return .top
        case (.end, [.command]): return .bottom
        case (.pageUp, [.command]): return .page(up: true)
        case (.pageDown, [.command]): return .page(up: false)
        case (.arrowUp, [.command]), (.arrowUp, [.command, .shift]): return .prompt(-1)
        case (.arrowDown, [.command]), (.arrowDown, [.command, .shift]): return .prompt(1)
        default:
            return mods == [.command] && unshifted == UInt32(("j" as Unicode.Scalar).value) ? .selection : nil
        }
    }
}

#if os(macOS)
extension VTSession {
    /// Performs a viewport key. Returns whether it was taken (⌘J without a selection is not) and whether the
    /// viewport moved.
    public func perform(_ key: VTScrollKey) -> (taken: Bool, moved: Bool) {
        switch key {
        case .top: return (true, scrollViewport(.top))
        case .bottom: return (true, scrollViewport(.active))
        case .page(let up):
            let rows = withTerminal { $0.screen.rows }
            return (true, scrollViewport(.deltaRow(up ? -rows : rows)))
        case .prompt(let delta): return (true, scrollViewport(.deltaPrompt(delta)))
        case .selection:
            guard let selection else { return (false, false) }
            return (true, scrollViewport(.row(selection.topLeft.row)))
        }
    }
}
#endif
