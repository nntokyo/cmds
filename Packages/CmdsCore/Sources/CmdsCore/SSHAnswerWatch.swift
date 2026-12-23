import Foundation

/// Whether an SSH pane's host still answers (#919), told without changing the connection: the remote side echoes what
/// a person types, so a key pressed and a screen (and cursor) that stays the same for `limit` means the host has not
/// answered. cmds then says so and offers to reconnect; it never ends the connection by itself, and adds no ssh
/// options (a short outage that ssh rides out today still does).
public struct SSHAnswerWatch: Equatable, Sendable {
    public static let limit: TimeInterval = 10

    /// How long until the screen is looked at again after `verdict`. A host that does not answer may be back hours later,
    /// or never: looked at for as long as ssh runs, but less often (#1229).
    public static func lookInterval(after verdict: Verdict) -> TimeInterval { verdict == .noAnswer ? 5 : 1 }

    public enum Verdict: Equatable, Sendable {
        /// Nothing to watch, or still within `limit`.
        case waiting
        /// The screen changed after the key: the host answered.
        case answered
        /// No change for `limit` since the key.
        case noAnswer
    }

    /// The screen when the first unanswered key was pressed, and when.
    public private(set) var screen: String?
    public private(set) var since: Date?

    public init() {}

    /// A key was pressed with the screen as `screen`: watching starts, unless a key is already waiting for an answer.
    public mutating func keyPressed(screen: String, at date: Date) {
        guard self.screen == nil else { return }
        self.screen = screen
        since = date
    }

    /// What the screen as it is now says. An answer ends the watch.
    public mutating func check(screen now: String, at date: Date) -> Verdict {
        guard let screen, let since else { return .waiting }
        if now != screen {
            self = SSHAnswerWatch()
            return .answered
        }
        return date.timeIntervalSince(since) >= Self.limit ? .noAnswer : .waiting
    }

    public mutating func reset() { self = SSHAnswerWatch() }
}
