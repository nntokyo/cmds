import AppKit
import CmdsCore

/// The own engine's view for stage 4 step 2: the screen drawn with Core Text cell by cell, keys and input methods
/// to the session. Step 4 replaces the drawing with the Metal renderer, step 5 the keys with the full input view.
/// Step 6: the mouse selects text as libghostty's `Surface.zig` does (`VTSelectionGesture`), or goes to the program
/// while it reports the mouse (Shift selects anyway). The wheel scrolls the viewport through the history, reports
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
                watchModifiers(false)
                setLinkHover(nil)
            }
        }
    }

    private let session: VTSession
    private var font: NSFont
    private var boldFont: NSFont
    private var italicFont: NSFont
    /// The cell in points (libghostty's metrics are in pixels at the window's scale).
    private var cell = CGSize(width: 8, height: 16)
    /// From the cell's top to the text's baseline, in points.
    private var baselineFromTop: CGFloat = 12
    private var scale: CGFloat = 0
    private let padding: CGFloat = 4
    private var markedText = NSMutableAttributedString()
    private var markedSelection = NSRange(location: 0, length: 0)
    /// The key being handled by `keyDown`, for the text the input method commits from it.
    private var currentKey: NSEvent?
    /// Composition was going on when that key came: what it commits is text, not the key.
    private var keyWasComposing = false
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
    /// Modifier changes reach only the focused view: this sees them for every pane under the pointer.
    private var modifierMonitor: Any?
    private var resignKeyObserver: NSObjectProtocol?
    /// The cell and modifiers the link under the pointer was last looked up for (libghostty's `mouse.link_point`).
    private var linkLookup: (point: VTSelection.Point, flags: NSEvent.ModifierFlags)?

    init(session: VTSession) {
        self.session = session
        font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        boldFont = .monospacedSystemFont(ofSize: 13, weight: .bold)
        italicFont = font
        super.init(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        updateFont()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { keyboardRedirect == nil && !closed }

    // MARK: Size

    /// The font of cmds › Settings (a family, as libghostty's `font-family`; or libghostty's default size) and its
    /// cell as `VTFontMetrics` computes it.
    private func updateFont() {
        let settings = AppSettings.shared
        let points = settings.terminalFontSize ?? GhosttyRuntime.shared.defaultFontSize
        let family = settings.terminalFontFamily.flatMap { $0.isEmpty ? nil : $0 } ?? "Menlo"
        scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let manager = NSFontManager.shared
        font = manager.font(withFamily: family, traits: [], weight: 5, size: points)
            ?? NSFont(name: family, size: points) ?? .monospacedSystemFont(ofSize: points, weight: .regular)
        boldFont = manager.convert(font, toHaveTrait: .boldFontMask)
        italicFont = manager.convert(font, toHaveTrait: .italicFontMask)
        let metrics = VTFontMetrics(family: font.familyName ?? family, points: points, scale: scale)
        cell = CGSize(width: CGFloat(metrics.cellWidth) / scale, height: CGFloat(metrics.cellHeight) / scale)
        baselineFromTop = CGFloat(metrics.cellHeight - metrics.cellBaseline) / scale
        resizeGrid()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if let window, window.backingScaleFactor != scale { updateFont() }
    }

    override func layout() {
        super.layout()
        resizeGrid()
    }

    /// Rows and columns that fit the view, to the session and the program (SIGWINCH) when they or the cell's pixel
    /// size change. A view too small for one cell (a pane being laid out or collapsed) changes nothing.
    private func resizeGrid() {
        guard !closed, cell.width > 0, cell.height > 0,
              bounds.width >= cell.width + 2 * padding, bounds.height >= cell.height + 2 * padding else { return }
        let columns = Int((bounds.width - 2 * padding) / cell.width)
        let rows = Int((bounds.height - 2 * padding) / cell.height)
        let size = (rows: rows, columns: columns, width: Int(cell.width * scale), height: Int(cell.height * scale))
        if let sentSize, sentSize == size { return }
        sentSize = size
        session.resize(rows: rows, columns: columns, cellWidth: size.width, cellHeight: size.height)
        needsDisplay = true
    }

    func cellRect(row: Int, column: Int, width: Int) -> NSRect? {
        let grid = session.gridSize
        guard row >= 0, row < grid.rows, column >= 0, column < grid.cols else { return nil }
        // `cellRect` is in the view's coordinates, which are flipped here.
        return NSRect(x: padding + CGFloat(column) * cell.width, y: padding + CGFloat(row) * cell.height,
                      width: cell.width * CGFloat(max(width, 1)), height: cell.height)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        let background = NSColor.textBackgroundColor, foreground = NSColor.textColor
        background.setFill()
        dirtyRect.fill()
        // Rows, selection and search hits from one read of the screen, so they agree.
        let frame = session.visibleFrame()
        let rows = frame.rows
        let selected = Dictionary(frame.selection.map { ($0.row, $0.columns) }) { first, _ in first }
        // The selected hit last, so it stays whole where hits overlap.
        let hits = Dictionary(grouping: frame.hits.sorted { !$0.selected && $1.selected }, by: \.row)
        let highlight = window?.firstResponder === self && window?.isKeyWindow == true && NSApp.isActive
            ? NSColor.selectedTextBackgroundColor : NSColor.unemphasizedSelectedTextBackgroundColor
        // The link under the pointer, underlined (looked up again: the output may have moved under it; gone, the hover
        // ends, so the pointer is no longer a hand over plain text).
        let linkUnderline = linkHover.flatMap { session.linkHighlight(atViewport: $0) }
        if linkHover != nil, linkUnderline == nil {
            DispatchQueue.main.async { [weak self] in self?.setLinkHover(nil, setCursor: false) }
        }
        let hovered = linkUnderline.map { Dictionary($0.rows.map { ($0.row, $0.columns) }) { first, _ in first } } ?? [:]
        for (index, row) in rows.enumerated() {
            let y = padding + CGFloat(index) * cell.height
            guard y < dirtyRect.maxY, y + cell.height > dirtyRect.minY else { continue }
            // Backgrounds of the runs, then the text cell by cell.
            for run in row.runs {
                let colors = colors(run.style, foreground: foreground, background: background)
                if let fill = colors.background {
                    fill.setFill()
                    NSRect(x: padding + CGFloat(run.column) * cell.width, y: y,
                           width: CGFloat(run.length) * cell.width, height: cell.height).fill()
                }
            }
            // Search hits as libghostty draws them by default: their own background, black text.
            let rowHits = hits[index] ?? []
            // Which columns are on a hit and not under the selection (those keep the selection's text colour).
            var onHit: [Bool] = []
            if !rowHits.isEmpty {
                onHit = Array(repeating: false, count: rowHits.map(\.columns.upperBound).max() ?? 0)
                for hit in rowHits {
                    (hit.selected ? Self.searchSelectedBackground : Self.searchBackground).setFill()
                    NSRect(x: padding + CGFloat(hit.columns.lowerBound) * cell.width, y: y,
                           width: CGFloat(hit.columns.count) * cell.width, height: cell.height).fill()
                    for column in hit.columns { onHit[column] = true }
                }
                if let columns = selected[index] {
                    for column in columns where column < onHit.count { onHit[column] = false }
                }
            }
            // The selection over the backgrounds, under the text.
            if let columns = selected[index] {
                highlight.setFill()
                NSRect(x: padding + CGFloat(columns.lowerBound) * cell.width, y: y,
                       width: CGFloat(columns.count) * cell.width, height: cell.height).fill(using: .sourceOver)
            }
            var column = 0, runIndex = 0
            for character in row.text {
                let width = TerminalCells.width(of: character)
                while runIndex < row.runs.count, row.runs[runIndex].end <= column { runIndex += 1 }
                var style = runIndex < row.runs.count && row.runs[runIndex].column <= column
                    ? row.runs[runIndex].style : .plain
                if hovered[index]?.contains(column) == true { style.attributes.insert(.underline) }
                let lined = !style.attributes.isDisjoint(with: [.underline, .strikethrough])
                if character != " " || lined {
                    let hitColor = column < onHit.count && onHit[column]
                    draw(String(character), style: style, at: column, y: y,
                         color: hitColor ? Self.searchForeground
                             : colors(style, foreground: foreground, background: background).foreground)
                }
                column += width
            }
        }
        drawCursor(foreground, at: frame.cursor)
    }

    /// libghostty's defaults for `search-background`, `search-selected-background` and their foregrounds.
    private static let searchBackground = NSColor(srgbRed: 0xFF / 255, green: 0xE0 / 255, blue: 0x82 / 255, alpha: 1)
    private static let searchSelectedBackground = NSColor(srgbRed: 0xF2 / 255, green: 0xA5 / 255, blue: 0x7E / 255,
                                                          alpha: 1)
    private static let searchForeground = NSColor.black

    /// Text on the row's baseline (whatever font Core Text falls back to for it).
    private func draw(_ text: String, style: TerminalStyle, at column: Int, y: CGFloat, color: NSColor) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: style.attributes.contains(.bold) ? boldFont : style.attributes.contains(.italic) ? italicFont : font,
            .foregroundColor: color,
            .underlineStyle: style.attributes.contains(.underline) ? NSUnderlineStyle.single.rawValue : 0,
            .strikethroughStyle: style.attributes.contains(.strikethrough) ? NSUnderlineStyle.single.rawValue : 0,
        ]
        // Without `.usesLineFragmentOrigin` the rectangle's origin is the baseline.
        NSAttributedString(string: text, attributes: attributes).draw(
            with: NSRect(x: padding + CGFloat(column) * cell.width, y: y + baselineFromTop, width: 0, height: 0),
            options: [])
    }

    private func colors(_ style: TerminalStyle, foreground: NSColor, background: NSColor)
        -> (foreground: NSColor, background: NSColor?) {
        style.colors(foreground: foreground, background: background,
                     color: { Self.color($0) }, faint: { $0.withAlphaComponent(TerminalStyle.faintOpacity) })
    }

    private static func color(_ color: TerminalColor) -> NSColor {
        let rgb = TerminalPalette.rgb(color)
        return NSColor(srgbRed: CGFloat(rgb.r) / 255, green: CGFloat(rgb.g) / 255, blue: CGFloat(rgb.b) / 255, alpha: 1)
    }

    /// The cursor blended over its cell (outlined while the view is not focused), and the input method's marked
    /// text at the cursor, underlined.
    private func drawCursor(_ color: NSColor, at cursor: (row: Int, col: Int)?) {
        // Not drawn while the viewport is scrolled back past it; taken with the rows, so it sits on them.
        guard let cursor,
              let rect = cellRect(row: cursor.row, column: cursor.col, width: 1) else { return }
        if hasMarkedText() {
            let text = markedText.string
            let width = CGFloat(max(TerminalCells.width(of: text), 1)) * cell.width
            NSColor.textBackgroundColor.setFill()
            NSRect(x: rect.minX, y: rect.minY, width: width, height: rect.height).fill()
            draw(text, style: TerminalStyle(attributes: .underline), at: cursor.col, y: rect.minY, color: color)
            return
        }
        color.withAlphaComponent(0.5).setFill()
        if window?.firstResponder === self {
            rect.fill(using: .sourceOver)
        } else {
            rect.frame(withWidth: 1, using: .sourceOver)
        }
    }

    // MARK: Focus

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted, !closed {
            session.focus(true)
            owner?.viewDidBecomeFocused()
            needsDisplay = true
        }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned, !closed {
            session.focus(false)
            needsDisplay = true
        }
        return resigned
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
        let column = Int(((point.x - padding) / cell.width).rounded(.down))
        let row = Int(((point.y - padding) / cell.height).rounded(.down))
        return VTSelection.Point(row: min(max(row, 0), max(grid.rows - 1, 0)),
                                 column: min(max(column, 0), max(grid.cols - 1, 0)))
    }

    /// Whether the event goes to the program: it reports the mouse and Shift is not held (`mouse-shift-capture`
    /// is libghostty's default `false`: Shift always selects).
    private func reportsMouse(_ event: NSEvent) -> Bool {
        !closed && !event.modifierFlags.contains(.shift) && session.reportsMouse
    }

    private func report(_ action: VTMouseEvent.Action, _ button: VTMouseButton?, _ event: NSEvent) {
        let pixel = pixelPoint(event), grid = session.gridSize
        let cellWidth = UInt32(max(cell.width * scale, 1)), cellHeight = UInt32(max(cell.height * scale, 1))
        var geometry = VTMouseGeometry(width: UInt32(max(bounds.width * scale, 0)),
                                       height: UInt32(max(bounds.height * scale, 0)),
                                       cellWidth: cellWidth, cellHeight: cellHeight)
        let pad = UInt32(padding * scale)
        geometry.paddingLeft = pad
        geometry.paddingTop = pad
        // The rest of the view past the grid, so the encoder's grid is the session's.
        let gridWidth = UInt32(grid.cols) * cellWidth, gridHeight = UInt32(grid.rows) * cellHeight
        geometry.paddingRight = geometry.width > pad + gridWidth ? geometry.width - pad - gridWidth : 0
        geometry.paddingBottom = geometry.height > pad + gridHeight ? geometry.height - pad - gridHeight : 0
        let mouseEvent = VTMouseEvent(action: action, button: button, mods: Self.mods(event.modifierFlags),
                                      x: Float(pixel.x), y: Float(pixel.y))
        session.mouse(mouseEvent, geometry: geometry, anyButtonPressed: !capturedButtons.isEmpty)
    }

    private func selectionChanged(_ changed: Bool) {
        if changed { needsDisplay = true }
    }

    /// The selection gave way to the program (it reports the mouse) or to typing (`selection-clear-on-typing`).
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
        let time = event.timestamp, interval = NSEvent.doubleClickInterval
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
                                    paddingLeft: Int(padding * scale), screenHeight: Int(bounds.height * scale))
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
        // ⌘-click on a link (Surface.zig: on the release, when the click did not drag).
        // A single click only: the second release of a double click would open it again.
        if inside, linkModifiers(event), !gesture.dragged, gesture.clickCount == 1,
           let link = session.link(atViewport: viewportPoint(event)) {
            open(link)
        }
    }

    // MARK: Links

    /// The modifiers that make a click a link click: exactly ⌘ (`ctrlOrSuper`), Shift left out while the program
    /// reports the mouse (`mouseModsWithCapture`: Shift is what takes the mouse back from it).
    private func linkModifiers(_ event: NSEvent) -> Bool { linkModifiers(event.modifierFlags) }

    private func linkModifiers(_ flags: NSEvent.ModifierFlags) -> Bool {
        var mods = Self.mods(flags).intersection([.shift, .ctrl, .alt, .command])
        if session.reportsMouse { mods.remove(.shift) }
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
        selectForContextMenu(event)
        // The menu takes the events from here on: no ⌘ release or move will reach this view to end the hover.
        setLinkHover(nil, setCursor: false)
        super.rightMouseDown(with: event)
    }

    /// `right-click-action = context-menu`: the link under the pointer when the link modifiers are held, else the
    /// word, unless the click is in the selection.
    func selectForContextMenu(_ event: NSEvent) {
        let point = viewportPoint(event)
        if linkModifiers(event), let changed = session.selectLinkUnlessSelected(viewport: point) {
            selectionChanged(changed)
        } else {
            selectionChanged(session.selectWordUnlessSelected(viewport: point))
        }
    }

    override func rightMouseUp(with event: NSEvent) {
        if capturedButtons.remove(.right) != nil {
            if !closed { report(.release, .right, event) }
            return
        }
        super.rightMouseUp(with: event)
    }

    override func otherMouseDown(with event: NSEvent) {
        guard let button = Self.button(event), reportsMouse(event) else { return super.otherMouseDown(with: event) }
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

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        watchModifiers(window != nil && !closed)
    }

    /// ⌘ pressed or let go over a link shows or hides its underline without a move, in whichever pane the pointer is
    /// (a local monitor: `flagsChanged` goes to the focused view only); leaving the key window hides it.
    private func watchModifiers(_ on: Bool) {
        if let modifierMonitor { NSEvent.removeMonitor(modifierMonitor) }
        if let resignKeyObserver { NotificationCenter.default.removeObserver(resignKeyObserver) }
        modifierMonitor = nil
        resignKeyObserver = nil
        guard on, let window else { return }
        modifierMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            if let self, let window = self.window, event.window === window, !self.closed {
                self.refreshLinkHover(at: self.convert(window.mouseLocationOutsideOfEventStream, from: nil),
                                      flags: event.modifierFlags)
            }
            return event
        }
        resignKeyObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification,
                                                                   object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setLinkHover(nil, setCursor: false) }
        }
    }

    /// Tests only: the cursor the view's cursor rect shows.
    var debugCursor: String { linkHover == nil ? "ibeam" : "hand" }
    /// Tests only: modifiers pressed or let go with the pointer at `location` (the real path reads the pointer).
    func debugFlagsChanged(_ flags: NSEvent.ModifierFlags, at location: NSPoint) {
        refreshLinkHover(at: location, flags: flags)
    }
    /// Tests only: the selected text.
    var debugSelection: String { session.selectionText() ?? "" }

    override func resetCursorRects() {
        // libghostty's default pointer is the text one (`mouse_shape = .text`), a hand over a link.
        addCursorRect(visibleRect, cursor: linkHover == nil ? .iBeam : .pointingHand)
    }

    /// libghostty's `mouseRefreshLinks`: links are looked for with the link modifiers held, when the program does not
    /// report the mouse or Shift takes it back, and not during a drag (a drag cancels a click on a link). Only where
    /// this view is what the pointer is over (not under a banner or another view).
    private func refreshLinkHover(at location: NSPoint, flags: NSEvent.ModifierFlags) {
        guard !closed, isPointerTarget(location), linkModifiers(flags),
              !session.reportsMouse || flags.contains(.shift), capturedButtons.isEmpty,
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
            if setCursor, window != nil { (point == nil ? NSCursor.iBeam : NSCursor.pointingHand).set() }
        }
    }

    /// A move reported with the first captured button (none: a plain move, for any-event tracking). Moves without a
    /// captured button wait for a key window, and Shift held over them leaves them unreported (it selects).
    private func reportMotion(_ event: NSEvent) {
        guard !closed, session.reportsMouse else { return }
        if capturedButtons.isEmpty {
            guard window?.isKeyWindow == true, NSApp.isActive, !event.modifierFlags.contains(.shift) else { return }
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

    override func keyDown(with event: NSEvent) {
        guard !closed else { return }
        // Viewport keys (⌘Home/End/Page Up/Page Down, ⌘↑/↓, ⌘J) move the view and are not sent, as libghostty's
        // default bindings; not while the input method composes.
        if !hasMarkedText(), let binding = VTScrollKey.binding(key: VTKey(macKeyCode: event.keyCode) ?? .unidentified,
                                                                mods: Self.mods(event.modifierFlags),
                                                                character: event.characters?.unicodeScalars.first?.value ?? 0) {
            let result = session.perform(binding)
            if result.moved { needsDisplay = true }
            if result.taken { return }
        }
        lastKeyDownAt = Date()
        lastKeyWasReturn = (event.keyCode == 0x24 || event.keyCode == 0x4C) && !hasMarkedText()
        owner?.viewDidReceiveKeyInput()
        // Control combinations and keys without text (arrows, function keys) are encoded from the key; the rest,
        // dead keys (no characters yet) included, goes through the input method, which commits text with
        // `insertText`.
        let scalar = event.characters?.unicodeScalars.first?.value
        let special = scalar.map { $0 < 0x20 || $0 == 0x7F || (0xF700...0xF8FF).contains($0) } ?? false
        if !hasMarkedText(), event.modifierFlags.contains(.control) || special {
            sent(session.key(keyEvent(event, text: [])))
            return
        }
        currentKey = event
        keyWasComposing = hasMarkedText()
        interpretKeyEvents([event])
        currentKey = nil
        keyWasComposing = false
    }

    private func keyEvent(_ event: NSEvent, text: [UInt8]) -> VTKeyEvent {
        let mods = Self.mods(event.modifierFlags)
        let unshifted = Self.unshifted(event)
        return VTKeyEvent(action: event.isARepeat ? .repeated : .press,
                          key: VTKey(macKeyCode: event.keyCode) ?? .unidentified, mods: mods,
                          consumedMods: text.isEmpty ? [] : mods.intersection([.shift, .alt]), text: text,
                          unshiftedCodepoint: unshifted)
    }

    /// The key's character without any modifier, Shift included (`charactersIgnoringModifiers` keeps Shift: "@" for
    /// Shift+2).
    private static func unshifted(_ event: NSEvent) -> UInt32 {
        event.characters(byApplyingModifiers: [])?.unicodeScalars.first?.value ?? 0
    }

    private static func mods(_ flags: NSEvent.ModifierFlags) -> VTKeyMods {
        var mods: VTKeyMods = []
        if flags.contains(.shift) { mods.insert(.shift) }
        if flags.contains(.control) { mods.insert(.ctrl) }
        if flags.contains(.option) { mods.insert(.alt) }
        if flags.contains(.command) { mods.insert(.command) }
        if flags.contains(.capsLock) { mods.insert(.capsLock) }
        return mods
    }

    /// A key that sent something to the program clears the selection (`selection-clear-on-typing`, on by default)
    /// and brings the viewport back to the output (`scroll-to-bottom = keystroke`, the default).
    private func sent(_ sent: Bool) {
        guard sent else { return }
        clearSelection()
        if session.scrollViewport(.active) { needsDisplay = true }
    }

    override func doCommand(by selector: Selector) {
        // Keys the input method did not turn into text: as keys, except what it consumed (`noop:` while composing)
        // and Command shortcuts no menu took.
        guard let event = currentKey, !closed, !keyWasComposing, selector != Selector(("noop:")),
              !event.modifierFlags.contains(.command) else { return }
        sent(session.key(keyEvent(event, text: [])))
    }

    @objc func paste(_ sender: Any?) {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        lastKeyDownAt = Date()
        lastKeyWasReturn = false
        owner?.viewDidReceiveKeyInput()
        owner?.pasteText(text)
    }

    /// The selection's text to the clipboard (libghostty's `copy_to_clipboard`, plain text); the selection stays.
    @objc func copy(_ sender: Any?) {
        guard !closed, let text = session.selectionText(), !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc override func selectAll(_ sender: Any?) {
        guard !closed else { return }
        session.selectAll()
        needsDisplay = true
    }

    // MARK: NSTextInputClient

    func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        let wasComposing = hasMarkedText() || keyWasComposing
        unmarkText()
        guard !closed, !text.isEmpty else { return }
        lastKeyDownAt = Date()
        if let event = currentKey, !wasComposing, text.unicodeScalars.count == 1 {
            // A key's own character: encoded with the key (kitty keyboard protocol, Option as Alt).
            sent(session.key(keyEvent(event, text: Array(text.utf8))))
        } else {
            // An input method's commit (whatever key committed it) or text from elsewhere: as text.
            sent(session.send(Array(text.utf8)))
        }
        needsDisplay = true
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        markedText = NSMutableAttributedString(attributedString: (string as? NSAttributedString)
            ?? NSAttributedString(string: string as? String ?? ""))
        markedSelection = selectedRange
        // Composing clears the selection, as libghostty's `preeditCallback` does.
        clearSelection()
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

    /// A sheet asking a person to allow something a program asked for, Cancel the default button (Return denies:
    /// a key meant for the terminal must not allow it). One at a time: a second request while one is up is denied,
    /// as is one without a window. Closing the pane denies it.
    func presentConfirmation(message: String, detail: String, completion: @escaping @MainActor (Bool) -> Void) {
        guard confirmation == nil, !closed, let window else {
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
        case #selector(paste(_:)): !closed && NSPasteboard.general.string(forType: .string) != nil
        case #selector(selectAll(_:)): !closed
        default: true
        }
    }
}
