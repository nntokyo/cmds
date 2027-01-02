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

/// A row of the sidebar, also the header of a named group (a workspace can be dropped on it): the selected one in cmds' own colours, not in the user's accent colour (#1498), a little bluer
/// while the list has the keyboard. Its texts and marks keep their own colours.
final class SidebarRowView: NSTableRowView {
    static let identifier = NSUserInterfaceItemIdentifier("workspaceRow")

    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
    override var isSelected: Bool { didSet { if isSelected != oldValue { needsDisplay = true } } }
    override var isPreviousRowSelected: Bool { didSet { if isPreviousRowSelected != oldValue { needsDisplay = true } } }
    override var isNextRowSelected: Bool { didSet { if isNextRowSelected != oldValue { needsDisplay = true } } }
    override var isTargetForDropOperation: Bool { didSet { if isTargetForDropOperation != oldValue { needsDisplay = true } } }
    override var isEmphasized: Bool { didSet { if isEmphasized != oldValue { needsDisplay = true } } }

    /// Not in `drawSelection`: a source list draws its selection with a view of the system and never calls that, so the
    /// table's `selectionHighlightStyle` is `.none`. With that the system draws no mark on the row something is dragged
    /// onto either.
    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        guard isSelected && !isGroupRowStyle || isTargetForDropOperation else { return }
        (isEmphasized || isTargetForDropOperation ? ChromeColors.activeHeader : ChromeColors.raised).setFill()
        // The shape of the system's own selection in a source list: rows selected one under the other are one piece.
        let radius: CGFloat = if #available(macOS 26, *) { 8 } else { 5 }
        var shape = bounds.insetBy(dx: 10, dy: 0)
        if isSelected, !isTargetForDropOperation {
            // The corners on the side of a selected neighbour lie outside the row, which cuts them off.
            if isPreviousRowSelected { shape.origin.y -= radius; shape.size.height += radius } // a row view is flipped
            if isNextRowSelected { shape.size.height += radius }
        }
        NSGraphicsContext.saveGraphicsState()
        bounds.clip()
        NSBezierPath(roundedRect: shape, xRadius: radius, yRadius: radius).fill()
        // The fill alone is faint (1.2:1 to 1.4:1): with Increase Contrast the selected row has the frame too.
        if isTargetForDropOperation || ChromeColors.increasesContrast(effectiveAppearance) {
            ChromeColors.horizon.setStroke()
            let frame = NSBezierPath(roundedRect: shape.insetBy(dx: 1, dy: 1), xRadius: radius - 1, yRadius: radius - 1)
            frame.lineWidth = 2
            frame.stroke()
        }
        NSGraphicsContext.restoreGraphicsState()
    }
}
