import Foundation

/// Selecting with the mouse (#1047 stage 4 item 6), libghostty's `terminal/SelectionGesture.zig`: a press counts
/// single, double and triple clicks (cell, word and line selection), a drag moves the selection's end by the
/// behavior of its press, a release ends the drag but keeps the count for the next click.
///
/// The view feeds it events through `VTSession.selectionPress` and the like, which apply the selection under the
/// session's lock. The press's cell is kept in absolute rows (`VTScreen.removedRows`), as libghostty tracks its pin,
/// so a drag goes on from the same text while output scrolls it; a press on the other screen (primary or alternate)
/// is no anchor for a drag. A drag at or past the view's top or bottom edge sets `autoscroll`, and the view then calls
/// `VTSession.selectionAutoscrollTick` on a timer while it lasts (`left_drag_autoscroll`, `autoscrollTick`). Not
/// ported: deep press (Force Touch).
public struct VTSelectionGesture: Sendable {
    /// What a click and the drag after it select (`Behavior`; output selection is not ported).
    public enum Behavior: Sendable { case cell, word, line }

    /// What `drag` needs from the view, in pixels (`Drag.Geometry`).
    public struct Geometry: Sendable, Equatable {
        public var columns: Int
        public var cellWidth: Int
        public var paddingLeft: Int
        /// The view's height in pixels (`screen_height`), for autoscroll; 0: no autoscroll.
        public var screenHeight: Int
        public init(columns: Int, cellWidth: Int, paddingLeft: Int, screenHeight: Int = 0) {
            self.columns = columns
            self.cellWidth = cellWidth
            self.paddingLeft = paddingLeft
            self.screenHeight = screenHeight
        }
    }

    /// Which way a drag past an edge scrolls the viewport (`Autoscroll`).
    public enum Autoscroll: Sendable, Equatable { case none, up, down }

    /// A drag within this many pixels of the top or bottom edge (or past it) scrolls (`autoscroll_buffer`).
    static let autoscrollBuffer = 1.0
    /// How often the view calls `selectionAutoscrollTick` while `autoscroll` is set (libghostty's
    /// `selection_scroll_ms`).
    public static let autoscrollInterval: TimeInterval = 0.015

    /// Clicks in the current sequence (0: none; at most 3).
    public private(set) var clickCount = 0
    /// When the last press of the sequence was (seconds on a monotonic clock, as `NSEvent.timestamp`); nil: unknown,
    /// so the next press starts over.
    public private(set) var clickTime: TimeInterval?
    public private(set) var behavior = Behavior.cell
    /// The gesture has left the cell it was pressed on (or crossed the threshold within it).
    public private(set) var dragged = false
    /// The last drag was at or past an edge: the viewport scrolls that way on each tick until a drag moves away, the
    /// button goes up or the gesture resets.
    public private(set) var autoscroll = Autoscroll.none
    /// The pressed cell in absolute rows, and the screen it is on.
    private var anchor: VTSelection.Point?
    private var anchorOnAlternate = false
    /// Where the press was, in pixels from the view's top left.
    private var clickX = 0.0, clickY = 0.0

    public init() {}

    /// Forgets the click sequence (mouse reporting took the mouse, the view closed): the next press is a first click.
    public mutating func reset() {
        clickCount = 0
        clickTime = nil
        behavior = .cell
        dragged = false
        anchor = nil
        autoscroll = .none
    }

    /// Whether a Shift-click now extends the selection rather than counting as a click: the last press is longer
    /// than `repeatInterval` ago (Surface.zig's `extend_selection`; the caller checks there is a selection).
    public func extends(at time: TimeInterval, repeatInterval: TimeInterval) -> Bool {
        guard clickCount > 0, let clickTime else { return false }
        return time - clickTime > repeatInterval
    }

    // MARK: Events

    /// A press of the left button at `point` (a screen row and column; `x`, `y` in pixels): a repeat when it is within
    /// `repeatInterval` of the last one, `maxDistance` pixels of the first one and on the same screen. Returns the
    /// selection of the press: none for a single click (the caller clears the selection), the word or the line.
    mutating func press(_ screen: VTScreen, at point: VTSelection.Point, time: TimeInterval?, x: Double, y: Double,
                        maxDistance: Double, repeatInterval: TimeInterval,
                        boundaries: Set<Unicode.Scalar>) -> VTSelection? {
        if clickCount > 0, let time, let last = clickTime, time >= last, time - last <= repeatInterval,
           ((x - clickX) * (x - clickX) + (y - clickY) * (y - clickY)).squareRoot() <= maxDistance,
           anchor != nil, anchorOnAlternate == screen.onAlternateScreen {
            clickTime = time
            dragged = false
            clickCount = min(clickCount + 1, 3)
        } else {
            anchor = VTSelection.Point(row: screen.removedRows + point.row, column: point.column)
            anchorOnAlternate = screen.onAlternateScreen
            clickCount = 1
            clickX = x
            clickY = y
            clickTime = time
            dragged = false
        }
        behavior = [Behavior.cell, .word, .line][clickCount - 1]
        // Of the cell pressed now (`pressSelection` reads the press's pin, not the first one's).
        switch behavior {
        case .cell: return nil
        case .word: return screen.selectWord(at: point, boundaries: boundaries)
        case .line: return screen.selectLine(at: point)
        }
    }

