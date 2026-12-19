import Foundation
#if os(macOS)
// macOS only, like VTPTY.

/// A hit to draw: its cells in screen rows (0 = the oldest history row) and whether it is the selected one.
public struct VTSearchHighlight: Equatable, Sendable {
    public var match: VTSearchMatch
    public var selected: Bool
}

/// The cells of a hit on one row shown (0 = the viewport's top row) and whether it is the selected hit.
public struct VTSearchRowHighlight: Equatable, Sendable {
    public var row: Int
    public var columns: Range<Int>
    public var selected: Bool
}

/// The find bar's search over a session's history and screen (#1047 stage 4 step 7; `TerminalSurface.search`,
/// `navigateSearch`, `endSearch` and `searchDidUpdate`), run like libghostty's search thread (`search/Thread.zig`):
/// off the main thread, holding the terminal's lock only to take its screen. The screen is copied under the lock
/// (its rows are copy-on-write, so the copy is constant time) and searched on a serial queue of its own; output that
/// arrives meanwhile queues one more update (libghostty polls every 24 ms instead). Only rows that changed or
/// scrolled into the history since the last update are searched again (`VTSearch.update`).
extension VTSession {
    /// Called on the callback queue when the count of hits or the selected hit changes, as libghostty's
    /// SEARCH_TOTAL and SEARCH_SELECTED reach `searchDidUpdate`: `total` nil once the search has ended, `selected`
    /// the selected hit's index (0 = the newest, at the bottom), nil when none is.
    public var onSearchUpdate: ((_ total: Int?, _ selected: Int?) -> Void)? {
        get { searchRunner.onUpdate }
        set { searchRunner.onUpdate = newValue }
    }

    /// Called on the callback queue when the hits or the selected hit to draw changed (also when the figures
    /// `onSearchUpdate` reports did not), or the viewport scrolled to the selected hit, so the view redraws.
    public var onSearchHighlightsChange: (() -> Void)? {
        get { searchRunner.onHighlightsChange }
        set { searchRunner.onHighlightsChange = newValue }
    }

    /// Starts searching for `needle` or changes what is searched for ("" ends the search). Nothing is selected until
    /// `navigateSearch`. A needle that differs only in ASCII case keeps the running search, as in libghostty.
    public func search(_ needle: String) {
        searchRunner.search(needle, in: self)
    }

    /// Selects the next (older, up) or previous (newer, down) hit, wrapping around; the first `next` selects the
    /// newest hit, the first previous the oldest. A hit with no cell in the viewport is scrolled to the viewport's top
    /// (or as close as it goes), as libghostty's `TerminalSearch.select` scrolls with `if_needed`.
    public func navigateSearch(next: Bool) {
        searchRunner.select(next ? .next : .previous, in: self)
    }

    /// Ends the search (its hits are gone; `onSearchUpdate` reports nil, nil).
    public func endSearch() {
        searchRunner.search("", in: self)
    }

    /// The search as of its last update (nil while none runs): its hits in absolute rows, newest first, and the
    /// selected one.
    public var searchState: VTSearch? { searchRunner.published }

    /// The hits on screen rows `rows` (0 = the oldest history row) as of the last update, in screen rows. Empty
    /// while the screen's rows no longer mean what they meant then (a resize, a cleared scrollback): the next update
    /// follows at once.
    public func searchHighlights(screenRows rows: Range<Int>) -> [VTSearchHighlight] {
        guard let search = searchRunner.published, !rows.isEmpty else { return [] }
        // Only the layout is read under the terminal's lock; the hits are the search's own.
        let first: Int? = withTerminal { terminal in
            search.rowsAreValid(in: terminal.screen) ? VTSearch.firstRow(of: terminal.screen) : nil
        }
        guard let first else { return [] }
        return Self.highlights(of: search, first: first, screenRows: rows)
    }

    /// The hits on the rows shown (the viewport), as cell ranges per viewport row, for the view to draw
    /// (libghostty's `search-background` and `search-selected-background`).
    public func visibleSearchHighlights() -> [VTSearchRowHighlight] {
        visibleFrame().hits
    }

