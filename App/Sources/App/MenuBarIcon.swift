import AppKit
import CmdsCore

/// Drawings of the menu bar item (#95): the status bar icon with its badges, and the state marks of the workspaces in
/// its menu. `phase` (0..<1) turns the spinners; callers advance it while agents work and the menu is open.
@MainActor
enum MenuBarIcon {
    private static let height: CGFloat = 18
    private static let glyphWidth: CGFloat = 18
    private static let badgeSize: CGFloat = 13
    /// The working badge has an arc around it.
    private static let ringSize: CGFloat = 18
    private static let spacing: CGFloat = 2

    /// The cmds glyph, an orange badge with how many workspaces need the user and a blue badge with how many work,
    /// circled by an arc (at `phase`). `warning` puts a red dot on the glyph's corner (an account limit at 95 % or more, or
    /// critical memory pressure, #105). Drawn when shown, so the glyph follows the menu bar's light or dark look.
    /// `assistant` (#243): a small cyan dot at the glyph's lower corner while the voice assistant is on, its opacity
    /// pulsing gently while it listens (the caller varies `alpha`); hollow while paused.
    /// The menu bar item shows cached bitmaps of this picture (`statusBitmap`, #1157); this drawing-handler image is
    /// their fallback and the reference `debug.menubar_animation` `compare` checks them against.
    static func statusImage(needingUser: Int, working: Int, phase: Double, warning: Bool = false,
                            assistant: (alpha: CGFloat, paused: Bool)? = nil) -> NSImage {
        NSImage(size: statusSize(needingUser: needingUser, working: working), flipped: false) { _ in
            drawStatus(needingUser: needingUser, working: working, phase: phase, warning: warning, assistant: assistant)
            return true
        }
    }

    /// The same picture drawn once into a bitmap (#1157), for the status item's frame cache: the menu bar shows it
    /// without the glyph's lookup, the badge text's layout and the drawing again for every frame. Drawn in
    /// `appearance` (so `labelColor` and the blue match the menu bar it goes to), at `scale` pixels per point and in
    /// `colorSpace`; nil when no bitmap could be made.
    static func statusBitmap(needingUser: Int, working: Int, phase: Double, warning: Bool,
                             assistant: (alpha: CGFloat, paused: Bool)?, appearance: NSAppearance, scale: CGFloat,
                             colorSpace: NSColorSpace) -> NSBitmapImageRep? {
        let size = statusSize(needingUser: needingUser, working: working)
        let space = colorSpace.colorSpaceModel == .rgb ? colorSpace : .sRGB
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int((size.width * scale).rounded(.up)),
                                         pixelsHigh: Int((size.height * scale).rounded(.up)), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0)?.retagging(with: space) else { return nil }
        rep.size = size  // before the context, which takes its points from it
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        appearance.performAsCurrentDrawingAppearance {
            drawStatus(needingUser: needingUser, working: working, phase: phase, warning: warning, assistant: assistant)
        }
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    static func statusSize(needingUser: Int, working: Int) -> NSSize {
        var width = glyphWidth
        if needingUser > 0 { width += spacing + badgeSize }
        if working > 0 { width += spacing + ringSize }
        return NSSize(width: width, height: height)
    }

