import AppKit
import CmdsCore
import CmdsPasteboard

/// The own engine's view (stage 4): shows the images `VTScreenRenderer` makes of the screen, and sends keys and input
/// methods to the session.
/// Step 6: the mouse selects text as libghostty's `Surface.zig` does (`VTSelectionGesture`), or goes to the program
/// while it reports the mouse (Shift selects anyway, unless the program gets it too). The wheel scrolls the viewport through the history, reports
/// to a program that reports the mouse, or sends cursor keys on the alternate screen (`Surface.scrollCallback`).
@MainActor
final class VTTerminalView: NSView, NSTextInputClient {
    weak var owner: VTTerminalSurface?
    weak var keyboardRedirect: NSView? {
        didSet {
            guard let keyboardRedirect, window?.firstResponder === self else { return }
            window?.makeFirstResponder(keyboardRedirect)
        }
    }
    var lastKeyDownAt: Date?
    private(set) var lastKeyWasReturn = false
    /// Set by the surface when it closes: the view then sends nothing more to the session.
    var closed = false {
        didSet {
            if closed {
                dismissConfirmation()
                stopAutoscroll()
                watchWindow(false)
                setLinkHover(nil)
                blink(false)
                if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
                settingsObserver = nil
            }
        }
    }

    private let session: VTSession
    private static let builtInFonts = Bundle.main.resourceURL.map {
        VTBuiltInFonts(folder: $0.appendingPathComponent("Fonts"))
    }
    private var fonts = VTFontFamilies()
    private var metrics: VTFontMetrics?
    private var fontPoints = 13.0
    /// The size chosen for this pane alone.
    private var ownPoints: Double?
    /// The settings they were made from.
    private var fontSettings: (family: String?, points: Double?) = (nil, nil)
    /// Makes the images of the screen off the main thread; nil without a GPU (nothing is drawn then).
    private var renderer: VTScreenRenderer?
    /// Shows the last image at the view's top left, in its own size, also while the view's size changes.
    private let imageLayer = CALayer()
    private var configuration = VTUserConfig()
    /// `configuration.drawnColors`.
    private var colors = VTUserConfig().drawnColors
    private var isDark = WindowAppearance.mainWindowIsDark
    private var settingsObserver: NSObjectProtocol?
    /// Runs while a blinking cursor is shown and the view is focused.
    private var blinkTimer: Timer?
    private var isBlinkOn = true
    private var blinkRestarted = Date.distantPast
    /// The view's size when an image was last asked for.
    private var drawnSize = CGSize.zero
    /// The cell in points (libghostty's metrics are in pixels at the window's scale).
    private var cell = CGSize(width: 8, height: 16)
    private var scale: CGFloat = 0
    /// Where the grid starts, in points.
    private var origin = CGPoint.zero
    private var markedText = NSMutableAttributedString()
    private var markedSelection = NSRange(location: 0, length: 0)
    /// The texts the input method makes of the key `keyDown` is handling; nil: of none.
    private var keyTexts: [String]?
    private var heldKeys = VTHeldKeys()
    private var keySequence = VTKeySequence()
    /// The grid and cell size last sent to the session.
    private var sentSize: (rows: Int, columns: Int, width: Int, height: Int)?
    private var confirmation: NSAlert?
    /// Clicks and drags selecting text.
    private var gesture = VTSelectionGesture()
    /// Wheel and trackpad deltas not yet a whole row or column.
    private var wheel = VTScrollWheel()
    /// Buttons whose press went to the program: their drags and release go there too, whatever Shift or the
    /// program's mouse mode do meanwhile, so every press it got has its release.
    private var capturedButtons: Set<VTMouseButton> = []
    private var trackingArea: NSTrackingArea?
    /// The click only moved the keyboard focus here: its drag and release select nothing.
    private var focusClick = false
    /// Ticks while a selection drag is at or past the top or bottom edge (`gesture.autoscroll`).
    private var autoscrollTimer: Timer?
    /// The viewport cell the pointer is over while it is over a link with the link modifiers held (libghostty's
    /// `mouse.over_link` and the renderer's `mouse.point`): the link is underlined and the pointer is a hand.
    private var linkHover: VTSelection.Point?
    /// The cells of that link when it was found: a move within the same link draws nothing again.
    private var linkHoverSelection: VTSelection?
    /// Modifier changes reach only the focused view: this sees them for every pane under the pointer; also keys let go with ⌘ held.
    private var eventMonitor: Any?
    private var keyObservers: [NSObjectProtocol] = []
    /// The cell and modifiers the link under the pointer was last looked up for (libghostty's `mouse.link_point`).
    private var linkLookup: (point: VTSelection.Point, flags: NSEvent.ModifierFlags)?

