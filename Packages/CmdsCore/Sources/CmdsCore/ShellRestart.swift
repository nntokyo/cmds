import Foundation

/// A local terminal pane's shell ended (#942): close the pane as the user asked (`exit`), or keep it and start a new
/// shell because the shell was cut off under a running agent (killed or hung up from outside).
public enum ShellRestart {
    /// A pane restarts its shell at most once in this long, so a shell that cannot start does not loop.
    public static let minimumInterval: TimeInterval = 60
    /// The agent ended this long or more before its shell did: the user quit the agent, then left the shell with
    /// `exit` (a shell whose title the agent's still holds). Cut off from outside, both end within a moment.
    public static let separateExitGap: TimeInterval = 3

    /// - Parameters:
    ///   - localShell: a terminal pane on this Mac that started a shell (not a pane started with a command such as
    ///     `claude`, whose program ending is the pane ending; SSH panes keep their own Disconnected overlay).
    ///   - agentOnScreen: the agent's title was still up when the shell ended. An agent that ends normally hands the
    ///     terminal back to the shell, whose prompt usually sets its own title.
    ///   - agentEndedAt: when the agent was last seen ending (its `SessionEnd` hook, which also runs when it is
    ///     hung up), if after its title was last set.
    ///   - lastRestart: when this pane last restarted its shell.
    public static func shouldRestart(localShell: Bool, agentOnScreen: Bool, agentEndedAt: Date?,
                                     lastRestart: Date?, now: Date = Date()) -> Bool {
        guard localShell, agentOnScreen else { return false }
        if let agentEndedAt, now.timeIntervalSince(agentEndedAt) >= separateExitGap { return false }
        guard let lastRestart else { return true }
        return now.timeIntervalSince(lastRestart) >= minimumInterval
    }
}
