import AppKit
import CmdsCore

/// Hosts a pane's content view and draws the focus outline and the attention ring above it.
final class PaneContainerView: NSView {
    let paneID: String
    private let ring = AttentionRingView()

    var attention = false {
        didSet { if attention != oldValue { updateRing() } }
    }

    /// What the ring calls for: its colour (#1364).
    var mark: StateMark? {
        didSet { ring.mark = mark }
    }

    /// Subtle outline for the focused pane when the workspace shows several panes.
    var showsFocus = false {
        didSet { if showsFocus != oldValue { updateRing() } }
    }

    private(set) var content: NSView
    /// Covers the content (SSH panes: Disconnected / Reconnect); below the ring.
    private(set) var overlay: NSView?

    /// The grip that moves the pane by drag (#218); shown while the mouse is near the top edge.
    let dragHandle: PaneDragHandleView
    /// Height of the strip along the top edge where the grip appears.
    private static let handleZoneHeight: CGFloat = 22
    /// The tracking area of that strip; replaced (only it) when the bounds change.
    private var handleZone: NSTrackingArea?

    init(paneID: String, content: NSView) {
        self.paneID = paneID
        self.content = content
        dragHandle = PaneDragHandleView(paneID: paneID)
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        wantsLayer = true
        pin(content)
        dragHandle.isHidden = true
        let size = PaneDragHandleView.size
        dragHandle.frame = NSRect(x: (bounds.width - size.width) / 2, y: bounds.height - size.height,
                                  width: size.width, height: size.height)
        dragHandle.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin]  // top centre
        addSubview(dragHandle)
        ring.frame = bounds
        ring.autoresizingMask = [.width, .height]
        addSubview(ring)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Swaps the hosted view (an SSH pane gets a new terminal surface on reconnect).
    func setContent(_ view: NSView) {
        guard view !== content else { return }
        content.removeFromSuperview()
        content = view
        pin(view, below: overlay ?? banner ?? ring)
        updateRing()
    }

    func setOverlay(_ view: NSView?) {
        guard view !== overlay else { return }
        overlay?.removeFromSuperview()
        overlay = view
        if let view { pin(view, below: banner ?? ring) }
        updateRing()
    }

    /// Slim bar along the top edge (agent session resume offer); above content and overlay, below the ring.
    private(set) var banner: NSView?

    func setBanner(_ view: NSView?) {
        guard view !== banner else { return }
        banner?.removeFromSuperview()
        banner = view
        guard let view else { return }
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view, positioned: .below, relativeTo: ring)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            view.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            view.topAnchor.constraint(equalTo: topAnchor, constant: 8),
        ])
    }

    /// The find bar (⌘F, `TerminalFind`) in the top-right corner, above everything but the ring.
    private(set) var findBar: NSView?

    func setFindBar(_ view: NSView?) {
        guard view !== findBar else { return }
        findBar?.removeFromSuperview()
        findBar = view
        guard let view else { return }
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view, positioned: .below, relativeTo: ring)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 8),
            view.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            view.topAnchor.constraint(equalTo: topAnchor, constant: 8),
        ])
    }

    /// Outline of the find bar's selected hit (frame set by `TerminalFind`), right above the content.
    private(set) var findMarker: NSView?

    func setFindMarker(_ view: NSView?) {
        guard view !== findMarker else { return }
        findMarker?.removeFromSuperview()
        findMarker = view
        guard let view else { return }
        addSubview(view, positioned: .above, relativeTo: content)
    }

    /// Acts only while the pane is in no window (its workspace not shown, a tab behind another): the pane takes the
    /// size it will have when shown and its content follows at once, so a terminal's columns and rows are right
    /// before it is ever shown, nothing wraps at a wrong width and nothing is resized on show (#1175). Nothing is
    /// drawn: a terminal surface is hidden from its renderer first.
    /// `scale`: the backing scale of the window it will show in (a terminal never shown in a window takes it).
    func sizeOffscreen(_ size: NSSize, scale: CGFloat? = nil) {
        guard window == nil, size.width > 0, size.height > 0 else { return }
        let resizes = frame.size != size || content.frame.size != size
        guard resizes || needsLayout else { return }
        if resizes { (content as? GhosttySurfaceView)?.prepareForOffscreen(scale: scale) }
        if frame.size != size { setFrameSize(size) }
        if content.frame.size != bounds.size { needsLayout = true }
        layoutSubtreeIfNeeded()
    }

    private func pin(_ view: NSView, below sibling: NSView? = nil) {
        view.translatesAutoresizingMaskIntoConstraints = false
        if let sibling, sibling.superview === self {
            addSubview(view, positioned: .below, relativeTo: sibling)
        } else {
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: leadingAnchor),
            view.trailingAnchor.constraint(equalTo: trailingAnchor),
            view.topAnchor.constraint(equalTo: topAnchor),
            view.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let handleZone { removeTrackingArea(handleZone) }
        let zone = NSRect(x: 0, y: bounds.height - Self.handleZoneHeight, width: bounds.width, height: Self.handleZoneHeight)
        let area = NSTrackingArea(rect: zone, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self)
        addTrackingArea(area)
        handleZone = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard dragHandle.isHidden else { return }
        // Above banners and the find bar that came later; the ring stays on top.
        addSubview(dragHandle, positioned: .below, relativeTo: ring)
        dragHandle.isHidden = false
    }

    override func mouseExited(with event: NSEvent) {
        if !dragHandle.isDragging { dragHandle.isHidden = true }
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        // Keep the ring above content that engines may add later.
        if subview !== ring, ring.superview === self { addSubview(ring, positioned: .above, relativeTo: nil) }
    }

    /// The appearance whose colours show on the pane's content: of a terminal by its theme, which need not match the
    /// window's (dark terminals in a light window); else nil, the window's.
    var ringAppearance: NSAppearance? {
        guard overlay == nil, let terminal = content as? GhosttySurfaceView,
              let ground = terminal.ground ?? GhosttyRuntime.themeGround else { return nil }
        return NSAppearance(named: ColorRole.isDark(ground) ? .darkAqua : .aqua)
    }

    /// `ringAppearance` changed: the frame of a tile follows its pane.
    var onRingAppearance: (() -> Void)?

    func updateRing() {
        let appearance = ringAppearance
        if ring.appearance?.name != appearance?.name {
            ring.appearance = appearance
            onRingAppearance?()
        }
        ring.state = attention ? .attention : (showsFocus ? .focused : .off)
    }
}