    /// What the view draws, read under one hold of the terminal's lock so the rows, the selection and the hits
    /// agree (libghostty's renderer takes its frame the same way): the rows shown with their style runs, the
    /// selected cells per row and the search hits per row.
    public func visibleFrame() -> (rows: [StyledRow], selection: [(row: Int, columns: ClosedRange<Int>)],
                                   hits: [VTSearchRowHighlight], cursor: (row: Int, col: Int)?) {
        let search = searchRunner.published
        let frame = withTerminal { terminal in
            let screen = terminal.screen
            let layout: (first: Int, viewportTop: Int, rows: Int, columns: Int)? = search.flatMap {
                $0.rowsAreValid(in: screen)
                    ? (VTSearch.firstRow(of: screen), screen.viewportTop, screen.rows, screen.columns)
                    : nil
            }
            return (rows: screen.viewportStyledRows(), selection: Self.selectionRows(of: screen), layout: layout,
                    cursor: Self.viewportCursor(of: screen))
        }
        guard let search, let layout = frame.layout else { return (frame.rows, frame.selection, [], frame.cursor) }
        return (frame.rows, frame.selection, Self.rowHighlights(of: search, layout: layout), frame.cursor)
    }

    private static func rowHighlights(of search: VTSearch,
                                      layout: (first: Int, viewportTop: Int, rows: Int, columns: Int))
        -> [VTSearchRowHighlight] {
        guard layout.rows > 0, layout.columns > 0 else { return [] }
        var out: [VTSearchRowHighlight] = []
        let rows = layout.viewportTop..<layout.viewportTop + layout.rows
        for hit in Self.highlights(of: search, first: layout.first, screenRows: rows) {
            let top = max(hit.match.start.row, rows.lowerBound), bottom = min(hit.match.end.row, rows.upperBound - 1)
            guard top <= bottom else { continue }
            for row in top...bottom {
                let from = row == hit.match.start.row ? hit.match.start.column : 0
                let to = row == hit.match.end.row ? hit.match.end.column : layout.columns - 1
                let lower = min(max(from, 0), layout.columns), upper = min(max(to + 1, lower), layout.columns)
                guard lower < upper else { continue }
                out.append(VTSearchRowHighlight(row: row - layout.viewportTop, columns: lower..<upper,
                                                selected: hit.selected))
            }
        }
        return out
    }

    static func highlights(of search: VTSearch, first: Int, screenRows rows: Range<Int>)
        -> [VTSearchHighlight] {
        // Hits are newest first, ordered by their first row: skip those starting below the rows, stop once they
        // start too far above to reach them.
        let matches = search.matches
        let upper = first + rows.upperBound, lowest = first + rows.lowerBound - search.maxRowSpan
        var low = 0, high = matches.count
        while low < high {
            let mid = (low + high) / 2
            if matches[mid].start.row >= upper { low = mid + 1 } else { high = mid }
        }
        var out: [VTSearchHighlight] = []
        var index = low
        while index < matches.count, matches[index].start.row >= lowest {
            let match = matches[index]
            let start = match.start.row - first, end = match.end.row - first
            if start >= 0, end >= rows.lowerBound {
                var moved = match
                moved.start.row = start
                moved.end.row = end
                out.append(VTSearchHighlight(match: moved, selected: index == search.selectedIndex))
            }
            index += 1
        }
        return out
    }
}

/// The search state of a session and the queue it runs on. The search itself is only touched on `queue`; what the
/// caller reads (`published`, the callback, the needle asked for) is kept under `lock`, never held together with
/// the session's lock.
final class VTSearchRunner: @unchecked Sendable {
    private let queue = DispatchQueue(label: "cmds.vt.session.search", qos: .userInitiated)
    private let lock = NSLock()
    // Under `lock`:
    private var needle = ""
    private var updatePending = false
    private var _published: VTSearch?
    private var _onUpdate: ((Int?, Int?) -> Void)?
    private var _onHighlightsChange: (() -> Void)?
    // On `queue` only:
    private var current: VTSearch?
    private var notified: (total: Int?, selected: Int?, match: VTSearchMatch?) = (nil, nil, nil)
    /// The next figures are reported even when they equal the last ones (a new needle).
    private var notifyAlways = false

    var onUpdate: ((Int?, Int?) -> Void)? {
        get { lock.withLock { _onUpdate } }
        set { lock.withLock { _onUpdate = newValue } }
    }

    var onHighlightsChange: (() -> Void)? {
        get { lock.withLock { _onHighlightsChange } }
        set { lock.withLock { _onHighlightsChange = newValue } }
    }

    var published: VTSearch? { lock.withLock { _published } }

