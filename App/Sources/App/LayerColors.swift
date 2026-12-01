import AppKit
import ObjectiveC

/// Layer colours that follow the view's appearance. A `CGColor` made from a dynamic `NSColor` (`textBackgroundColor`,
/// `separatorColor`…) is fixed for the appearance current when it is made: set in `init`, before the view is in the
/// main window (always dark), it took the app's appearance, so with macOS in Light mode files and preview panes got
/// white bars under white text. `LayerColors.set` resolves the colours with the view's own appearance and again
/// whenever it changes (moved into a window, Light/Dark switched).
@MainActor
enum LayerColors {
    private final class Binding: NSObject {
        var background: NSColor?
        var border: NSColor?
        var observation: NSKeyValueObservation?
    }

    nonisolated(unsafe) private static var key: UInt8 = 0

    /// Sets the layer's background and/or border colour (nil leaves it as it is) and keeps them resolved for the
    /// view's appearance. Turns the layer on.
    static func set(_ view: NSView, background: NSColor? = nil, border: NSColor? = nil) {
        view.wantsLayer = true
        let binding = (objc_getAssociatedObject(view, &key) as? Binding) ?? {
            let binding = Binding()
            objc_setAssociatedObject(view, &key, binding, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            binding.observation = view.observe(\.effectiveAppearance) { view, _ in
                MainActor.assumeIsolated { apply(view) }
            }
            return binding
        }()
        if let background { binding.background = background }
        if let border { binding.border = border }
        apply(view)
    }

    private static func apply(_ view: NSView) {
        guard let binding = objc_getAssociatedObject(view, &key) as? Binding else { return }
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            if let background = binding.background { view.layer?.backgroundColor = background.cgColor }
            if let border = binding.border { view.layer?.borderColor = border.cgColor }
        }
    }
}