/// Non-interactive overlay: a coloured border when lit, pulsing for a question only (#1364).
final class AttentionRingView: NSView {
    enum State { case off, focused, attention }

    var state: State = .off {
        didSet { if state != oldValue { apply() } }
    }

    var mark: StateMark? {
        didSet { if mark != oldValue, state == .attention { apply() } }
    }

    /// The part of the frame that lies on another ground than the rest (the terminal in a tile), and the appearance whose
    /// colours show there.
    var part: (area: NSRect, appearance: NSAppearance)? {
        didSet {
            if part?.area != oldValue?.area || part?.appearance.name != oldValue?.appearance.name, state == .attention { apply() }
        }
    }

    private var partLayers: [CALayer] = []
    private var ringColor: NSColor { (mark ?? .notice).color }
    private static let pulseKey = "cmds.pulse"
    /// The attention ring pulses only while its window is seen (also from another app: it calls the eye, #1158).
    private lazy var visibility = AnimationVisibility(whileActive: false) { [weak self] in
        if self?.state == .attention { self?.apply() }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.masksToBounds = false
        apply()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        visibility.follow(window)
        if window != nil { apply() } // layer animations do not survive re-parenting reliably
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if window != nil { apply() }
    }

    private func light(_ layer: CALayer, as appearance: NSAppearance) {
        layer.borderWidth = 2.5
        appearance.performAsCurrentDrawingAppearance {
            layer.borderColor = ringColor.cgColor
            layer.shadowColor = ringColor.cgColor
        }
        layer.shadowRadius = 6
        layer.shadowOffset = .zero
        layer.shadowOpacity = 0.9
    }

    override func layout() {
        super.layout()
        updatePart()
    }

    /// Lit with a `part` in other colours: the frame is drawn by two layers, the second one cut to `part`, and not by the
    /// view's own layer, whose border would lie over them.
    private func updatePart() {
        let match: [NSAppearance.Name] = [.aqua, .darkAqua]
        guard let layer, state == .attention, let part,
              part.appearance.bestMatch(from: match) != effectiveAppearance.bestMatch(from: match) else {
            partLayers.forEach { $0.removeFromSuperlayer() }
            partLayers = []
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if partLayers.isEmpty {
            partLayers = [CALayer(), CALayer()]
            partLayers[1].mask = CALayer()
            partLayers[1].mask?.backgroundColor = .black
            partLayers.forEach { layer.addSublayer($0) }
        }
        for (piece, appearance) in zip(partLayers, [effectiveAppearance, part.appearance]) {
            piece.frame = bounds
            piece.cornerRadius = layer.cornerRadius
            light(piece, as: appearance)
        }
        partLayers[1].mask?.frame = part.area
        layer.borderWidth = 0
        layer.shadowOpacity = 0
        CATransaction.commit()
    }

    private func apply() {
        guard let layer else { return }
        layer.removeAnimation(forKey: Self.pulseKey)
        updatePart()
        switch state {
        case .off:
            layer.borderWidth = 0
            layer.shadowOpacity = 0
        case .focused:
            layer.borderWidth = 1
            // Resolved for the view's appearance (the main window's), not the app's (#1129).
            effectiveAppearance.performAsCurrentDrawingAppearance {
                layer.borderColor = ChromeColors.horizon.cgColor
            }
            layer.shadowOpacity = 0
        case .attention:
            if partLayers.isEmpty { light(layer, as: effectiveAppearance) }
            guard visibility.isLive, mark == .question else { return }
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 1.0
            pulse.toValue = 0.35
            pulse.duration = 0.9
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(pulse, forKey: Self.pulseKey)
        }
    }
}
