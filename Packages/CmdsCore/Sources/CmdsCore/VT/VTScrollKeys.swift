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
    /// ignored, as libghostty's binding lookup ignores them); `character`: the key's character with its modifiers
    /// (`NSEvent.characters`): ⌘J is bound by its character, the others by their physical key. With ⌘ held macOS
    /// gives the Latin letter on non-Latin layouts and the QWERTY one on "Dvorak - QWERTY ⌘", as libghostty matches
    /// the event's text first.
    public static func binding(key: VTKey, mods: VTKeyMods, character: UInt32) -> VTScrollKey? {
        let mods = mods.intersection([.shift, .ctrl, .alt, .command])
        switch (key, mods) {
        case (.home, [.command]): return .top
        case (.end, [.command]): return .bottom
        case (.pageUp, [.command]): return .page(up: true)
        case (.pageDown, [.command]): return .page(up: false)
        case (.arrowUp, [.command]), (.arrowUp, [.command, .shift]): return .prompt(-1)
        case (.arrowDown, [.command]), (.arrowDown, [.command, .shift]): return .prompt(1)
        default:
            return mods == [.command] && character == UInt32(("j" as Unicode.Scalar).value) ? .selection : nil
        }
    }
}

#if os(macOS)
extension VTSession {
    /// Performs a viewport key. Returns whether it was taken (⌘J without a selection is not) and whether the
    /// viewport moved.
    public func perform(_ key: VTScrollKey) -> (taken: Bool, moved: Bool) {
        // Read and scroll under one lock, so output cannot move the selection or the rows in between.
        updateTerminal { terminal in
            let scroll: VTViewportScroll
            switch key {
            case .top: scroll = .top
            case .bottom: scroll = .active
            case .page(let up): scroll = .deltaRow(up ? -terminal.screen.rows : terminal.screen.rows)
            case .prompt(let delta): scroll = .deltaPrompt(delta)
            case .selection:
                guard let selection = terminal.screen.selection else { return (false, false) }
                scroll = .row(selection.topLeft.row)
            }
            let before = (terminal.screen.viewportTop, terminal.screen.viewportIsActive)
            terminal.screen.scrollViewport(scroll)
            return (true, before != (terminal.screen.viewportTop, terminal.screen.viewportIsActive))
        }
    }
}
#endif