    init(session: VTSession) {
        self.session = session
        super.init(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        wantsLayer = true
        clipsToBounds = true // the last image may be larger than a view that just shrank
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        imageLayer.anchorPoint = .zero
        imageLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(imageLayer)
        renderer = VTScreenRenderer(session: session) { [weak self] in self?.show($0) }
        settingsObserver = NotificationCenter.default.addObserver(
            forName: AppSettings.didChange, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.settingsChanged() } }
        updateConfiguration()
        updateFont()
        registerForDraggedTypes([.fileURL, .string])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { keyboardRedirect == nil && !closed }

    // MARK: Size

    /// The fonts of the user's Ghostty config, and the cell as `VTFontMetrics` computes it. The font of cmds › Settings
    /// takes the place of `font-family` only, as for libghostty: a `font-family-bold` stays.
    private func updateFont() {
        let settings = AppSettings.shared
        fontSettings = (settings.terminalFontFamily, settings.terminalFontSize)
        fontPoints = ownPoints ?? settings.terminalFontSize ?? configuration.fontSize
        fonts = configuration.fonts
        if let family = settings.terminalFontFamilyName { fonts.regular = [family] }
        fonts = fonts.completed
        // Out of a window the scale it had stays.
        scale = window?.backingScaleFactor ?? (scale > 0 ? scale : NSScreen.main?.backingScaleFactor ?? 2)
        let metrics = VTFontMetrics(families: fonts, points: fontPoints, scale: scale, builtIn: Self.builtInFonts)
        self.metrics = metrics
        cell = CGSize(width: CGFloat(metrics.cellWidth) / scale, height: CGFloat(metrics.cellHeight) / scale)
        resizeGrid()
        needsDisplay = true
    }

    /// Any setting may have changed: the font and the colours are read again only when they did.
    private func settingsChanged() {
        guard !closed else { return }
        let settings = AppSettings.shared
        let changed = updateConfiguration()
        if changed || settings.terminalFontSize != fontSettings.points
            || settings.terminalFontFamily != fontSettings.family {
            updateFont()
        }
    }

    /// The user's config for the window's appearance; whether it is another one than before. Until the view is in a
    /// window, as the main window (#1198).
    @discardableResult
    private func updateConfiguration() -> Bool {
        if window != nil { isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
        let new = VTConfiguration.current(isDark: isDark), changed = new != configuration
        configuration = new
        (wheel.precisionMultiplier, wheel.discreteMultiplier) = (new.behaviour.precisionMultiplier, new.behaviour.discreteMultiplier)
        if changed { colors = new.drawnColors }
        session.configure(new, isDark: isDark)
        return changed
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if !closed, updateConfiguration() { updateFont() }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if let window, window.backingScaleFactor != scale { updateFont() }
    }

    override func layout() {
        super.layout()
        resizeGrid()
        if bounds.size != drawnSize { needsDisplay = true }
    }

    /// Rows and columns that fit the view, to the session and the program (SIGWINCH) when they or the cell's pixel
    /// size change. A view too small for one cell (a pane being laid out or collapsed) changes nothing.
    private func resizeGrid() {
        let pixels = (width: Int((bounds.width * scale).rounded()), height: Int((bounds.height * scale).rounded()))
        let width = Int((cell.width * scale).rounded()), height = Int((cell.height * scale).rounded())
        guard !closed, let layout = VTGridLayout(width: pixels.width, height: pixels.height, cellWidth: width,
                                                 cellHeight: height, scale: Double(scale), config: configuration)
        else { return }
        origin = CGPoint(x: CGFloat(layout.left) / scale, y: CGFloat(layout.top) / scale)
        let size = (rows: layout.rows, columns: layout.columns, width: width, height: height)
        if let sentSize, sentSize == size { return }
        sentSize = size
        session.resize(rows: size.rows, columns: size.columns, cellWidth: size.width, cellHeight: size.height)
        needsDisplay = true
    }

    func cellRect(row: Int, column: Int, width: Int) -> NSRect? {
        let grid = session.gridSize
        guard row >= 0, row < grid.rows, column >= 0, column < grid.cols else { return nil }
        // `cellRect` is in the view's coordinates, which are flipped here.
        return NSRect(x: origin.x + CGFloat(column) * cell.width, y: origin.y + CGFloat(row) * cell.height,
                      width: cell.width * CGFloat(max(width, 1)), height: cell.height)
    }

    // MARK: Drawing

    override var wantsUpdateLayer: Bool { true }

    /// AppKit calls this at most once a frame of the display: asks for an image of the screen as it is now.
    override func updateLayer() {
        if layer?.backgroundColor == nil { showBackground(colors.background) }
        // Nothing is made for a window nobody sees; `didChangeOcclusionState` draws it once it shows.
        guard isSeen else { return }
        // Shown again: with an image at once, not empty until the next one is made.
        if imageLayer.contents == nil, let image = renderer?.image(options()) { show(image) }
        drawImage()
    }

    private var isSeen: Bool {
        guard let window else { return false }
        return !isHiddenOrHasHiddenAncestor && (window.occlusionState.contains(.visible) || TerminalEngineProvider.measuresUnseen)
    }

    /// A terminal nobody sees keeps no images, tens of megabytes each time (libghostty frees its frames too), and no
    /// timer.
    private func freeIfUnseen() {
        guard !isSeen else { return }
        blink(false)
        imageLayer.contents = nil
        renderer?.releaseImages()
    }

    /// `updateLayer` for a window that shows; the DEBUG API also uses it for one that does not.
    func drawImage() {
        guard !closed else { return }
        renderer?.draw(options())
    }

    private func options() -> VTScreenRenderer.Options {
        drawnSize = bounds.size
        var options = VTScreenRenderer.Options(width: Int((bounds.width * scale).rounded()),
                                               height: Int((bounds.height * scale).rounded()), fonts: fonts,
                                               fontPoints: fontPoints, scale: Double(scale),
                                               colors: colors)
        options.builtInFonts = Self.builtInFonts
        options.metrics = metrics
        options.left = Int((origin.x * scale).rounded())
        options.top = Int((origin.y * scale).rounded())
        options.cursorStyle = configuration.cursorStyle
        options.cursorAlpha = configuration.cursorAlpha
        options.paddingColor = configuration.paddingColor
        options.minimumContrast = Float(configuration.minimumContrast)
        options.isFocused = isFocused
        options.isBlinkOn = isBlinkOn
        options.composing = markedText.string
        options.pointer = linkHover
        return options
    }

    /// Set in `becomeFirstResponder`, before the window says so.
    private var isFirstResponder = false
    /// The program's pointer, and what a held modifier key shows instead (`VTPointerShape.whileSelecting`).
    private var pointerShape = VTPointerShape.text
    private var selectingPointer: VTPointerShape?
    /// What the session was last told (`tellFocus`).
    private var toldFocus = false

    private var isFocused: Bool {
        guard let window, window.firstResponder === self else { return false }
        return window.isKeyWindow || TerminalEngineProvider.measuresUnseen
    }

    /// Around the image while the view grows.
    private func showBackground(_ color: VTColorScheme.RGB) {
        layer?.backgroundColor = CGColor(srgbRed: CGFloat(color.r) / 255, green: CGFloat(color.g) / 255,
                                         blue: CGFloat(color.b) / 255, alpha: 1)
    }

    private func show(_ image: VTScreenRenderer.Image) {
        guard !closed else { return }
        showBackground(image.background)
        imageLayer.contentsScale = image.scale
        imageLayer.bounds = CGRect(x: 0, y: 0, width: CGFloat(image.surface.width) / image.scale,
                                   height: CGFloat(image.surface.height) / image.scale)
        imageLayer.position = .zero
        imageLayer.contents = image.surface
        blink(image.cursorBlinks && isFocused && isSeen)
        // The output may have moved the link away from under the pointer: no hand over plain text then.
        if linkHover != nil, image.pointer == linkHover, !image.pointerIsOnLink { setLinkHover(nil, setCursor: false) }
    }

    /// Starts or stops the cursor's blinking, 0.6 s a half as libghostty's.
    private func blink(_ blinks: Bool) {
        guard blinks != (blinkTimer != nil) else { return }
        blinkTimer?.invalidate()
        blinkTimer = nil
        isBlinkOn = true
        guard blinks else { return }
        let timer = Timer(timeInterval: 0.6, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            MainActor.assumeIsolated {
                self.isBlinkOn.toggle()
                self.needsDisplay = true
            }
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        blinkTimer = timer
    }

    /// The cursor shows at once, and a whole half longer (a key was pressed, or the focus came).
    private func restartBlinking() {
        blinkTimer?.fireDate = Date(timeIntervalSinceNow: 0.6)
        guard !isBlinkOn else { return }
        isBlinkOn = true
        needsDisplay = true
    }

    /// New output: the cursor stays on while a program writes (`Termio.zig`, at most every half second).
    func outputArrived() {
        needsDisplay = true
        guard blinkTimer != nil, Date().timeIntervalSince(blinkRestarted) > 0.5 else { return }
        blinkRestarted = Date()
        restartBlinking()
    }

    // MARK: Focus

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted, !closed {
            isFirstResponder = true
            tellFocus()
            owner?.viewDidBecomeFocused()
            restartBlinking()
            needsDisplay = true
        }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned, !closed {
            isFirstResponder = false
            tellFocus()
            blink(false)
            needsDisplay = true
        }
        return resigned
    }

    /// The program is told when the view gets or loses the keyboard, which it has only in the key window: agents that
    /// notify only while they are not looked at depend on it.
    private func tellFocus() {
        let focused = isFirstResponder && (window?.isKeyWindow ?? false || TerminalEngineProvider.measuresUnseen)
        guard focused != toldFocus, !closed else { return }
        toldFocus = focused
        if !focused { heldKeys.releaseAll().forEach { session.key($0) } }
        session.focus(focused)
    }

    // MARK: Mouse

    override func updateTrackingAreas() {
        // Only this view's own area (AppKit keeps others for tooltips and cursor rects); moves only while the
        // window is key, so a program is not told about a pointer passing over a window in the background.
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .inVisibleRect,
                                                          .activeInKeyWindow],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
        super.updateTrackingAreas()
    }

    /// The event's point in pixels from the view's top left (the view is flipped).
    private func pixelPoint(_ event: NSEvent) -> (x: Double, y: Double) {
        pixelPoint(convert(event.locationInWindow, from: nil))
    }

    private func pixelPoint(_ point: NSPoint) -> (x: Double, y: Double) {
        (Double(point.x * scale), Double(point.y * scale))
    }

    /// The grid cell under the event, clamped to the grid (libghostty's `posToViewport`).
    private func viewportPoint(_ event: NSEvent) -> VTSelection.Point {
        viewportPoint(convert(event.locationInWindow, from: nil))
    }

    private func viewportPoint(_ point: NSPoint) -> VTSelection.Point {
        let grid = session.gridSize
        guard cell.width > 0, cell.height > 0 else { return VTSelection.Point(row: 0, column: 0) }
        let column = Int(((point.x - origin.x) / cell.width).rounded(.down))
        let row = Int(((point.y - origin.y) / cell.height).rounded(.down))
        return VTSelection.Point(row: min(max(row, 0), max(grid.rows - 1, 0)),
                                 column: min(max(column, 0), max(grid.cols - 1, 0)))
    }

    /// Whether the event goes to the program: it reports the mouse, and Shift is not held or it gets that too.
    private func reportsMouse(_ event: NSEvent) -> Bool {
        !closed && session.reportsMouse(shift: event.modifierFlags.contains(.shift))
    }

    var behaviour: VTBehaviour { configuration.behaviour }

    private func report(_ action: VTMouseEvent.Action, _ button: VTMouseButton?, _ event: NSEvent) {
        let pixel = pixelPoint(event), grid = session.gridSize
        let cellWidth = UInt32(max(cell.width * scale, 1)), cellHeight = UInt32(max(cell.height * scale, 1))
        var geometry = VTMouseGeometry(width: UInt32(max(bounds.width * scale, 0)),
                                       height: UInt32(max(bounds.height * scale, 0)),
                                       cellWidth: cellWidth, cellHeight: cellHeight)
        let left = UInt32((origin.x * scale).rounded()), top = UInt32((origin.y * scale).rounded())
        geometry.paddingLeft = left
        geometry.paddingTop = top
        // The rest of the view past the grid, so the encoder's grid is the session's.
        let gridWidth = UInt32(grid.cols) * cellWidth, gridHeight = UInt32(grid.rows) * cellHeight
        geometry.paddingRight = geometry.width > left + gridWidth ? geometry.width - left - gridWidth : 0
        geometry.paddingBottom = geometry.height > top + gridHeight ? geometry.height - top - gridHeight : 0
        let mouseEvent = VTMouseEvent(action: action, button: button, mods: .init(macFlags: event.modifierFlags.rawValue),
                                      x: Float(pixel.x), y: Float(pixel.y))
        session.mouse(mouseEvent, geometry: geometry, anyButtonPressed: !capturedButtons.isEmpty)
    }

    private func selectionChanged(_ changed: Bool) {
        if changed { needsDisplay = true }
    }

    private func clearSelection() {
        guard session.selection != nil else { return }
        session.clearSelection()
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        let target = keyboardRedirect ?? self
        // A click that only moves the focus between panes (as GhosttySurfaceView's) neither selects nor reports.
        focusClick = keyboardRedirect == nil && window.firstResponder !== self && NSApp.isActive && window.isKeyWindow
        window.makeFirstResponder(target)
        guard !focusClick, !closed else { return }
        if reportsMouse(event) {
            capturedButtons.insert(.left)
            clearSelection()
            gesture.reset()
            report(.press, .left, event)
            return
        }
        let time = event.timestamp, interval = behaviour.clickInterval ?? NSEvent.doubleClickInterval
        if event.modifierFlags.contains(.shift), session.selection != nil,
           gesture.extends(at: time, repeatInterval: interval) {
            // Shift-click goes on from the last press as a drag would.
            dragSelection(event)
            return
        }
        let pixel = pixelPoint(event)
        selectionChanged(session.selectionPress(&gesture, viewport: viewportPoint(event), time: time, x: pixel.x,
                                                y: pixel.y, maxDistance: Double(cell.width * scale),
                                                repeatInterval: interval))
    }

    override func mouseDragged(with event: NSEvent) {
        guard !focusClick, !closed else { return }
        setLinkHover(nil)
        if capturedButtons.contains(.left) {
            reportMotion(event)
            return
        }
        // Shift held with a button pressed: no report (kitty's override), the selection goes on.
        dragSelection(event)
    }

    private func dragSelection(_ event: NSEvent) {
        guard cell.width > 0, session.gridSize.cols > 0 else { return }
        let pixel = pixelPoint(event)
        selectionChanged(session.selectionDrag(&gesture, viewport: viewportPoint(event), x: pixel.x, y: pixel.y,
                                               rectangle: event.modifierFlags.contains(.option),
                                               geometry: selectionGeometry))
        updateAutoscroll()
    }

    private var selectionGeometry: VTSelectionGesture.Geometry {
        VTSelectionGesture.Geometry(columns: session.gridSize.cols, cellWidth: Int(cell.width * scale),
                                    paddingLeft: Int((origin.x * scale).rounded()), screenHeight: Int(bounds.height * scale))
    }

    // MARK: Autoscroll

    /// A drag at or past the top or bottom edge scrolls on a timer while the pointer stays there (Surface.zig's
    /// `selection_scroll`, every `autoscrollInterval`), so a selection can grow past what is shown.
    private func updateAutoscroll() {
        if gesture.autoscroll == .none || closed {
            stopAutoscroll()
        } else if autoscrollTimer == nil {
            let timer = Timer(timeInterval: VTSelectionGesture.autoscrollInterval, repeats: true) { [weak self] timer in
                MainActor.assumeIsolated {
                    guard let self else { return timer.invalidate() }
                    self.autoscrollTick()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            autoscrollTimer = timer
        }
    }

    private func stopAutoscroll() {
        autoscrollTimer?.invalidate()
        autoscrollTimer = nil
    }

    private func autoscrollTick() {
        guard let window, !closed, NSEvent.pressedMouseButtons & 1 != 0 else {
            // The button went up where no release reaches this view: the drag is over.
            stopAutoscroll()
            if !closed { session.selectionRelease(&gesture, viewport: nil) }
            return
        }
        guard cell.width > 0, session.gridSize.cols > 0 else { return }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        let pixel = pixelPoint(point)
        selectionChanged(session.selectionAutoscrollTick(&gesture, viewport: viewportPoint(point), x: pixel.x,
                                                         y: pixel.y,
                                                         rectangle: NSEvent.modifierFlags.contains(.option),
                                                         geometry: selectionGeometry))
        if gesture.autoscroll == .none { stopAutoscroll() }
    }

    override func mouseUp(with event: NSEvent) {
        if focusClick {
            focusClick = false
            return
        }
        stopAutoscroll()
        if capturedButtons.remove(.left) != nil {
            if !closed { report(.release, .left, event) }
            return
        }
        guard !closed else { return }
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        session.selectionRelease(&gesture, viewport: inside ? viewportPoint(event) : nil)
        copySelected()
        // ⌘-click on a link (Surface.zig: on the release, when the click did not drag).
        // A single click only: the second release of a double click would open it again.
        if inside, linkModifiers(event), !gesture.dragged, gesture.clickCount == 1,
           let link = session.link(atViewport: viewportPoint(event)) {
            open(link)
            return
        }
        // A click in the shell's command line moves its cursor there.
        if inside, !gesture.dragged, gesture.clickCount > 0, session.promptClick(viewport: viewportPoint(event)) {
            noteKeyInput()
        }
    }

    /// `copy-on-select`, once a selection is made.
    private func copySelected() {
        if behaviour.selectionCopies { copySelection() }
    }

    // MARK: Links

    /// The modifiers that make a click a link click: exactly ⌘ (`ctrlOrSuper`), Shift left out while the program
    /// reports the mouse (`mouseModsWithCapture`: Shift is what takes the mouse back from it).
    private func linkModifiers(_ event: NSEvent) -> Bool { linkModifiers(event.modifierFlags) }

    private func linkModifiers(_ flags: NSEvent.ModifierFlags) -> Bool {
        var mods = VTKeyMods(macFlags: flags.rawValue).intersection([.shift, .ctrl, .alt, .command])
        if session.shiftOverridesMouse { mods.remove(.shift) }
        return mods == [.command]
    }

    /// Opens a link as the default engine does: the pane first (a file path opens in a preview pane, a server's
    /// localhost through its forward), else the default app, for allowed schemes and existing files only
    /// (`VTLinkPolicy`); a file that would run is only selected in Finder.
    private func open(_ link: VTLinkHit) {
        guard let target = VTLinkPolicy.target(link.text, osc8: link.osc8) else { return NSSound.beep() }
        let directory = owner?.workingDirectory
        // After this event: opening a preview split moves this view in the window.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.closed else { return }
                if self.owner?.openLink(link.text) == true { return }
                let url: URL?
                switch target {
                case .url(let found): url = found
                case .path(let path): url = VTLinkPolicy.fileURL(for: path, in: directory)
                }
                switch url.flatMap(VTLinkPolicy.opening) {
                case .reveal(let file): NSWorkspace.shared.activateFileViewerSelecting([file])
                case .open(let target): NSWorkspace.shared.open(target)
                case nil: NSSound.beep()
                }
            }
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        guard !closed else { return super.rightMouseDown(with: event) }
        if reportsMouse(event) {
            capturedButtons.insert(.right)
            clearSelection()
            gesture.reset()
            report(.press, .right, event)
            return
        }
        switch behaviour.rightClick {
        case .menu: break
        case .ignore: return
        case .copyOrPaste where session.selection == nil, .paste:
            clearSelection()
            return paste(nil)
        case .copy, .copyOrPaste:
            copySelection()
            return clearSelection()
        }
        if selectForContextMenu(event) { copySelected() }
        // The menu takes the events from here on: no ⌘ release or move will reach this view to end the hover.
        setLinkHover(nil, setCursor: false)
        super.rightMouseDown(with: event)
    }

    /// `right-click-action = context-menu`: the link under the pointer when the link modifiers are held, else the
    /// word, unless the click is in the selection. Whether something else is selected now.
    @discardableResult
    func selectForContextMenu(_ event: NSEvent) -> Bool {
        let point = viewportPoint(event)
        let changed = linkModifiers(event) ? session.selectLinkUnlessSelected(viewport: point) : nil
        let isNew = changed ?? session.selectWordUnlessSelected(viewport: point)
        selectionChanged(isNew)
        return isNew
    }

    override func rightMouseUp(with event: NSEvent) {
        if capturedButtons.remove(.right) != nil {
            if !closed { report(.release, .right, event) }
            return
        }
        super.rightMouseUp(with: event)
    }

    override func otherMouseDown(with event: NSEvent) {
        guard let button = Self.button(event) else { return super.otherMouseDown(with: event) }
        guard reportsMouse(event) else {
            if button == .middle, !closed, behaviour.middleClickPastes { return paste(nil) }
            return super.otherMouseDown(with: event)
        }
        capturedButtons.insert(button)
        clearSelection()
        gesture.reset()
        report(.press, button, event)
    }

    override func otherMouseUp(with event: NSEvent) {
        guard let button = Self.button(event), capturedButtons.remove(button) != nil else {
            return super.otherMouseUp(with: event)
        }
        if !closed { report(.release, button, event) }
    }

    // MARK: Wheel

    /// `Surface.scrollCallback` with the deltas `GhosttySurfaceView` passes (precise ones doubled).
    override func scrollWheel(with event: NSEvent) {
        guard !closed else { return }
        let precise = event.hasPreciseScrollingDeltas
        let factor: CGFloat = precise ? 2 : 1
        let deltas = wheel.deltas(x: Double(event.scrollingDeltaX * factor), y: Double(event.scrollingDeltaY * factor),
                                  precise: precise, cellWidth: Double(cell.width * scale),
                                  cellHeight: Double(cell.height * scale))
        guard deltas.x != 0 || deltas.y != 0 else { return }
        switch session.wheelTarget {
        case .cursorKeys:
            guard deltas.y != 0 else { return }
            clearSelection()
            session.sendAlternateScroll(rows: deltas.y)
        case .program:
            // The selection made with Shift gives way to the program, as it does for its clicks.
            clearSelection()
            for _ in 0..<abs(deltas.y) { report(.press, deltas.y > 0 ? .four : .five, event) }
            for _ in 0..<abs(deltas.x) { report(.press, deltas.x > 0 ? .six : .seven, event) }
        case .viewport:
            if deltas.y != 0, session.scrollViewport(.deltaRow(-deltas.y)) { needsDisplay = true }
        }
    }

    override func mouseMoved(with event: NSEvent) {
        refreshLinkHover(at: convert(event.locationInWindow, from: nil), flags: event.modifierFlags)
        reportMotion(event)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        // The pointer is over another view now, which sets its own cursor.
        setLinkHover(nil, setCursor: false)
    }

    override func rightMouseDragged(with event: NSEvent) {
        setLinkHover(nil)
        reportMotion(event)
    }

    override func otherMouseDragged(with event: NSEvent) {
        setLinkHover(nil)
        reportMotion(event)
    }

    /// Hidden in the window while the operations view takes the place of the panes (#1488).
    override func viewDidHide() {
        super.viewDidHide()
        session.show(isSeen)
        freeIfUnseen()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        session.show(isSeen)
        needsDisplay = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        watchWindow(window != nil && !closed)
        guard !closed else { return }
        // AppKit does not call `resignFirstResponder` when the first responder leaves the window.
        isFirstResponder = window?.firstResponder === self
        tellFocus()
        // Out of a window the release of a held key (of a shortcut that switched tabs) is not heard of.
        selectingPointer = nil
        if let window {
            // AppKit tells of the window's appearance before `window` is set.
            if updateConfiguration() || window.backingScaleFactor != scale { updateFont() }
            session.show(isSeen)
            needsDisplay = true
        } else {
            // Rebuilding a split tree takes every pane out and back in one turn (#1171).
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.window == nil else { return }
                    self.session.show(false)
                    self.freeIfUnseen()
                }
            }
        }
    }