    /// A move with the left button held at `point` (`x` in pixels; `rectangle` with Option): nil when nothing
    /// changes (no press, or it was on the other screen), else the selection to set (an inner nil clears it: the
    /// drag has not crossed a cell's threshold).
    mutating func drag(_ screen: VTScreen, at point: VTSelection.Point, x: Double, y: Double? = nil, rectangle: Bool,
                       geometry: Geometry, boundaries: Set<Unicode.Scalar>) -> VTSelection?? {
        guard clickCount > 0, let click = anchorPoint(screen) else { return nil }
        if point != click { dragged = true }
        // Above the top scrolls up, below the bottom down (`y` in pixels from the view's top).
        if let y, geometry.screenHeight > 0 {
            autoscroll = y <= Self.autoscrollBuffer ? .up
                : y > Double(geometry.screenHeight) - Self.autoscrollBuffer ? .down : .none
        } else {
            autoscroll = .none
        }
        let selection: VTSelection?
        switch behavior {
        case .cell:
            selection = Self.dragSelection(click: click, drag: point, clickX: Self.pixel(clickX), dragX: Self.pixel(x),
                                           rectangle: rectangle, geometry: geometry, screen: screen)
            if selection != nil { dragged = true }
        case .word:
            selection = Self.dragSelectionWord(screen, click: click, drag: point, boundaries: boundaries)
        case .line:
            selection = Self.dragSelectionLine(screen, click: click, drag: point)
        }
        return .some(selection)
    }

    /// The left button went up at `point` (nil: off the grid): keeps the count for the next click.
    mutating func release(_ screen: VTScreen, at point: VTSelection.Point?) {
        guard clickCount > 0 else { return }
        autoscroll = .none
        if let point, let click = anchorPoint(screen) {
            if point != click { dragged = true }
        } else {
            dragged = true
        }
    }

    /// Whether the press is still an anchor on `screen` (`validatedLeftClickPin`).
    func hasAnchor(on screen: VTScreen) -> Bool { anchorPoint(screen) != nil }

    /// The pressed cell as a screen point; nil without a press or when it was on the other screen. A row gone from
    /// the top reads as the top left cell, as the selection's points do.
    private func anchorPoint(_ screen: VTScreen) -> VTSelection.Point? {
        guard let anchor, anchorOnAlternate == screen.onAlternateScreen, screen.screenRowCount > 0 else { return nil }
        let row = anchor.row - screen.removedRows
        guard row >= 0 else { return VTSelection.Point(row: 0, column: 0) }
        return VTSelection.Point(row: min(row, screen.screenRowCount - 1),
                                 column: min(anchor.column, max(screen.columns - 1, 0)))
    }

    /// `pixelFromFloat`: negative and NaN to 0.
    private static func pixel(_ value: Double) -> Int {
        guard !value.isNaN, value > 0 else { return 0 }
        return value >= Double(UInt32.max) ? Int(UInt32.max) : Int(value) // pixelFromFloat: a u32
    }

    // MARK: Drag selections

