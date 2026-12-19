import Foundation
#if os(macOS)
// macOS only, like VTPTY.

/// A hit to draw: its cells in screen rows (0 = the oldest history row) and whether it is the selected one.
public struct VTSearchHighlight: Equatable, Sendable {
    public var match: VTSearchMatch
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

    /// Starts searching for `needle` or changes what is searched for ("" ends the search). Nothing is selected until
    /// `navigateSearch`. A needle that differs only in ASCII case keeps the running search, as in libghostty.
    public func search(_ needle: String) {
        searchRunner.search(needle, in: self)
    }

    /// Selects the next (older, up) or previous (newer, down) hit, wrapping around; the first `next` selects the
    /// newest hit, the first previous the oldest.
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
        guard let search = searchRunner.published else { return [] }
        return withTerminal { terminal in
            let screen = terminal.screen
            guard search.rowsAreValid(in: screen) else { return [] }
            let first = VTSearch.firstRow(of: screen)
            var out: [VTSearchHighlight] = []
            for (index, match) in search.matches.enumerated() {
                let start = match.start.row - first, end = match.end.row - first
                guard start >= 0, start < rows.upperBound, end >= rows.lowerBound else { continue }
                var moved = match
                moved.start.row = start
                moved.end.row = end
                out.append(VTSearchHighlight(match: moved, selected: index == search.selectedIndex))
            }
            return out
        }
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
    // On `queue` only:
    private var current: VTSearch?
    private var notified: (total: Int?, selected: Int?) = (nil, nil)
    /// The next figures are reported even when they equal the last ones (a new needle).
    private var notifyAlways = false

    var onUpdate: ((Int?, Int?) -> Void)? {
        get { lock.withLock { _onUpdate } }
        set { lock.withLock { _onUpdate = newValue } }
    }

    var published: VTSearch? { lock.withLock { _published } }

    func search(_ newNeedle: String, in session: VTSession) {
        let changed: Bool = lock.withLock {
            if needle.isEmpty, newNeedle.isEmpty { return false }
            if !needle.isEmpty, !newNeedle.isEmpty, VTSearch(needle: needle).hasSameNeedle(as: newNeedle) {
                return false
            }
            needle = newNeedle
            return true
        }
        guard changed else { return }
        queue.async { [weak self, weak session] in
            guard let self, let session else { return }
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
            current?.select(direction, in: Self.screen(of: session))
            publish(to: session)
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
        let figures: (total: Int?, selected: Int?) = (search?.total, search?.selectedIndex)
        let callback: ((Int?, Int?) -> Void)? = lock.withLock {
            _published = search
            return _onUpdate
        }
        guard notifyAlways || figures != notified else { return }
        notifyAlways = false
        notified = figures
        session.deliver { callback?(figures.total, figures.selected) }
    }
}
#endif
