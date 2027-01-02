import AppKit

/// Keeps the line at the top of a wrapped text when its width changes (#1480): a pane that moves beside another one or
/// into a tile gets another width, its lines wrap differently, and the same offset would show another part of the file.
@MainActor
final class TextPlaceKeeper {
    /// Longer texts are left alone: finding a place lays out all the text above it, on the main thread, for each width
    /// of a drag (measured at the end of a text: 100,000 characters 40 ms, 1,000,000 430 ms).
    static let longest = 100_000

    private weak var text: NSTextView?
    private var character = 0
    /// Where this left the text for `character`. Still there: nobody scrolled, and `character` counts on, so that going
    /// back and forth between widths does not creep up line by line.
    private var offset: CGFloat?
    private var isRestoring = false

    /// Before the width of `view` changes: notes the character at the top of the text in it.
    func widthWillChange(in view: NSView) {
        guard !isRestoring, let text = Self.textView(in: view), let clip = text.enclosingScrollView?.contentView,
              let layout = text.layoutManager, let box = text.textContainer, let length = text.textStorage?.length,
              length > 0, length <= Self.longest, clip.bounds.minY > 0 else { return }
        isRestoring = true
        if text !== self.text || offset != clip.bounds.minY {
            self.text = text
            let top = NSPoint(x: 0, y: clip.bounds.minY - text.textContainerOrigin.y + 1)
            character = layout.characterIndexForGlyph(at: layout.glyphIndex(for: top, in: box))
        }
        // After the layout at the new width, in the same turn or the next.
        DispatchQueue.main.async { [weak self] in self?.restore() }
    }

    private func restore() {
        isRestoring = false
        guard let text, let scroll = text.enclosingScrollView, let layout = text.layoutManager,
              let length = text.textStorage?.length, character < length else { return offset = nil }
        let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: character, length: 1), actualCharacterRange: nil)
        layout.ensureLayout(forGlyphRange: NSRange(location: 0, length: NSMaxRange(glyphs)))
        let line = layout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: line.minY + text.textContainerOrigin.y))
        scroll.reflectScrolledClipView(scroll.contentView)
        offset = scroll.contentView.bounds.minY
    }

    private static func textView(in view: NSView) -> NSTextView? {
        for child in view.subviews { if let found = child as? NSTextView ?? textView(in: child) { return found } }
        return nil
    }
}