    /// Follows the window while the view is in one. ⌘ pressed or let go over a link shows or hides its underline without a move, in whichever pane the pointer is
    /// (a local monitor: `flagsChanged` goes to the focused view only); leaving the key window hides it.
    private func watchWindow(_ on: Bool) {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        keyObservers.forEach(NotificationCenter.default.removeObserver)
        eventMonitor = nil
        keyObservers = []
        guard on, let window else { return }
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyUp]) { [weak self] event in
            if let self, let window = self.window, event.window === window, !self.closed {
                if event.type == .keyUp {
                    // AppKit tells no view when a key is let go while ⌘ is held.
                    guard event.modifierFlags.contains(.command), window.firstResponder === self else { return event }
                    self.keyUp(with: event)
                    return nil
                }
                self.modifiersChanged(event.modifierFlags, at: self.convert(window.mouseLocationOutsideOfEventStream, from: nil))
            }
            return event
        }
        // The cursor is an outline while the window is not key. Each change draws again.
        let changes: [(NSNotification.Name, (VTTerminalView) -> Void)] = [
            (NSWindow.didBecomeKeyNotification, { $0.tellFocus(); $0.restartBlinking() }),
            (NSWindow.didChangeOcclusionStateNotification, { $0.session.show($0.isSeen); $0.freeIfUnseen() }),
            (NSWindow.didResignKeyNotification, {
                $0.tellFocus()
                $0.blink(false)
                $0.setLinkHover(nil, setCursor: false)
                // Let go in another window, the keys are not heard of here.
                $0.selectingPointer = nil
                $0.window?.invalidateCursorRects(for: $0)
            }),
        ]
        keyObservers = changes.map { name, change in
            NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    change(self)
                    self.needsDisplay = true
                }
            }
        }
    }

    /// Tests only: the pointer the view's cursor rect shows, by its CSS name.
    var debugCursor: String { (linkHover == nil ? selectingPointer ?? pointerShape : .pointer).rawValue }
    /// Tests only: modifiers pressed or let go with the pointer at `location` (the real path reads the pointer).
    func debugFlagsChanged(_ flags: NSEvent.ModifierFlags, at location: NSPoint) { modifiersChanged(flags, at: location) }
    /// Tests only: the selected text.
    var debugSelection: String { session.selectionText() ?? "" }

    override func resetCursorRects() {
        addCursorRect(visibleRect, cursor: pointer)
    }

    /// A hand over a link, else what the held modifiers would select, else the program's.
    private var pointer: NSCursor { linkHover == nil ? (selectingPointer ?? pointerShape).cursor : .pointingHand }

    /// The program's pointer: the text one until it says something else (OSC 22) or follows the mouse.
    func showPointer(_ shape: VTPointerShape) {
        // Also while a modifier key is held, as libghostty shows it.
        changePointer { (pointerShape, selectingPointer) = (shape, nil) }
    }

    private func modifiersChanged(_ flags: NSEvent.ModifierFlags, at location: NSPoint) {
        let shape = VTPointerShape.whileSelecting(shift: flags.contains(.shift), option: flags.contains(.option),
                                                  reportsMouse: session.reportsMouse(shift: flags.contains(.shift)))
        changePointer { selectingPointer = shape }
        refreshLinkHover(at: location, flags: flags)
    }

    private func changePointer(_ change: () -> Void) {
        let before = pointer
        change()
        guard pointer != before, let window else { return }
        window.invalidateCursorRects(for: self)
        if window.isKeyWindow, isPointerTarget(convert(window.mouseLocationOutsideOfEventStream, from: nil)) { pointer.set() }
    }

    /// libghostty's `mouseRefreshLinks`: links are looked for with the link modifiers held, when the program does not
    /// report the mouse or Shift takes it back, and not during a drag (a drag cancels a click on a link). Only where
    /// this view is what the pointer is over (not under a banner or another view).
    private func refreshLinkHover(at location: NSPoint, flags: NSEvent.ModifierFlags) {
        guard !closed, isPointerTarget(location), linkModifiers(flags),
              !session.reportsMouse(shift: flags.contains(.shift)), capturedButtons.isEmpty,
              !(NSEvent.pressedMouseButtons & 1 != 0 && gesture.dragged)
        else {
            linkLookup = nil
            return setLinkHover(nil, setCursor: isPointerTarget(location))
        }
        let point = viewportPoint(location)
        let relevant = flags.intersection(.deviceIndependentFlagsMask)
        if let linkLookup, linkLookup.point == point, linkLookup.flags == relevant { return }
        let link = session.link(atViewport: point)
        setLinkHover(link == nil ? nil : point, selection: link?.selection)
        linkLookup = (point, relevant)
    }

    /// `location` (in this view) is inside it and the view the window would send a click there to.
    private func isPointerTarget(_ location: NSPoint) -> Bool {
        guard visibleRect.contains(location), let contentView = window?.contentView else { return false }
        var hit = contentView.hitTest(contentView.superview?.convert(location, from: self) ?? location)
        while let view = hit, view !== self { hit = view.superview }
        return hit === self
    }

    /// Shows or hides the hover (redrawn only when the link changes); `setCursor` also sets the pointer at once
    /// (only while it is over this view: elsewhere another view's cursor stands).
    private func setLinkHover(_ point: VTSelection.Point?, selection: VTSelection? = nil, setCursor: Bool = true) {
        if point == nil { linkLookup = nil }
        guard point != linkHover else { return }
        let changedShape = (point == nil) != (linkHover == nil)
        linkHover = point
        if selection != linkHoverSelection || point == nil {
            linkHoverSelection = point == nil ? nil : selection
            needsDisplay = true
        }
        if changedShape {
            window?.invalidateCursorRects(for: self)
            if setCursor, window != nil { pointer.set() }
        }
    }

    /// A move reported with the first captured button (none: a plain move, for any-event tracking). Moves without a
    /// captured button wait for a key window, and those with Shift go to a program that gets its clicks.
    private func reportMotion(_ event: NSEvent) {
        guard !closed, session.reportsMouse else { return }
        if capturedButtons.isEmpty {
            guard window?.isKeyWindow == true, NSApp.isActive, reportsMouse(event) else { return }
        }
        report(.motion, capturedButtons.min { $0.rawValue < $1.rawValue }, event)
    }

    /// Leaving the window, releases will not come here: forget the captured buttons so later moves are plain.
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { capturedButtons.removeAll() }
    }

    /// The button of an `otherMouse` event, as `GhosttyInput.mouseButton` numbers them.
    private static func button(_ event: NSEvent) -> VTMouseButton? {
        switch event.buttonNumber {
        case 2: .middle
        case 3: .eight
        case 4: .nine
        case 5: .six
        case 6: .seven
        case 7: .four
        case 8: .five
        case 9: .ten
        case 10: .eleven
        default: nil
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: String(localized: "Copy"), action: #selector(copy(_:)), keyEquivalent: "").target = self
        menu.addItem(withTitle: String(localized: "Paste"), action: #selector(paste(_:)), keyEquivalent: "")
            .target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Select All"), action: #selector(selectAll(_:)), keyEquivalent: "")
            .target = self
        return menu
    }

    // MARK: Keys

    /// As `GhosttySurfaceView.keyDown`: every key without a binding goes through the input method first.
    override func keyDown(with event: NSEvent) {
        guard !closed else { return }
        let key = VTKey(macKeyCode: event.keyCode) ?? .unidentified, mods = VTKeyMods(macFlags: event.modifierFlags.rawValue)
        // With Option as Alt the key's text is that without Option. The event itself where nothing changes: some input methods need it.
        var typed = event
        if optionAsAlt(mods).isAlt(mods) {
            let flags = event.modifierFlags.subtracting(.option)
            typed = NSEvent.keyEvent(with: event.type, location: event.locationInWindow, modifierFlags: flags, timestamp: event.timestamp,
                                     windowNumber: event.windowNumber, context: nil, characters: event.characters(byApplyingModifiers: flags) ?? "",
                                     charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "", isARepeat: event.isARepeat,
                                     keyCode: event.keyCode) ?? event
        }
        // Not while the input method composes.
        if !hasMarkedText(), performBinding(of: event, typed: typed) { return heldKeys.take(key) }
        noteKeyInput(isReturn: (event.keyCode == 0x24 || event.keyCode == 0x4C) && !hasMarkedText()
            && mods.isDisjoint(with: [.command, .ctrl, .alt]))

        let wasComposing = hasMarkedText(), inputSource = wasComposing ? nil : GhosttyInput.keyboardLayoutID
        keyTexts = []
        interpretKeyEvents([typed])
        let texts = keyTexts ?? []
        keyTexts = nil
        // The key switched the input source (英数, かな).
        if !wasComposing, inputSource != GhosttyInput.keyboardLayoutID { return heldKeys.take(key) }

        let composing = wasComposing || hasMarkedText()
        // The input method has the key, unless it goes on below.
        if composing { heldKeys.take(key) }
        if texts.isEmpty {
            // A control character while composing is the input method's.
            if !GhosttyInput.isComposingControlInput(event.characters, composing: composing) {
                send(event, typed: typed, text: typed.ghosttyCharacters, composing: composing)
            }
            return
        }
        for text in texts where !GhosttyInput.isComposingControlInput(text, composing: composing) {
            if wasComposing { sendText(text) } else { send(event, typed: typed, text: text) }
        }
        if wasComposing, key.goesOnAfterCommit(mods) { send(event, typed: typed) }
    }

    /// Does what the user's config or libghostty's defaults have this key for. False: the program is to get it.
    private func performBinding(of event: NSEvent, typed: NSEvent) -> Bool {
        let key = keyEvent(event, typed: typed, text: typed.ghosttyCharacters)
        var isTaken = false, before: [VTKeyEvent] = []
        switch keySequence.press(key, configuration.keybinds) {
        case .waits, .ignored: return true
        // A sequence that came to nothing was typing.
        case .none: before = keySequence.end()
        case .binding(let binding):
            // Each of them, also after one that had nothing to do.
            let performed = binding.actions.map { perform($0) }.contains(true)
            (isTaken, before) = keySequence.end(binding, performed: performed)
        }
        // Now, though such a key may be up again: then the program gets no release of it, as from libghostty.
        for held in before { send(held) }
        return isTaken
    }

    /// False: there was nothing to do.
    private func perform(_ action: VTKeyBinding) -> Bool {
        switch action {
        case .copy:
            guard let text = session.selectionText(), !text.isEmpty else { return false }
            copy(nil)
        case .paste:
            guard owner?.pasteClipboard() == true else { return false }
            noteKeyInput()
        case .changeTextSize(let points): setTextSize(fontPoints + points)
        case .setTextSize(let points): setTextSize(points)
        case .search: owner?.requestSearch(nil)
        case .searchSelection:
            guard let text = session.selectionText(), !text.isEmpty else { return false }
            owner?.requestSearch(text)
        case .navigateSearch(let next): return owner?.navigateRunningSearch(next: next) ?? false
        default:
            let result = session.perform(action)
            if action == .selectAll, result.taken { copySelected() }
            if result.changed { needsDisplay = true }
            if result.sent { noteKeyInput() }
            return result.taken
        }
        return true
    }

    override func keyUp(with event: NSEvent) { send(event, typed: event) }

    override func flagsChanged(with event: NSEvent) {
        guard !hasMarkedText(), let event = VTKeyEvent.modifierKey(macKeyCode: event.keyCode, flags: event.modifierFlags.rawValue)
        else { return }
        send(event)
    }

    /// ⌘ and ⌃ keys come here before the main menu, which gets them first. ⌘ keys nobody claims go to the program, which can ask for
    /// them (Kitty's keyboard protocol), instead of a beep.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags
        // Without a time: made by AppKit (cancel as Escape).
        guard event.type == .keyDown, event.timestamp != 0, !closed, isFocused,
              !flags.isDisjoint(with: [.command, .control]) else { return false }
        if NSApp.mainMenu?.performKeyEquivalent(with: event) == true {
            heldKeys.take(VTKey(macKeyCode: event.keyCode) ?? .unidentified)
            return true
        }
        var key: NSEvent? = event
        if flags.contains(.control), event.charactersIgnoringModifiers == "/", flags.isDisjoint(with: [.shift, .command, .option]) {
            // ⌃/ is ⌃_, which AppKit has no key for and beeps.
            key = NSEvent.keyEvent(with: .keyDown, location: event.locationInWindow, modifierFlags: flags, timestamp: event.timestamp,
                                   windowNumber: event.windowNumber, context: nil, characters: "_", charactersIgnoringModifiers: "_",
                                   isARepeat: event.isARepeat, keyCode: event.keyCode)
        } else if !flags.contains(.command), event.charactersIgnoringModifiers != "\r" {
            // The others come to `keyDown` on their own; ⌃Return would not.
            return false
        }
        guard let key else { return false }
        keyDown(with: key)
        return true
    }

    /// A person typed something for the program.
    private func noteKeyInput(isReturn: Bool = false) {
        (lastKeyDownAt, lastKeyWasReturn) = (Date(), isReturn)
        restartBlinking()
        owner?.viewDidReceiveKeyInput()
    }

    private func optionAsAlt(_ mods: VTKeyMods) -> VTKeyOptions.OptionAsAlt {
        // The layout matters, and is looked up, only for Option.
        mods.contains(.alt) ? configuration.optionAsAlt ?? .standard(layout: GhosttyInput.layoutID) : .no
    }

    /// A key to the program; `typed`: the event its text was made with.
    private func send(_ event: NSEvent, typed: NSEvent, text: String? = nil, composing: Bool = false) {
        send(keyEvent(event, typed: typed, text: text, composing: composing))
    }

    private func keyEvent(_ event: NSEvent, typed: NSEvent, text: String?, composing: Bool = false) -> VTKeyEvent {
        VTKeyEvent(action: event.type == .keyUp ? .release : event.isARepeat ? .repeated : .press,
                   key: VTKey(macKeyCode: event.keyCode) ?? .unidentified, mods: .init(macFlags: event.modifierFlags.rawValue),
                   // Control and Command never make text.
                   consumedMods: .init(macFlags: typed.modifierFlags.subtracting([.control, .command]).rawValue), composing: composing,
                   text: Array((GhosttyInput.keyEventText(text) ?? "").utf8),
                   // Without any modifier, Shift included (`charactersIgnoringModifiers` keeps it: "@" for Shift+2).
                   unshiftedCodepoint: event.characters(byApplyingModifiers: [])?.unicodeScalars.first?.value ?? 0)
    }

    /// Text without a key: what an input method commits, dictation, the character palette.
    private func sendText(_ text: String) { send(VTKeyEvent(text: Array(text.utf8))) }

    private func send(_ event: VTKeyEvent) {
        guard !closed, heldKeys.send(event) else { return }
        session.optionAsAlt = optionAsAlt(event.mods)
        // What a program gets of a key clears the selection and brings the viewport back to the output, unless the user's config says
        // otherwise; a modifier or a release does not.
        guard session.key(event), event.action != .release, !event.key.isModifier else { return }
        if behaviour.hidesPointerWhileTyping { NSCursor.setHiddenUntilMouseMoves(true) }
        if behaviour.typingClearsSelection { clearSelection() }
        if behaviour.typingScrollsDown, session.scrollViewport(.active) { needsDisplay = true }
    }

    /// Prevents a beep: `keyDown` sends what the input method did not turn into text.
    override func doCommand(by selector: Selector) {}

    @objc func paste(_ sender: Any?) {
        noteKeyInput()
        owner?.pasteClipboard()
    }

    /// Terminals have only plain text.
    @objc func pasteAsPlainText(_ sender: Any?) { paste(sender) }

    // MARK: Text size

    // View › Bigger, Smaller, Actual Size: of this pane only (Settings has that of all).
    @objc func cmdsTextBigger(_ sender: Any?) { setTextSize(fontPoints + 1) }
    @objc func cmdsTextSmaller(_ sender: Any?) { setTextSize(fontPoints - 1) }
    @objc func cmdsTextActualSize(_ sender: Any?) { setTextSize(nil) }

    private func setTextSize(_ points: Double?) {
        let points = points.map { min(max($0, 1), 255) }
        guard !closed, points != ownPoints else { return }
        ownPoints = points
        updateFont()
    }

    // MARK: Drops

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { closed ? [] : .copy }

    /// Files (their paths, quoted) and text are pasted.
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard !closed, let text = TerminalPasteboard.text(sender.draggingPasteboard) else { return false }
        owner?.pasteText(text)
        return true
    }

    /// The selection's text to the clipboard (libghostty's `copy_to_clipboard`, plain text).
    @objc func copy(_ sender: Any?) {
        copySelection()
        if behaviour.copyClearsSelection { clearSelection() }
    }

    private func copySelection() {
        guard !closed, let text = session.selectionText(), !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc override func selectAll(_ sender: Any?) {
        guard !closed else { return }
        session.selectAll()
        copySelected()
        needsDisplay = true
    }

    // MARK: NSTextInputClient

    func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        unmarkText()
        guard !closed, !text.isEmpty else { return }
        lastKeyDownAt = Date()
        if keyTexts == nil { sendText(text) } else { keyTexts?.append(text) }
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        markedText = NSMutableAttributedString(attributedString: (string as? NSAttributedString)
            ?? NSAttributedString(string: string as? String ?? ""))
        markedSelection = selectedRange
        // As libghostty's `preeditCallback` does.
        if behaviour.typingClearsSelection { clearSelection() }
        needsDisplay = true
    }

    func unmarkText() {
        guard hasMarkedText() else { return }
        markedText = NSMutableAttributedString()
        markedSelection = NSRange(location: 0, length: 0)
        needsDisplay = true
    }

    func hasMarkedText() -> Bool { markedText.length > 0 }
    func markedRange() -> NSRange {
        hasMarkedText() ? NSRange(location: 0, length: markedText.length) : NSRange(location: NSNotFound, length: 0)
    }
    func selectedRange() -> NSRange { hasMarkedText() ? markedSelection : NSRange(location: 0, length: 0) }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        guard hasMarkedText(), let bounded = Range(range, in: markedText.string).map({ NSRange($0, in: markedText.string) })
        else { return nil }
        actualRange?.pointee = bounded
        return markedText.attributedSubstring(from: bounded)
    }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }

    /// Where the input method's candidate window goes: under the cursor's cell, in screen coordinates.
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let rect = session.viewportCursorPosition.flatMap { cellRect(row: $0.row, column: $0.col, width: 1) } ?? .zero
        guard let window else { return rect }
        return window.convertToScreen(convert(rect, to: nil))
    }

    // MARK: Confirmation

    /// Whether a question could be shown now.
    var canAsk: Bool { confirmation == nil && !closed && windowForQuestions != nil }

    /// A sheet asking a person to allow something a program asked for, Cancel the default button (Return denies:
    /// a key meant for the terminal must not allow it). One at a time: a second request while one is up is denied,
    /// as is one without a window. Closing the pane denies it.
    func presentConfirmation(message: String, detail: String, completion: @escaping @MainActor (Bool) -> Void) {
        guard canAsk, let window = windowForQuestions else {
            completion(false)
            return
        }
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        let cancel = alert.addButton(withTitle: String(localized: "Cancel"))
        let allow = alert.addButton(withTitle: String(localized: "Allow"))
        cancel.keyEquivalent = "\r"
        allow.keyEquivalent = ""
        confirmation = alert
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                self?.confirmation = nil
                completion(response == .alertSecondButtonReturn)
            }
        }
    }

    private func dismissConfirmation() {
        guard let alert = confirmation else { return }
        window?.endSheet(alert.window, returnCode: .alertFirstButtonReturn)
    }
}

