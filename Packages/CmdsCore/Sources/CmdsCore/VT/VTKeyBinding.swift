import Foundation

/// What a key bound in `VTKeybinds` does: the actions of libghostty (`Binding.zig`, `Action`) that do something in a pane of cmds.
public enum VTKeyBinding: Equatable, Sendable {
    /// `scroll_to_top`: the oldest history row at the top.
    case top
    /// `scroll_to_bottom`: follow the output.
    case bottom
    /// `scroll_page_up`, `scroll_page_down`, `scroll_page_fractional`: so many screens down, whole rows.
    case pages(Double)
    /// `scroll_page_lines`
    case rows(Int)
    /// `scroll_to_row`, from the oldest.
    case row(Int)
    /// `jump_to_prompt`: so many prompts of the shell integration on.
    case prompt(Int)
    /// `scroll_to_selection`: the selection's top row at the top.
    case selection
    /// `text`, `csi`, `esc`: bytes for the program, whatever keyboard mode it set.
    case send([UInt8])
    /// `clear_screen`: the screen and the history, not on the alternate screen.
    case clear
    /// `reset`: as RIS.
    case reset
    /// `adjust_selection`: moves the end of the selection, if there is one.
    case adjust(VTSelection.Adjustment)
    /// `select_all`
    case selectAll
    // The rest is the view's.
    /// `copy_to_clipboard`, in every format as plain text.
    case copy
    /// `paste_from_clipboard`
    case paste
    /// `increase_font_size`, `decrease_font_size`: by so many points.
    case changeTextSize(Double)
    /// `set_font_size`; `reset_font_size`: nil.
    case setTextSize(Double?)
    /// `start_search`: the find bar.
    case search
    /// `search_selection`: the find bar with the selected text, if there is any.
    case searchSelection
    /// `navigate_search`
    case navigateSearch(next: Bool)
    /// `ignore`: neither cmds nor the program gets the key.
    case ignore
    /// Only in a config: the key is bound to nothing.
    case unbind
    /// An action cmds does not have here (tabs, windows, splits, writing the screen to a file).
    case unsupported

