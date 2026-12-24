import AppKit
import ObjectiveC

/// Layer colours that follow the view's appearance. A `CGColor` made from a dynamic `NSColor` (`textBackgroundColor`,
/// `separatorColor`…) is fixed for the appearance current when it is made: set in `init`, before the view is in the
/// main window (dark unless chosen otherwise, #1106), it took the app's appearance, so with macOS in Light mode files and preview panes got
/// white bars under white text. `LayerColors.set` resolves the colours with the view's own appearance and again
/// whenever it changes (moved into a window, Light/Dark switched), and once more after the view is placed.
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
        // A view made before it is in its window does not always see its appearance change when it joins one (the
        // SSH overlay kept the Light colour): resolve again once it is placed, on the next turn of the run loop.
        DispatchQueue.main.async { [weak view] in
            MainActor.assumeIsolated { if let view { apply(view) } }
        }
    }

    /// Resolves the colours set with `set` again (a view that knows it moved into a window).
    static func refresh(_ view: NSView) { apply(view) }

    private static func apply(_ view: NSView) {
        guard let binding = objc_getAssociatedObject(view, &key) as? Binding else { return }
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            if let background = binding.background { view.layer?.backgroundColor = background.cgColor }
            if let border = binding.border { view.layer?.borderColor = border.cgColor }
        }
    }
}

extension NSColor {
    /// The colour with `alpha`, resolved for the appearance it is drawn in. `withAlphaComponent` on a dynamic colour
    /// (`labelColor`…) fixes it for the appearance current when it is called: set in `init` or while a row is filled
    /// in, with macOS in Light mode it stayed black on the dark main window (the sidebar's pane titles, #1129).
    func dynamicAlpha(_ alpha: CGFloat) -> NSColor {
        NSColor(name: nil) { [self] appearance in
            var resolved: NSColor = self
            appearance.performAsCurrentDrawingAppearance {
                resolved = (self.usingColorSpace(.extendedSRGB) ?? self).withAlphaComponent(alpha)
            }
            return resolved
        }
    }
}