    static func drawStatus(needingUser: Int, working: Int, phase: Double, warning: Bool,
                                   assistant: (alpha: CGFloat, paused: Bool)?) {
        if let glyph = NSImage(systemSymbolName: "apple.terminal", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .regular).applying(.init(paletteColors: [.labelColor]))) {
            let size = glyph.size
            glyph.draw(in: NSRect(x: (glyphWidth - size.width) / 2, y: (height - size.height) / 2,
                                  width: size.width, height: size.height))
        }
        if warning {
            let dot = NSRect(x: glyphWidth - 7, y: height - 8, width: 7, height: 7)
            ChromeColors.failed.setFill()
            NSBezierPath(ovalIn: dot).fill()
        }
        if let assistant {
            let dot = NSRect(x: glyphWidth - 6.5, y: 0.5, width: 6, height: 6)
            let color = NSColor(srgbRed: 0.31, green: 0.85, blue: 1.0, alpha: assistant.alpha)
            if assistant.paused {
                color.setStroke()
                let ring = NSBezierPath(ovalIn: dot.insetBy(dx: 0.7, dy: 0.7))
                ring.lineWidth = 1.2
                ring.stroke()
            } else {
                color.setFill()
                NSBezierPath(ovalIn: dot).fill()
            }
        }
        var x = glyphWidth + spacing
        if needingUser > 0 {
            drawBadge(needingUser, color: ChromeColors.needsYou, text: ChromeColors.onNeedsYou,
                      in: NSRect(x: x, y: (height - badgeSize) / 2, width: badgeSize, height: badgeSize))
            x += badgeSize + spacing
        }
        if working > 0 {
            let ring = NSRect(x: x, y: (height - ringSize) / 2, width: ringSize, height: ringSize)
            drawBadge(working, color: ChromeColors.horizon, text: ChromeColors.onHorizon,
                      in: ring.insetBy(dx: (ringSize - badgeSize) / 2, dy: (ringSize - badgeSize) / 2))
            drawArc(in: ring.insetBy(dx: 0.8, dy: 0.8), phase: phase, color: ChromeColors.horizon, lineWidth: 1.6)
        }
    }

    /// A workspace's state mark in the menu (16 pt): a turning arc while working, else the shape and colour of `StateMark`.
    /// `highlighted`: the item under the pointer, on the accent-coloured selection, where the marks are drawn in white
    /// (a blue arc would vanish there).
    static func stateImage(_ state: MenuBarSummary.State, phase: Double, highlighted: Bool = false) -> NSImage {
        let size = NSSize(width: 16, height: 16)
        let ink: NSColor? = highlighted ? .white : nil
        return NSImage(size: size, flipped: false) { rect in
            switch state {
            case .working:
                let color = ink ?? ChromeColors.horizon
                color.withAlphaComponent(highlighted ? 0.35 : 0.2).setStroke()
                let track = NSBezierPath(ovalIn: rect.insetBy(dx: 2, dy: 2))
                track.lineWidth = 2
                track.stroke()
                drawArc(in: rect.insetBy(dx: 2, dy: 2), phase: phase, color: color, lineWidth: 2)
            case .needsUser:
                drawSymbol(StateMark.question.symbol, color: ChromeColors.needsYou, highlighted: highlighted, in: rect)
            case .failed:
                drawSymbol(StateMark.failure.symbol, color: ChromeColors.failed, highlighted: highlighted, in: rect)
            case .notice:
                drawSymbol(StateMark.notice.symbol, color: ChromeColors.notice, highlighted: highlighted, in: rect)
            case .done:
                drawSymbol("checkmark.circle.fill", color: ChromeColors.done, highlighted: highlighted, in: rect)
            case .idle:
                (ink ?? .secondaryLabelColor).setFill()
                NSBezierPath(ovalIn: NSRect(x: rect.midX - 3, y: rect.midY - 3, width: 6, height: 6)).fill()
            case .stopped:
                (ink ?? .tertiaryLabelColor).setStroke()
                let ring = NSBezierPath(ovalIn: NSRect(x: rect.midX - 3.5, y: rect.midY - 3.5, width: 7, height: 7))
                ring.lineWidth = 1.2
                ring.stroke()
            }
            return true
        }
    }

    /// A filled mark with its sign cut out in the text colour for that fill. On the selection: white, with the sign in
    /// the colour for Light, the one that is strong enough on white.
    private static func drawSymbol(_ name: String, color: NSColor, highlighted: Bool, in rect: NSRect) {
        guard highlighted, let light = NSAppearance(named: .aqua) else {
            symbol(name, colors: [color == ChromeColors.needsYou ? ChromeColors.onNeedsYou : ChromeColors.onHorizon, color])?.draw(in: rect)
            return
        }
        light.performAsCurrentDrawingAppearance { symbol(name, colors: [color, .white])?.draw(in: rect) }
    }

    private static func symbol(_ name: String, colors: [NSColor]) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .regular).applying(.init(paletteColors: colors)))
    }

    /// A third of a circle, turned by `phase`.
    private static func drawArc(in rect: NSRect, phase: Double, color: NSColor, lineWidth: CGFloat) {
        let start = 90 - phase * 360
        let arc = NSBezierPath()
        arc.appendArc(withCenter: NSPoint(x: rect.midX, y: rect.midY), radius: rect.width / 2,
                      startAngle: start, endAngle: start - 120, clockwise: true)
        arc.lineWidth = lineWidth
        arc.lineCapStyle = .round
        color.setStroke()
        arc.stroke()
    }

    private static func drawBadge(_ count: Int, color: NSColor, text ink: NSColor, in rect: NSRect) {
        color.setFill()
        NSBezierPath(ovalIn: rect).fill()
        let text = count > 9 ? "9+" : "\(count)"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: count > 9 ? 7.5 : 9.5, weight: .bold),
            .foregroundColor: ink,
        ]
        let size = text.size(withAttributes: attributes)
        text.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), withAttributes: attributes)
    }
}
