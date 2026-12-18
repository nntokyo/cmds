import Foundation

/// The question the Schedules window asks before it removes schedules (#1056): which button Return presses, and which
/// schedules it names.
public struct ScheduleRemovalQuestion: Equatable, Sendable {
    /// How many schedules the question names; the rest are counted (`more`).
    public static let namesShown = 5

    /// The schedules' names, in the list's order.
    public let names: [String]
    /// How many of them are on.
    public let onCount: Int

    public init(names: [String], onCount: Int) {
        self.names = names
        self.onCount = onCount
    }

    public var count: Int { names.count }

    /// Whether Remove is the default button (Return presses it): only for one schedule. Several at once are removed
    /// only by clicking Remove; Return presses nothing and Esc cancels.
    public var removeIsDefault: Bool { names.count == 1 }

    /// The names the question lists.
    public var shownNames: [String] { Array(names.prefix(Self.namesShown)) }

    /// How many are not listed by name.
    public var more: Int { max(0, names.count - Self.namesShown) }
}
