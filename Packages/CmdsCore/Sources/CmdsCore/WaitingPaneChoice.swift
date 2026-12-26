import Foundation

/// Which pane of a workspace a click on it shows: the one that asks the person something (#1355).
public enum WaitingPaneChoice {
    public struct Pane: Equatable, Sendable {
        public var id: String
        /// Its agent asks something: a permission, a choice. Not a pane that only finished.
        public var asks: Bool
        /// Since when it calls for the person; nil when that was seen already.
        public var since: Date?

        public init(id: String, asks: Bool, since: Date?) {
            self.id = id
            self.asks = asks
            self.since = since
        }
    }

    /// The pane to go to: of those that ask, the one that has waited longest, in the order of `panes` when that is not known. nil:
    /// none asks, or the focused one does; the workspace then shows its focused pane, as ever.
    public static func pane(of panes: [Pane], focused: String?) -> String? {
        let asking = panes.filter(\.asks)
        guard !asking.contains(where: { $0.id == focused }) else { return nil }
        return asking.enumerated().min {
            ($0.element.since ?? .distantFuture, $0.offset) < ($1.element.since ?? .distantFuture, $1.offset)
        }?.element.id
    }

    public enum Press: Equatable, Sendable { case select, goToWaiting, nothing }

    /// ⌘1–9. The first press only shows the workspace: a key typed right after it must not answer a question. The next one, on the
    /// workspace shown, goes to the pane that asks; a key held down does not count as one.
    public static func numberPressed(isSelected: Bool, isRepeat: Bool) -> Press {
        guard isSelected else { return .select }
        return isRepeat ? .nothing : .goToWaiting
    }
}
