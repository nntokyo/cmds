import Foundation
#if os(macOS)
// macOS only, like VTPTY.

/// The selection of a pane (#1047 stage 4 item 6) for the view's gestures and the Copy and Select All commands:
/// points are screen rows as `screenRows` counts them (0 = the oldest history row). Each call reads or changes one
/// consistent state under the session's lock, so a word or line is found and selected before output can move it.
extension VTSession {
    /// The selection (nil: none). It follows its text while output scrolls it into the history (`VTScreen.selection`).
    public var selection: VTSelection? {
        get { withTerminal { $0.screen.selection } }
        set { updateTerminal { $0.screen.selection = newValue } }
    }

    /// Clears the selection.
    public func clearSelection() {
        updateTerminal { $0.screen.selection = nil }
    }

    /// Selects the word at `point` (a double click) and returns it; nil leaves the selection as it was.
    @discardableResult
    public func selectWord(at point: VTSelection.Point,
                           boundaries: Set<Unicode.Scalar> = VTSelection.defaultWordBoundaries) -> VTSelection? {
        updateTerminal { terminal in
            guard let word = terminal.screen.selectWord(at: point, boundaries: boundaries) else { return nil }
            terminal.screen.selection = word
            return word
        }
    }

    /// Selects the line at `point` (a triple click) and returns it; nil leaves the selection as it was.
    @discardableResult
    public func selectLine(at point: VTSelection.Point, semanticPromptBoundary: Bool = true) -> VTSelection? {
        updateTerminal { terminal in
            guard let line = terminal.screen.selectLine(at: point, semanticPromptBoundary: semanticPromptBoundary)
            else { return nil }
            terminal.screen.selection = line
            return line
        }
    }

    /// Selects all text of the history and the screen (Select All) and returns it; nil when there is none.
    @discardableResult
    public func selectAll() -> VTSelection? {
        updateTerminal { terminal in
            guard let all = terminal.screen.selectAll() else { return nil }
            terminal.screen.selection = all
            return all
        }
    }

    /// Moves the end of the selection by a key (Shift with an arrow key and the like).
    public func adjustSelection(_ adjustment: VTSelection.Adjustment) {
        updateTerminal { $0.screen.adjustSelection(adjustment) }
    }

    /// The selection's text as Copy takes it (soft wraps joined, spaces at line ends dropped); nil without a
    /// selection.
    public func selectionText(trim: Bool = true) -> String? {
        withTerminal { $0.screen.selectionText(trim: trim) }
    }

    /// The text of `selection` (not necessarily the current one).
    public func text(of selection: VTSelection, trim: Bool = true) -> String {
        withTerminal { $0.screen.selectionString(selection, trim: trim) }
    }
}
#endif
