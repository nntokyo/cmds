import Foundation

/// A local terminal pane's shell ended (#942): close the pane as the user asked (`exit`), or keep it and start a new
/// shell because the shell was cut off under a running agent (killed or hung up from outside).
public enum ShellRestart {
    /// A pane restarts its shell at most once in this long, so a shell that cannot start does not loop.
    public static let minimumInterval: TimeInterval = 60

    /// - Parameters:
    ///   - localTerminal: a terminal pane on this Mac (SSH panes keep their own Disconnected overlay).
    ///   - agentOnScreen: the agent's title was still up when the shell ended. An agent that ended normally hands
    ///     the terminal back to the shell first (its title goes), so the shell cannot have been left with `exit`.
    ///   - lastRestart: when this pane last restarted its shell.
    public static func shouldRestart(localTerminal: Bool, agentOnScreen: Bool, lastRestart: Date?,
                                     now: Date = Date()) -> Bool {
        guard localTerminal, agentOnScreen else { return false }
        guard let lastRestart else { return true }
        return now.timeIntervalSince(lastRestart) >= minimumInterval
    }
}
