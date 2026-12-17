import AppKit
import CmdsCore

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
        imageView.onDoubleClick = { [weak self] in self?.toggleActualSize() }
        documentView = imageView
        // A pinch takes over from fitting as soon as it starts, so a layout pass during the gesture does not undo it.
        NotificationCenter.default.addObserver(self, selector: #selector(userMagnified),
                                               name: NSScrollView.willStartLiveMagnifyNotification, object: self)
        NotificationCenter.default.addObserver(self, selector: #selector(userMagnified),
                                               name: NSScrollView.didEndLiveMagnifyNotification, object: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var image: NSImage? { imageView.image }

    /// Shows `image`. `keepZoom`: the same file saved again keeps the zoom the user chose (when its size is the
    /// same); another file, or this one opened again, fits again.
    func setImage(_ image: NSImage, keepZoom: Bool) {
        let sameSize = image.size == imageView.image?.size
        imageView.image = image
        imageView.frame = NSRect(origin: .zero, size: image.size)
        if !(keepZoom && sameSize) { fits = true }
        if fits { fit() } else { updateMinimum() }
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
        guard next < now - 0.001 else { return } // already as small as it goes
        // Stepping down past the fitted size lands on it (the size the picture opened at).
        if now > fitted + 0.001, next <= fitted { fit() } else { zoom(to: next) }
    }

    /// One point per pixel; at that size already, fitted again (pictures that fit at full size simply fit).
    func toggleActualSize() {
        if abs(magnification - 1) > 0.001, fittedMagnification < 0.999 { zoom(to: 1) } else { fit() }
    }

    /// A two-finger double-tap does what a double-click does.
    override func smartMagnify(with event: NSEvent) { toggleActualSize() }

    @objc private func userMagnified() { fits = false }

    override func accessibilityValue() -> Any? {
        String(localized: "\(Int((magnification * 100).rounded()))%", comment: "Preview pane: image zoom read by VoiceOver (#919)")
    }
}

/// The picture itself: a double-click switches between fitting and full size. On an Android emulator's live view
/// (`onPointer` set, #861) a click is a tap on the device and a drag a swipe instead.
final class PictureView: NSImageView {
    var onDoubleClick: (() -> Void)?
    var onPointer: ((DevicePointer) -> Void)? {
        didSet {
            toolTip = onPointer == nil ? nil
                : String(localized: "Click to tap the device, drag to swipe.", comment: "Android emulator live view tooltip (#861)")
            window?.invalidateCursorRects(for: self)
        }
    }

    override func resetCursorRects() {
        if onPointer != nil { addCursorRect(visibleRect, cursor: .pointingHand) }
    }

    override func mouseDown(with event: NSEvent) {
        if let onPointer {
            return track(from: event, then: onPointer)
        }
        if event.clickCount == 2, let onDoubleClick { onDoubleClick() } else { super.mouseDown(with: event) }
    }

    /// Follows the press to its release, then hands over the tap or swipe it was. The picture's frame is its size in
    /// pixels (the zoom is the scroll view's), so a point in this view is a pixel, counted from the bottom.
    private func track(from down: NSEvent, then handle: (DevicePointer) -> Void) {
        guard let window, image != nil else { return }
        let started = down.timestamp
        var last = down
        while let event = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            last = event
            if event.type == .leftMouseUp { break }
        }
        // Read the frame now: a new frame (the device turned) may have resized the picture during the drag.
        let size = bounds.size
        func pixel(_ event: NSEvent) -> CGPoint {
            let point = convert(event.locationInWindow, from: nil)
            return CGPoint(x: point.x, y: size.height - point.y)
        }
        let moved = hypot(last.locationInWindow.x - down.locationInWindow.x, last.locationInWindow.y - down.locationInWindow.y)
        if let gesture = DevicePointer.gesture(start: pixel(down), end: pixel(last), seconds: last.timestamp - started,
                                               size: size, screenDistance: moved) {
            #if DEBUG
            debugLastGesture = "\(gesture)"
            #endif
            handle(gesture)
        }
    }
}

#if DEBUG
@MainActor var debugLastGesture = ""

extension PictureView {
    /// Tests only (`debug.device_pointer`): a press at pixel (x1, y1) released at (x2, y2), as real window events
    /// through `mouseDown` and its tracking loop (the release is queued first, so the loop finds it). Pixels count
    /// from the top left.
    func debugPress(from start: CGPoint, to end: CGPoint) {
        guard let window else { return }
        func event(_ type: NSEvent.EventType, _ pixel: CGPoint, _ time: TimeInterval) -> NSEvent? {
            let location = convert(NSPoint(x: pixel.x + 0.5, y: bounds.height - pixel.y - 0.5), to: nil)
            return NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: time,
                                      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }
        let now = ProcessInfo.processInfo.systemUptime
        if start != end, let drag = event(.leftMouseDragged, end, now + 0.15) { window.postEvent(drag, atStart: false) }
        if let up = event(.leftMouseUp, end, now + 0.3) { window.postEvent(up, atStart: false) }
        if let down = event(.leftMouseDown, start, now) { mouseDown(with: down) }
    }
}
#endif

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
