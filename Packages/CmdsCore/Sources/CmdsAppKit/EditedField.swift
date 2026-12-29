#if os(macOS)
import AppKit

/// The text field of a pane that was being typed in when the pane left the window for a moment, because the layout was built again or
/// another tab came to the front (#1374): the pane gives the keyboard back to it, with its selection.
///
/// Its owner calls both `ownerWillMove(to:)` and `ownerMoved()`; with only one, a split takes the keyboard away.
///
/// The end of the editing is what is noted. AppKit ends it before a view hears that it leaves its window when the old layout goes, but does not
/// tell it at all when the new layout takes the view first: `ownerWillMove` ends it then. It counts only when the pane leaves the window in
/// the same turn of the run loop: otherwise the person went elsewhere by themselves.
@MainActor
public final class EditedField: NSObject {
    private weak var owner: NSView?
    private weak var field: NSTextField?
    private var selection = NSRange()
    /// The pane left the window while the field was edited.
    private var isKept = false
    /// The person is done with the field, or the keyboard went elsewhere: it shows the pane's state again.
    public var onForgotten: (() -> Void)?

    public init(in owner: NSView) {
        self.owner = owner
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(ended), name: NSControl.textDidEndEditingNotification, object: nil)
    }

    /// Letters that were still being composed (Japanese) are in the field by now, as plain text.
    @objc private func ended(_ note: Notification) {
        guard let owner, let ended = note.object as? NSTextField, ended.isDescendant(of: owner),
              let editor = note.userInfo?["NSFieldEditor"] as? NSTextView else { return }
        (field, selection, isKept) = (ended, editor.selectedRange(), false)
        DispatchQueue.main.async { [weak self, weak ended] in
            guard let self, !self.isKept, self.field === ended else { return }
            self.field = nil
            self.onForgotten?()
        }
    }

    /// From the owner's `viewWillMove(toWindow:)`.
    public func ownerWillMove(to newWindow: NSWindow?) {
        guard let owner, let window = owner.window, newWindow !== window, let editor = window.firstResponder as? NSTextView, editor.isFieldEditor,
              let edited = editor.delegate as? NSView, edited.isDescendant(of: owner) else { return }
        window.makeFirstResponder(nil)
    }

    /// From the owner's `viewDidMoveToWindow`. Back in its window, it gets the keyboard in the same turn or not at all: later it would
    /// come as a surprise. A window that cannot have the keyboard only draws the pane.
    public func ownerMoved() {
        guard let window = owner?.window else {
            if field != nil { isKept = true }
            return
        }
        guard isKept, window.canBecomeKey else { return }
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, self.owner?.window === window else { return }
            self.forget()
        }
    }

    /// Whether the text of `field` is still what the person was typing.
    public func holds(_ field: NSTextField) -> Bool { isKept && self.field === field }

    /// The person went on in another part of the pane.
    public func forget() {
        let wasKept = isKept
        (field, isKept) = (nil, false)
        if wasKept { onForgotten?() }
    }

    /// Gives the keyboard to the field that is or was edited. False: none is, and the owner decides.
    public func takeKeyboard() -> Bool {
        guard let owner, let window = owner.window else { return false }
        if let editor = window.firstResponder as? NSTextView, editor.isFieldEditor, let edited = editor.delegate as? NSView, edited.isDescendant(of: owner) { return true }
        guard isKept, let field, field.isDescendant(of: owner), field.isEditable, !field.isHiddenOrHasHiddenAncestor else { return false }
        let selection = selection
        (self.field, isKept) = (nil, false)
        guard window.makeFirstResponder(field), let editor = field.currentEditor() else {
            onForgotten?()
            return false
        }
        let length = (field.stringValue as NSString).length, start = min(selection.location, length)
        editor.selectedRange = NSRange(location: start, length: min(selection.length, length - start))
        return true
    }
}
#endif
