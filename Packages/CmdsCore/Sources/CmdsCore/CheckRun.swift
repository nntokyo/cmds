import Foundation

/// The check command of a workspace (Workspace › Run Check, #1369): one command that a person gave in the app, such as the project's tests,
/// and how its last run in its own pane went. It is typed by the pane queue as any kept shell command (`PaneQueue`, `PaneQueueTiming`).
public enum CheckRun: Equatable, Sendable {
    /// Its pane is not at an empty prompt yet.
    case waiting
    /// Typed, with Return at `since`.
    case running(since: Date)
    case passed(seconds: Double)
    case failed(exitCode: Int, seconds: Double)
    /// The shell gave no exit code, or ended.
    case noResult
    /// Not typed: no empty prompt in time, or taken out.
    case notRun

    /// `PaneQueue.Item.from` of its command.
    public static let queueSource = "check-command"
    /// How long it may wait for the prompt of its pane, a new one's shell included: later nobody expects it.
    public static let deadline: TimeInterval = 20

    /// `text` as the command: nil, none; throws when it cannot be typed as one.
    public static func command(_ text: String) throws -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return nil }
        if let problem = PaneQueue.shellProblem(of: text) { throw problem }
        return text
    }

    /// No other run may start.
    public var isActive: Bool {
        switch self {
        case .waiting, .running: true
        default: false
        }
    }

    /// Its typing ended with `outcome`, Return at `typedAt`; `last`: what finished last in its pane, perhaps already the check.
    public static func typed(_ outcome: PaneQueue.Outcome, at typedAt: Date?, last: FinishedCommand?) -> CheckRun {
        guard outcome == .delivered || outcome == .unconfirmed, let typedAt else { return .notRun }
        if let last, last.finishedAt >= typedAt { return ended(last) }
        return .running(since: typedAt)
    }

    /// A command finished in its pane: the check's, when it runs. What the person runs there before or after says nothing about it.
    public func finished(_ command: FinishedCommand) -> CheckRun {
        guard case .running(let since) = self, command.finishedAt >= since else { return self }
        return Self.ended(command)
    }

    private static func ended(_ command: FinishedCommand) -> CheckRun {
        guard command.shellExited != true, let code = command.exitCode else { return .noResult }
        return code == 0 ? .passed(seconds: command.seconds) : .failed(exitCode: code, seconds: command.seconds)
    }

    /// Whether the sidebar shows this, which it is since `since`, and not what the panes tell since `notice` (nil: nothing); `asks`: an agent waits for an answer.
    public func isShown(since: Date, notice: Date?, asks: Bool) -> Bool {
        guard let notice else { return true }
        return !asks && since >= notice
    }

    /// What its tab shows.
    public var mark: StateMark? {
        switch self {
        case .waiting, .running: .working
        case .passed: .finished
        case .failed: .failure
        case .noResult, .notRun: nil
        }
    }

    public var level: NotificationLevel {
        switch self {
        case .waiting, .running: .info
        case .passed: .success
        case .failed: .error
        case .noResult, .notRun: .warning
        }
    }
}