    /// `dragSelection`: a cell is in the selection when the drag crosses 60% of its width from the side it started
    /// on; a rectangle compares columns only. Nil when no cell is crossed.
    static func dragSelection(click: VTSelection.Point, drag: VTSelection.Point, clickX: Int, dragX: Int,
                              rectangle: Bool, geometry: Geometry, screen: VTScreen) -> VTSelection? {
        guard geometry.columns > 0, geometry.cellWidth > 0, screen.columns > 0 else { return nil }
        let threshold = Int((Double(geometry.cellWidth) * 0.6).rounded())
        let maxX = geometry.columns * geometry.cellWidth - 1
        let dragFraction = min(maxX, max(dragX - geometry.paddingLeft, 0)) % geometry.cellWidth
        let clickFraction = min(maxX, max(clickX - geometry.paddingLeft, 0)) % geometry.cellWidth
        let samePoint = drag == click

        let endBeforeStart: Bool
        if samePoint {
            endBeforeStart = dragFraction < clickFraction
        } else if rectangle {
            endBeforeStart = drag.column == click.column ? dragFraction < clickFraction : drag.column < click.column
        } else {
            endBeforeStart = drag < click
        }
        let includeClick = endBeforeStart ? clickFraction >= threshold : clickFraction < threshold
        let includeDrag = endBeforeStart ? dragFraction < threshold : dragFraction >= threshold

        let columns = screen.columns, rows = screen.screenRowCount
        func leftClamp(_ p: VTSelection.Point) -> VTSelection.Point {
            VTSelection.Point(row: p.row, column: max(p.column - 1, 0))
        }
        func rightClamp(_ p: VTSelection.Point) -> VTSelection.Point {
            VTSelection.Point(row: p.row, column: min(p.column + 1, columns - 1))
        }
        func leftWrap(_ p: VTSelection.Point) -> VTSelection.Point {
            if p.column > 0 { return VTSelection.Point(row: p.row, column: p.column - 1) }
            return p.row > 0 ? VTSelection.Point(row: p.row - 1, column: columns - 1) : p
        }
        func rightWrap(_ p: VTSelection.Point) -> VTSelection.Point {
            if p.column + 1 < columns { return VTSelection.Point(row: p.row, column: p.column + 1) }
            return p.row + 1 < rows ? VTSelection.Point(row: p.row + 1, column: 0) : p
        }

        let start = includeClick ? click
            : endBeforeStart ? (rectangle ? leftClamp(click) : leftWrap(click))
            : (rectangle ? rightClamp(click) : rightWrap(click))
        let end = includeDrag ? drag
            : endBeforeStart ? (rectangle ? rightClamp(drag) : rightWrap(drag))
            : (rectangle ? leftClamp(drag) : leftWrap(drag))

        if (!includeClick && samePoint)
            || (!includeClick && rectangle && click.column == drag.column)
            || (!includeClick && end == click)
            || (!includeClick && rectangle && end.column == click.column)
            || (!includeDrag && start == drag)
            || (!includeDrag && rectangle && start.column == drag.column) {
            return nil
        }
        return VTSelection(start: start, end: end, rectangle: rectangle)
    }

    /// `dragSelectionWord`: from the word nearest the press to the word nearest the pointer.
    static func dragSelectionWord(_ screen: VTScreen, click: VTSelection.Point, drag: VTSelection.Point,
                                  boundaries: Set<Unicode.Scalar>) -> VTSelection? {
        guard let wordStart = screen.selectWordBetween(click, drag, boundaries: boundaries),
              let wordCurrent = screen.selectWordBetween(drag, click, boundaries: boundaries) else { return nil }
        return drag < click
            ? VTSelection(start: wordCurrent.start, end: wordStart.end)
            : VTSelection(start: wordStart.start, end: wordCurrent.end)
    }

    /// `dragSelectionLine`: from the line of the press (a blank one whole) to the line under the pointer.
    static func dragSelectionLine(_ screen: VTScreen, click: VTSelection.Point,
                                  drag: VTSelection.Point) -> VTSelection? {
        guard let line = screen.selectLine(at: drag),
              var selection = screen.selectLine(at: click) ?? screen.selectLine(at: click, whitespace: nil)
        else { return nil }
        if drag < click { selection.start = line.start } else { selection.end = line.end }
        return selection
    }
}

#if os(macOS)
// macOS only, like VTPTY.

/// The mouse gestures applied under the session's lock, so the word or line under the pointer is read and selected
/// before output can move it. Points here are cells of the viewport (`viewport`: row 0 is its top row, wherever it is
/// scrolled); each returns whether the selection changed.
extension VTSession {
    /// A press of the left button (`VTSelectionGesture.press`): selects the word or line of a double or triple
    /// click, clears the selection on a single click.
    @discardableResult
    public func selectionPress(_ gesture: inout VTSelectionGesture, viewport: VTSelection.Point,
                               time: TimeInterval?, x: Double, y: Double, maxDistance: Double,
                               repeatInterval: TimeInterval,
                               boundaries: Set<Unicode.Scalar> = VTSelection.defaultWordBoundaries) -> Bool {
        updateTerminal { terminal in
            let old = terminal.screen.selection
            let point = Self.screenPoint(viewport, terminal.screen)
            let selection = gesture.press(terminal.screen, at: point, time: time, x: x, y: y,
                                          maxDistance: maxDistance, repeatInterval: repeatInterval,
                                          boundaries: boundaries)
            if let selection {
                terminal.screen.selection = selection
            } else if gesture.clickCount == 1 {
                terminal.screen.selection = nil
            }
            return terminal.screen.selection != old
        }
    }

