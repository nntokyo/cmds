import AppKit
import CmdsCore
import WebKit

#if DEBUG
/// Tests only: a view drawn into a bitmap without being on screen (`debug.offscreen_snapshot`), so a window's layout can
/// be checked without bringing anything to the front.
@MainActor
enum OffscreenSnapshot {
    static func png(of view: NSView, dark: Bool = false) -> Data? {
        // Light on white (or Dark on a dark grey): a transparent bitmap shows text on nothing.
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        view.window?.appearance = appearance
        view.appearance = appearance
        view.window?.layoutIfNeeded()
        view.layoutSubtreeIfNeeded()
        var bounds = view.bounds
        if bounds.isEmpty {
            view.setFrameSize(view.fittingSize)
            view.layoutSubtreeIfNeeded()
            bounds = view.bounds
        }
        guard !bounds.isEmpty, let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        view.cacheDisplay(in: bounds, to: rep)
        let image = NSImage(size: bounds.size)
        image.addRepresentation(rep)
        guard let canvas = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: rep.pixelsWide, pixelsHigh: rep.pixelsHigh,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        canvas.size = bounds.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: canvas)
        (dark ? NSColor(white: 0.16, alpha: 1) : NSColor.white).setFill()
        NSRect(origin: .zero, size: bounds.size).fill()
        image.draw(in: NSRect(origin: .zero, size: bounds.size))
        NSGraphicsContext.restoreGraphicsState()
        return canvas.representation(using: .png, properties: [:])
    }

    /// `view` (a window's content or frame view) as it is, on `background` (0xRRGGBB), with its size in points and
    /// in pixels. A web page draws
    /// in another process and is missing in what AppKit draws: with `pages` its own snapshot is put in its place, over
    /// anything that lies on the page.
    static func window(_ view: NSView, background: Int, pages: Bool) async throws -> (png: Data, points: NSSize, pixels: NSSize) {
        view.layoutSubtreeIfNeeded()
        let bounds = view.bounds
        guard let drawn = view.bitmapImageRepForCachingDisplay(in: bounds) else {
            throw RPCError.invalidParams("the window has nothing to draw")
        }
        view.cacheDisplay(in: bounds, to: drawn)
        let picture = NSImage(size: bounds.size)
        picture.addRepresentation(drawn)
        // Where the pages are in `drawn`: the window may change while their snapshots are made.
        let places = (pages ? webViews(in: view) : []).map { page -> (WKWebView, NSRect) in
            var rect = page.convert(page.bounds, to: view)
            if view.isFlipped { rect.origin.y = bounds.height - rect.maxY }
            return (page, rect)
        }
        var shots: [(NSImage, NSRect)] = []
        for (page, rect) in places {
            let data = try await BrowserPane.png(of: page, configuration: WKSnapshotConfiguration())
            guard let image = NSImage(data: data) else { throw RPCError(code: 500, message: "a page's snapshot is no picture") }
            shots.append((image, rect))
        }
        let pixels = NSSize(width: drawn.pixelsWide, height: drawn.pixelsHigh)
        let output = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: drawn.pixelsWide, pixelsHigh: drawn.pixelsHigh,
                                      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        guard let output, let context = NSGraphicsContext(bitmapImageRep: output) else { throw RPCError.invalidParams("no bitmap") }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        NSColor(srgbRed: CGFloat((background >> 16) & 255) / 255, green: CGFloat((background >> 8) & 255) / 255,
                blue: CGFloat(background & 255) / 255, alpha: 1).setFill()
        NSRect(origin: .zero, size: pixels).fill()
        picture.draw(in: NSRect(origin: .zero, size: pixels))
        let scale = pixels.width / bounds.width
        for (image, rect) in shots {
            image.draw(in: NSRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale))
        }
        guard let png = output.representation(using: .png, properties: [:]) else { throw RPCError.invalidParams("no PNG") }
        return (png, bounds.size, pixels)
    }

    private static func webViews(in view: NSView) -> [WKWebView] {
        if view.isHidden { return [] }
        if let page = view as? WKWebView { return page.bounds.isEmpty ? [] : [page] }
        return view.subviews.flatMap(webViews)
    }
}
#endif
