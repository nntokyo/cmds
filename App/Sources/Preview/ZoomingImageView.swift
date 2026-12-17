import AppKit

/// The preview pane's picture (#919): fitted to the pane at first (never enlarged past its pixels), then zoomed with
/// a pinch, ⌘+ / ⌘- / ⌘0 (View › Bigger / Smaller / Actual Size), or a double-click that switches between fitting
/// and one point per pixel. Zoomed in, it scrolls; smaller than the pane, it stays centered.
final class ZoomingImageView: NSScrollView {
    static let maxMagnification: CGFloat = 8
    /// The steps ⌘+ / ⌘- go through (besides the fitted size).
    static let steps: [CGFloat] = [0.1, 0.25, 0.5, 0.75, 1, 1.5, 2, 3, 4, 6, 8]

    let imageView = PictureView()
    /// Follows the pane's size until the user zooms.
    private(set) var fits = true

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        contentView = CenteringClipView()
        drawsBackground = false
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        allowsMagnification = true
        maxMagnification = Self.maxMagnification
        imageView.imageScaling = .scaleAxesIndependently
        imageView.animates = true
        imageView.isEditable = false
        imageView.setAccessibilityLabel(String(localized: "Image", comment: "Preview pane: the picture shown (#919)"))
        imageView.onDoubleClick = { [weak self] in self?.toggleActualSize() }
        documentView = imageView
        NotificationCenter.default.addObserver(self, selector: #selector(userMagnified),
                                               name: NSScrollView.didEndLiveMagnifyNotification, object: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var image: NSImage? {
        get { imageView.image }
        set {
            let sizeChanged = newValue?.size != imageView.image?.size
            imageView.image = newValue
            imageView.frame = NSRect(origin: .zero, size: newValue?.size ?? .zero)
            // A new picture fits again; the same file saved again keeps the zoom the user chose.
            if sizeChanged { fits = true }
            if fits { fit() } else { updateMinimum() }
        }
    }

    /// The magnification that shows the whole picture, at most one point per pixel.
    var fittedMagnification: CGFloat {
        let size = imageView.frame.size
        let room = contentView.frame.size
        guard size.width > 0, size.height > 0, room.width > 0, room.height > 0 else { return 1 }
        return min(1, room.width / size.width, room.height / size.height)
    }

    override func layout() {
        super.layout()
        if fits { fit() } else { updateMinimum() }
    }

    private func updateMinimum() {
        minMagnification = max(0.01, min(fittedMagnification, Self.steps[0]))
    }

    func fit() {
        fits = true
        updateMinimum()
        let target = fittedMagnification
        if abs(magnification - target) > 0.0001 { magnification = target }
    }

    func zoom(to value: CGFloat) {
        fits = false
        updateMinimum()
        let clamped = min(max(value, minMagnification), maxMagnification)
        let room = contentView.bounds
        setMagnification(clamped, centeredAt: NSPoint(x: room.midX, y: room.midY))
    }

    func zoomIn() {
        let now = magnification
        zoom(to: Self.steps.first { $0 > now + 0.001 } ?? maxMagnification)
    }

    func zoomOut() {
        let now = magnification
        let fitted = fittedMagnification
        let next = Self.steps.last { $0 < now - 0.001 } ?? minMagnification
        // Stepping down past the fitted size lands on it (the size the picture opened at).
        if now > fitted + 0.001, next <= fitted { fit() } else { zoom(to: next) }
    }

    /// Fitted ↔ one point per pixel (pictures that already fit at full size stay as they are).
    func toggleActualSize() {
        if fits, fittedMagnification < 0.999 { zoom(to: 1) } else { fit() }
    }

    @objc private func userMagnified() { fits = false }

    override func accessibilityValue() -> Any? {
        String(localized: "\(Int((magnification * 100).rounded()))%", comment: "Preview pane: image zoom read by VoiceOver (#919)")
    }
}

/// The picture itself: a double-click switches between fitting and full size.
final class PictureView: NSImageView {
    var onDoubleClick: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, let onDoubleClick { onDoubleClick() } else { super.mouseDown(with: event) }
    }
}

/// Keeps a document smaller than the visible area in the middle instead of the bottom-left corner.
private final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let document = documentView else { return rect }
        let size = document.frame.size
        if rect.width > size.width { rect.origin.x = (size.width - rect.width) / 2 }
        if rect.height > size.height { rect.origin.y = (size.height - rect.height) / 2 }
        return rect
    }
}
