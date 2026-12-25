import Foundation

/// Text for an agent (a queued instruction, a schedule's prompt) waits because cmds finds no input box on the agent's screen:
/// when the person is told to look at the pane (#1320). Pure rules, one value for each pane.
///
/// Told once, after `delay` without a break. Coming and going of the box does not make it new again: nor does text
/// that is taken out and put in again (cmds does that by itself with its own lines); only text that was typed in does
/// (`InputBoxWaits.typed`), or 12 hours without a wait. So a pane is never told about again and again.
public struct InputBoxWait: Equatable, Sendable {
    /// A menu or a dialog a person has open is over by then, mostly.
    public static let delay: TimeInterval = 3 * 60

    /// So long without a missing box, and a wait is a new one, also when nothing was typed (as a schedule's notices, which
    /// come at most every 12 hours).
    public static let forgottenAfter: TimeInterval = 12 * 3600

    private var lastMissing: Date?
    private var since: Date?
    private var isTold = false
    private var isDismissed = false

    public init() {}

    public enum Step: Equatable, Sendable {
        case nothing
        /// The first time: the bar in the pane and a notification.
        case tell
        /// The bar belongs in the pane (again), without another notification.
        case show
        /// The box is there: no bar.
        case hide
    }

    /// After each look: whether text waits for a box that is not found.
    public mutating func step(missing: Bool, at now: Date) -> Step {
        guard missing else {
            since = nil
            return isTold ? .hide : .nothing
        }
        if since == nil, let last = lastMissing, now.timeIntervalSince(last) >= Self.forgottenAfter { self = InputBoxWait() }
        lastMissing = now
        // A clock set back starts the wait again.
        let start = since.flatMap { $0 <= now ? $0 : nil } ?? now
        since = start
        if isTold { return isDismissed ? .nothing : .show }
        guard now.timeIntervalSince(start) >= Self.delay else { return .nothing }
        isTold = true
        return .tell
    }

    /// The person closed the bar: not shown again for this wait.
    public mutating func dismiss() { isDismissed = true }

    /// Whether text waits for an input box that is not found, and for nothing else, by one look. A late look of macOS (#1311)
    /// tells nothing: it stays as it was, `before`.
    public static func isMissing(_ o: ScheduleRunTiming.Observation, before: Bool) -> Bool {
        guard o.paneExists else { return false }
        if o.lateFor != nil { return before }
        // An agent that asks for input tells the person itself.
        return o.foreground == .agent && !o.paneAccountLimited && o.activity != .needsInput && PaneQueueTiming.hold(o) == .noInputBox
    }
}

/// `InputBoxWait` for every pane, with what waits there: the queue, the schedules or both.
public struct InputBoxWaits: Equatable, Sendable {
    public enum Waiter: Hashable, Sendable { case queue, schedule }

    private var waits: [String: InputBoxWait] = [:]
    private var waiting: [Waiter: Set<String>] = [:]

    public init() {}

    public func waits(_ waiter: Waiter, for pane: String) -> Bool { waiting[waiter]?.contains(pane) == true }

    /// After a tick of `waiter`: `panes`, where its text waits for a box that is not found (also none). What to do in each
    /// pane concerned; `isOpen`: a pane that is closed is forgotten.
    public mutating func step(missing panes: Set<String>, for waiter: Waiter, at now: Date,
                              isOpen: (String) -> Bool) -> [(pane: String, step: InputBoxWait.Step)] {
        if panes.isEmpty, waiting[waiter] == nil { return [] }
        let before = all
        waiting[waiter] = panes.isEmpty ? nil : panes
        let missing = all
        waits = waits.filter { isOpen($0.key) }
        return before.union(missing).filter(isOpen).sorted().compactMap { pane in
            let step = waits[pane, default: InputBoxWait()].step(missing: missing.contains(pane), at: now)
            return step == .nothing ? nil : (pane, step)
        }
    }

    public mutating func dismiss(_ pane: String) { waits[pane]?.dismiss() }

    /// Text was typed into the pane: the next wait there is a new one. True: there was one.
    public mutating func typed(_ pane: String) -> Bool { waits.removeValue(forKey: pane) != nil }

    private var all: Set<String> { waiting.values.reduce(into: []) { $0.formUnion($1) } }
}
