import Foundation

/// The keys a pane on the own engine (#1047) takes itself instead of sending them as they are: libghostty's default macOS key
/// bindings (`Config.zig`, `Keybinds.init`) for scrolling, editing, selecting, clearing and searching. Some are "performable" there: when
/// there is nothing to do, as for ⇧← without a selection, the key goes on to the program.
public enum VTKeyBinding: Equatable, Sendable {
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
    /// Bytes for the program, whatever keyboard mode it set: ⌘← and ⌘→ the start and end of the line (⌃A, ⌃E), ⌘⌫ deletes it (⌃U),
    /// ⌥← and ⌥→ a word back or on (ESC b, ESC f).
    case send([UInt8])
    /// ⌘K: clears the screen and the history (`clear_screen`), not on the alternate screen.
    case clear
    /// ⇧ with an arrow, Page Up, Page Down, Home or End moves the end of the selection (`adjust_selection`), if there is one.
    case adjust(VTSelection.Adjustment)
    /// ⌘E: searches the selected text (`search_selection`), if there is any.
    case searchSelection

    /// The binding of a key, nil for every other key. `mods` as the key event has them (lock keys and sides are
    /// ignored, as libghostty's binding lookup ignores them); `character`: the key's character with its modifiers
    /// (`NSEvent.characters`): letters are bound by it, the others by their physical key. With ⌘ held macOS
    /// gives the Latin letter on non-Latin layouts and the QWERTY one on "Dvorak - QWERTY ⌘", as libghostty matches
    /// the event's text first.
    public static func binding(key: VTKey, mods: VTKeyMods, character: UInt32) -> VTKeyBinding? {
        let mods = mods.intersection([.shift, .ctrl, .alt, .command])
        switch (key, mods) {
        case (.home, [.command]): return .top
        case (.end, [.command]): return .bottom
        case (.pageUp, [.command]): return .page(up: true)
        case (.pageDown, [.command]): return .page(up: false)
        case (.arrowUp, [.command]), (.arrowUp, [.command, .shift]): return .prompt(-1)
        case (.arrowDown, [.command]), (.arrowDown, [.command, .shift]): return .prompt(1)
        case (.arrowLeft, [.command]): return .send([0x01])
        case (.arrowRight, [.command]): return .send([0x05])
        case (.backspace, [.command]): return .send([0x15])
        case (.arrowLeft, [.alt]): return .send(Array("\u{1B}b".utf8))
        case (.arrowRight, [.alt]): return .send(Array("\u{1B}f".utf8))
        case (.arrowLeft, [.shift]): return .adjust(.left)
        case (.arrowRight, [.shift]): return .adjust(.right)
        case (.arrowUp, [.shift]): return .adjust(.up)
        case (.arrowDown, [.shift]): return .adjust(.down)
        case (.pageUp, [.shift]): return .adjust(.pageUp)
        case (.pageDown, [.shift]): return .adjust(.pageDown)
        case (.home, [.shift]): return .adjust(.home)
        case (.end, [.shift]): return .adjust(.end)
        default: break
        }
        guard mods == [.command] else { return nil }
        // Capital with Caps Lock.
        switch Unicode.Scalar(character) {
        case "j", "J": return .selection
        case "k", "K": return .clear
        case "e", "E": return .searchSelection
        default: return nil
        }
    }
}

#if os(macOS)
extension VTSession {
    /// Does what a key is bound to. Returns whether it was taken, whether the picture changed and whether the program got something.
    public func perform(_ key: VTKeyBinding) -> (taken: Bool, changed: Bool, sent: Bool) {
        // Read and changed under one lock, so output cannot move the selection or the rows in between.
        var toSend: [UInt8] = []
        let (taken, changed): (Bool, Bool) = updateTerminal { terminal in
            let scroll: VTViewportScroll
            switch key {
            case .top: scroll = .top
            case .bottom: scroll = .active
            case .page(let up): scroll = .deltaRow(up ? -terminal.screen.rows : terminal.screen.rows)
            case .prompt(let delta): scroll = .deltaPrompt(delta)
            case .selection:
                guard let selection = terminal.screen.selection else { return (false, false) }
                scroll = .row(selection.topLeft.row)
            case .send(let bytes):
                toSend = bytes
                scroll = .active
            case .clear:
                guard let asksShell = terminal.screen.clearAll() else { return (false, false) }
                // The shell draws its prompt again on a form feed.
                if asksShell { toSend = [0x0C] }
                return (true, true)
            case .adjust(let adjustment):
                guard let selection = terminal.screen.selection else { return (false, false) }
                let adjusted = terminal.screen.adjusted(selection, adjustment), row = adjusted.end.row
                terminal.screen.selection = adjusted
                // The end stays in sight.
                let top = terminal.screen.viewportTop, rows = terminal.screen.rows
                if row < top { terminal.screen.scrollViewport(.row(row)) }
                if row >= top + rows { terminal.screen.scrollViewport(.row(row - rows + 1)) }
                return (true, true)
            case .searchSelection: return (false, false) // the view's
            }
            let before = (terminal.screen.viewportTop, terminal.screen.viewportIsActive)
            terminal.screen.scrollViewport(scroll)
            return (true, before != (terminal.screen.viewportTop, terminal.screen.viewportIsActive))
        }
        send(toSend)
        // The hits of the find bar are elsewhere now.
        if key == .clear { searchRunner.screenChanged(self) }
        return (taken, changed, !toSend.isEmpty)
    }
}
#endif
