import Foundation

/// Text for an agent (a queued instruction, a schedule's prompt) waits because cmds finds no input box on the agent's screen:
/// when the person is told to look at the pane (#1320). Pure rules, one value for each pane.
///
/// Told once, after `delay` without a break. Coming and going of the box does not make it new again: only text that was
/// typed in, or a first instruction where nothing waited, does (the app starts a new value then). So a pane is never told
/// about again and again by itself.
public struct InputBoxWait: Equatable, Sendable {
    /// A menu or a dialog a person has open is over by then, mostly.
    public static let delay: TimeInterval = 3 * 60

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
}