extension VTTerminalView: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)): !closed && !(session.selectionText() ?? "").isEmpty
        case #selector(paste(_:)), #selector(pasteAsPlainText(_:)): !closed && (session.reportsPastes || PasteboardOffer.hasFiles(.forPaste) || PasteboardOffer.hasText(.forPaste))
        case #selector(selectAll(_:)): !closed
        default: true
        }
    }
}

extension VTTerminalView: TextSizeActions {}

private extension VTPointerShape {
    /// As `GhosttySurfaceView.setCursorShape`: the arrow for what macOS has no pointer for.
    var cursor: NSCursor {
        switch self {
        case .text: .iBeam
        case .verticalText: .iBeamCursorForVerticalLayout
        case .pointer: .pointingHand
        case .grab: .openHand
        case .grabbing, .move: .closedHand
        case .crosshair, .cell: .crosshair
        case .notAllowed, .noDrop: .operationNotAllowed
        case .contextMenu: .contextualMenu
        case .copy: .dragCopy
        case .alias: .dragLink
        case .colResize, .ewResize: .resizeLeftRight
        case .rowResize, .nsResize: .resizeUpDown
        case .nResize: .resizeUp
        case .sResize: .resizeDown
        case .eResize: .resizeRight
        case .wResize: .resizeLeft
        default: .arrow
        }
    }
}
