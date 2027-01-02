import AppKit

/// The sidebar's ground, over the system's material (#1498). Drawn again only when its size or the appearance changes.
final class SidebarGroundView: NSView {
    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSGradient(colors: ChromeColors.sky)?.draw(in: bounds, angle: -90)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }
}

/// A row of the sidebar: the selected one in cmds' own colours, not in the user's accent colour (#1498), a little bluer
/// while the list has the keyboard. Its texts and marks keep their own colours.
final class SidebarRowView: NSTableRowView {
    static let identifier = NSUserInterfaceItemIdentifier("workspaceRow")

    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
    override var isSelected: Bool { didSet { if isSelected != oldValue { needsDisplay = true } } }
    override var isEmphasized: Bool { didSet { if isEmphasized != oldValue { needsDisplay = true } } }

    /// Not in `drawSelection`: a source list draws its selection with a view of the system and never calls that, so the
    /// table's `selectionHighlightStyle` is `.none`.
    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        guard isSelected else { return }
        (isEmphasized ? ChromeColors.activeHeader : ChromeColors.raised).setFill()
        // The shape of the system's own selection in a source list.
        let radius: CGFloat = if #available(macOS 26, *) { 8 } else { 5 }
        NSBezierPath(roundedRect: bounds.insetBy(dx: 10, dy: 0), xRadius: radius, yRadius: radius).fill()
    }
}