    /// `name` or `name:parameter`; nil: there is no such action, or not with this parameter.
    init?(ghostty action: Substring) {
        let colon = action.firstIndex(of: ":"), name = action[..<(colon ?? action.endIndex)]
        let parameter = colon.map { action[action.index(after: $0)...] }
        if let found = Self.plain[name] {
            guard parameter == nil else { return nil }
            self = found
            return
        }
        func number() -> Double? { parameter.flatMap { Double($0) }.flatMap { $0.isFinite ? $0 : nil } }
        switch name {
        case "text":
            guard let parameter else { return nil }
            // As there a wrong text is found out when the key is pressed, which then does nothing.
            self = .send(Self.unescaped(parameter) ?? [])
        case "csi", "esc":
            guard let parameter else { return nil }
            self = .send(Array("\u{1B}\(name == "csi" ? "[" : "")\(parameter)".utf8))
        case "copy_to_clipboard":
            guard ["plain", "vt", "html", "mixed"].contains(parameter ?? "mixed") else { return nil }
            self = .copy
        case "increase_font_size", "decrease_font_size":
            guard let points = number() else { return nil }
            self = .changeTextSize(name == "increase_font_size" ? points : -points)
        case "set_font_size":
            guard let points = number() else { return nil }
            self = .setTextSize(points)
        case "scroll_page_fractional":
            guard let pages = number() else { return nil }
            self = .pages(pages)
        case "scroll_page_lines", "jump_to_prompt":
            guard let count = parameter.flatMap({ Int16($0) }) else { return nil }
            self = name == "jump_to_prompt" ? .prompt(Int(count)) : .rows(Int(count))
        case "scroll_to_row":
            guard let row = parameter.flatMap({ UInt32($0) }) else { return nil }
            self = .row(Int(row))
        case "navigate_search":
            guard let next = ["next": true, "previous": false][parameter] else { return nil }
            self = .navigateSearch(next: next)
        case "adjust_selection":
            guard let parameter, let adjustment = Self.adjustments[parameter] else { return nil }
            self = .adjust(adjustment)
        default:
            guard Self.others.contains(name) else { return nil }
            self = .unsupported
        }
    }

    private static let plain: [Substring: VTKeyBinding] = [
        "scroll_to_top": .top, "scroll_to_bottom": .bottom, "scroll_page_up": .pages(-1), "scroll_page_down": .pages(1),
        "scroll_to_selection": .selection, "clear_screen": .clear, "reset": .reset, "select_all": .selectAll,
        "paste_from_clipboard": .paste, "reset_font_size": .setTextSize(nil), "start_search": .search,
        "search_selection": .searchSelection, "ignore": .ignore, "unbind": .unbind,
    ]

    private static let adjustments: [Substring: VTSelection.Adjustment] = [
        "left": .left, "right": .right, "up": .up, "down": .down, "page_up": .pageUp, "page_down": .pageDown, "home": .home,
        "end": .end, "beginning_of_line": .beginningOfLine, "end_of_line": .endOfLine,
    ]

    /// Those a config may have: their keys do not go to the program either. A parameter is not looked at.
    private static let others: Set<Substring> = [
        "paste_from_selection", "copy_url_to_clipboard", "copy_title_to_clipboard", "search", "end_search", "write_scrollback_file",
        "write_screen_file", "write_selection_file", "new_window", "new_tab", "previous_tab", "next_tab", "last_tab", "goto_tab",
        "move_tab", "move_tab_to_new_window", "toggle_tab_overview", "prompt_surface_title", "prompt_tab_title", "prompt_window_title",
        "set_surface_title", "set_tab_title", "set_window_title", "new_split", "goto_split", "goto_window", "toggle_split_zoom",
        "toggle_readonly", "resize_split", "equalize_splits", "reset_window_size", "inspector", "show_gtk_inspector",
        "show_on_screen_keyboard", "open_config", "reload_config", "close_surface", "close_tab", "close_window", "close_all_windows",
        "toggle_maximize", "toggle_fullscreen", "toggle_window_decorations", "toggle_window_float_on_top", "toggle_secure_input",
        "toggle_mouse_reporting", "toggle_command_palette", "toggle_quick_terminal", "toggle_visibility", "toggle_background_opacity",
        "check_for_updates", "undo", "redo", "end_key_sequence", "activate_key_table", "activate_key_table_once",
        "deactivate_key_table", "deactivate_all_key_tables", "quit",
    ]

    /// The escapes of a string of Zig: `\n`, `\r`, `\t`, `\\`, `\'`, `\"`, `\xNN` (a byte) and `\u{N}` (a character).
    static func unescaped(_ text: Substring) -> [UInt8]? {
        var bytes: [UInt8] = [], rest = Array(text.utf8)[...]
        while let byte = rest.popFirst() {
            guard byte == UInt8(ascii: "\\") else {
                bytes.append(byte)
                continue
            }
            switch rest.popFirst() {
            case UInt8(ascii: "n"): bytes.append(0x0A)
            case UInt8(ascii: "r"): bytes.append(0x0D)
            case UInt8(ascii: "t"): bytes.append(0x09)
            case let same? where [UInt8(ascii: "\\"), UInt8(ascii: "'"), UInt8(ascii: "\"")].contains(same): bytes.append(same)
            case UInt8(ascii: "x"):
                let digits = rest.prefix(2)
                guard digits.count == 2, let value = hex(digits) else { return nil }
                bytes.append(UInt8(value))
                rest = rest.dropFirst(2)
            case UInt8(ascii: "u"):
                guard rest.first == UInt8(ascii: "{"), let end = rest.firstIndex(of: UInt8(ascii: "}")),
                      let scalar = hex(rest[(rest.startIndex + 1)..<end]).flatMap(Unicode.Scalar.init) else { return nil }
                bytes += Array(String(Character(scalar)).utf8)
                rest = rest[(end + 1)...]
            default: return nil
            }
        }
        return bytes
    }

    private static func hex(_ digits: ArraySlice<UInt8>) -> UInt32? {
        digits.first == UInt8(ascii: "+") ? nil : UInt32(String(decoding: digits, as: UTF8.self), radix: 16)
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
            case .pages(let pages): scroll = .deltaRow(Int(max(min(pages * Double(terminal.screen.rows), 1e9), -1e9)))
            case .rows(let rows): scroll = .deltaRow(rows)
            case .row(let row): scroll = .row(row)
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
            case .reset:
                terminal.reset()
                return (true, true)
            case .selectAll:
                guard let all = terminal.screen.selectAll() else { return (false, false) }
                terminal.screen.selection = all
                return (true, true)
            case .ignore: return (true, false)
            case .copy, .paste, .changeTextSize, .setTextSize, .search, .searchSelection, .navigateSearch, .unbind, .unsupported:
                return (false, false)
            }
            let before = (terminal.screen.viewportTop, terminal.screen.viewportIsActive)
            terminal.screen.scrollViewport(scroll)
            return (true, before != (terminal.screen.viewportTop, terminal.screen.viewportIsActive))
        }
        send(toSend)
        // The hits of the find bar are elsewhere now.
        if key == .clear || key == .reset { searchRunner.screenChanged(self) }
        return (taken, changed, !toSend.isEmpty)
    }
}
#endif