    func search(_ newNeedle: String, in session: VTSession) {
        let changed: Bool = lock.withLock {
            if needle.isEmpty, newNeedle.isEmpty { return false }
            if !needle.isEmpty, !newNeedle.isEmpty, VTSearch(needle: needle).hasSameNeedle(as: newNeedle) {
                return false
            }
            needle = newNeedle
            // Ending hides the hits at once, not after a search still running.
            if newNeedle.isEmpty { _published = nil }
            return true
        }
        guard changed else {
            // The same search goes on; the caller may have cleared its figures, so they are reported again.
            if !newNeedle.isEmpty {
                queue.async { [weak self, weak session] in
                    guard let self, let session, current != nil else { return }
                    notifyAlways = true
                    publish(to: session)
                }
            }
            return
        }
        queue.async { [weak self, weak session] in
            guard let self, let session else { return }
            // A needle typed since is searched by its own block: skip this one.
            guard lock.withLock({ self.needle == newNeedle }) else { return }
            if newNeedle.isEmpty {
                current = nil
            } else {
                var search = VTSearch(needle: newNeedle)
                search.update(Self.screen(of: session))
                current = search
                notifyAlways = true
            }
            publish(to: session)
        }
    }

    func select(_ direction: VTSearch.Direction, in session: VTSession) {
        queue.async { [weak self, weak session] in
            guard let self, let session, current != nil else { return }
            // Reported even when the same hit stays selected, as libghostty's search thread forgets the selection
            // it reported after a select (Thread.zig), so the find bar shows it again.
            if current?.select(direction, in: Self.screen(of: session)) == true { notifyAlways = true }
            let scrolled = current.map { Self.scrollToSelected($0, in: session) } ?? false
            publish(to: session)
            if scrolled { session.deliver { [weak self] in self?.onHighlightsChange?() } }
        }
    }

    /// Scrolls the viewport so the selected hit's first row is its top (or as close as it goes) unless a cell of the
    /// hit is in it already (`TerminalSearch.select` with `if_needed`); returns whether it moved. Nothing moves when
    /// the screen's rows no longer mean what the hits' rows meant (the next update follows).
    private static func scrollToSelected(_ search: VTSearch, in session: VTSession) -> Bool {
        guard let match = search.selectedMatch else { return false }
        return session.updateTerminal { terminal in
            guard search.rowsAreValid(in: terminal.screen) else { return false }
            let first = VTSearch.firstRow(of: terminal.screen)
            let start = match.start.row - first, end = match.end.row - first
            // A hit whose rows are gone (pruned) is not scrolled to.
            guard end >= 0, start < terminal.screen.screenRowCount else { return false }
            let top = terminal.screen.viewportTop
            if start < top + terminal.screen.rows, end >= top { return false }
            let before = (top, terminal.screen.viewportIsActive)
            terminal.screen.scrollViewport(.row(start))
            return before != (terminal.screen.viewportTop, terminal.screen.viewportIsActive)
        }
    }

    /// Output or a resize changed the screen: one update is queued unless one already waits.
    func screenChanged(_ session: VTSession) {
        let queueIt: Bool = lock.withLock {
            guard !needle.isEmpty, !updatePending else { return false }
            updatePending = true
            return true
        }
        guard queueIt else { return }
        queue.async { [weak self, weak session] in
            guard let self else { return }
            lock.withLock { self.updatePending = false }
            guard let session, current != nil else { return }
            current?.update(Self.screen(of: session))
            publish(to: session)
        }
    }

    /// The screen, copied under the session's lock (constant time: its rows are copy-on-write).
    private static func screen(of session: VTSession) -> VTScreen {
        session.withTerminal { $0.screen }
    }

    /// Makes the search readable and reports changed figures (on `queue`).
    private func publish(to session: VTSession) {
        let search = current
        let figures = (total: search?.total, selected: search?.selectedIndex, match: search?.selectedMatch)
        // A search for a needle replaced (or ended) meanwhile is not shown: the newer request publishes.
        let previous: VTSearch?? = lock.withLock {
            let wanted = needle
            let current = search.map { !wanted.isEmpty && $0.hasSameNeedle(as: wanted) } ?? wanted.isEmpty
            guard current else { return .none }
            defer { _published = search }
            return .some(_published)
        }
        guard case .some(let previous) = previous else { return }
        // Redraw when the hits, the selected hit or what their rows mean changed, and when a search ends (its
        // hits may have been hidden already by `search("")`).
        let redraw: Bool = switch (previous, search) {
        case (nil, nil): figures.total != notified.total
        case let (old?, new?): old.revision != new.revision || old.selectedIndex != new.selectedIndex
            || !old.hasSameLayout(as: new)
        default: true
        }
        if redraw {
            session.deliver { [weak self] in self?.onHighlightsChange?() }
        }
        // As libghostty's notify: a new count, or another selected hit (index or cells).
        guard notifyAlways || figures.total != notified.total || figures.selected != notified.selected
            || figures.match != notified.match else { return }
        notifyAlways = false
        notified = figures
        // The callback set when it runs, not when it was queued.
        session.deliver { [weak self] in
            guard let callback = self?.onUpdate else { return }
            callback(figures.total, figures.selected)
        }
    }
}
#endif