    /// A move with the left button held (`VTSelectionGesture.drag`), also a Shift-click that extends the selection.
    @discardableResult
    public func selectionDrag(_ gesture: inout VTSelectionGesture, viewport: VTSelection.Point, x: Double,
                              y: Double? = nil, rectangle: Bool, geometry: VTSelectionGesture.Geometry,
                              boundaries: Set<Unicode.Scalar> = VTSelection.defaultWordBoundaries) -> Bool {
        updateTerminal { terminal in
            let point = Self.screenPoint(viewport, terminal.screen)
            guard case .some(let selection) = gesture.drag(terminal.screen, at: point, x: x, y: y,
                                                           rectangle: rectangle, geometry: geometry,
                                                           boundaries: boundaries)
            else { return false }
            let old = terminal.screen.selection
            terminal.screen.selection = selection
            return terminal.screen.selection != old
        }
    }

    /// An autoscroll tick (`SelectionGesture.autoscrollTick`): while the gesture's `autoscroll` is set, the viewport
    /// moves a row that way and the selection is dragged to the pointer's cell again (`viewport`, `x`, `y` where the
    /// pointer is now). A press whose screen is gone (the other screen is shown) ends the gesture and leaves the
    /// selection. Returns whether the viewport or the selection changed.
    public func selectionAutoscrollTick(_ gesture: inout VTSelectionGesture, viewport: VTSelection.Point, x: Double,
                                        y: Double, rectangle: Bool, geometry: VTSelectionGesture.Geometry,
                                        boundaries: Set<Unicode.Scalar> = VTSelection.defaultWordBoundaries) -> Bool {
        updateTerminal { terminal in
            guard gesture.clickCount > 0, gesture.autoscroll != .none else { return false }
            guard gesture.hasAnchor(on: terminal.screen) else {
                gesture.reset()
                return false
            }
            let before = (terminal.screen.viewportTop, terminal.screen.viewportIsActive)
            terminal.screen.scrollViewport(.deltaRow(gesture.autoscroll == .up ? -1 : 1))
            let scrolled = before != (terminal.screen.viewportTop, terminal.screen.viewportIsActive)
            let point = Self.screenPoint(viewport, terminal.screen)
            guard case .some(let selection) = gesture.drag(terminal.screen, at: point, x: x, y: y,
                                                           rectangle: rectangle, geometry: geometry,
                                                           boundaries: boundaries)
            else { return scrolled }
            let old = terminal.screen.selection
            terminal.screen.selection = selection
            return scrolled || terminal.screen.selection != old
        }
    }

    /// The left button went up (`VTSelectionGesture.release`; nil: off the grid).
    public func selectionRelease(_ gesture: inout VTSelectionGesture, viewport: VTSelection.Point?) {
        withTerminal { terminal in
            gesture.release(terminal.screen, at: viewport.map { Self.screenPoint($0, terminal.screen) })
        }
    }

    /// A right click (`right-click-action = context-menu`): selects the word at the cell unless the selection
    /// already contains it.
    @discardableResult
    public func selectWordUnlessSelected(viewport: VTSelection.Point,
                                         boundaries: Set<Unicode.Scalar> = VTSelection.defaultWordBoundaries) -> Bool {
        updateTerminal { terminal in
            let point = Self.screenPoint(viewport, terminal.screen)
            if terminal.screen.selection?.contains(point) == true { return false }
            guard let word = terminal.screen.selectWord(at: point, boundaries: boundaries) else { return false }
            let old = terminal.screen.selection
            terminal.screen.selection = word
            return terminal.screen.selection != old
        }
    }

    /// The selected columns of each viewport row that has any, for drawing.
    public func visibleSelection() -> [(row: Int, columns: ClosedRange<Int>)] {
        withTerminal { Self.selectionRows(of: $0.screen) }
    }

    static func selectionRows(of screen: VTScreen) -> [(row: Int, columns: ClosedRange<Int>)] {
        selectionRows(screen.selection, of: screen)
    }

    /// The viewport rows `selection` (in screen rows) covers, with their columns.
    static func selectionRows(_ selection: VTSelection?, of screen: VTScreen) -> [(row: Int, columns: ClosedRange<Int>)] {
        guard let selection else { return [] }
        let top = screen.viewportTop
        return (0..<screen.rows).compactMap { row in
            guard let part = selection.containedRow(top + row, columns: screen.columns) else { return nil }
            let first = min(part.start.column, part.end.column), last = max(part.start.column, part.end.column)
            return (row, first...last)
        }
    }

    private static func screenPoint(_ viewport: VTSelection.Point, _ screen: VTScreen) -> VTSelection.Point {
        VTSelection.Point(row: screen.viewportTop + viewport.row, column: viewport.column)
    }
}
#endif
