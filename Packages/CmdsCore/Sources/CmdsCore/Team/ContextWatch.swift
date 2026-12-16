import Foundation

/// Team members whose context is nearly full (#865; docs/internals/orchestration.md "Context use").
///
/// One threshold (Settings › Agents › Orchestration, 80% by default) marks members on the team board and tells the
/// stall-notice pane once per crossing. Only kinds that report a figure take part (Claude Code and agy status lines,
/// Codex session file); a missing figure is never guessed. Pure rules; the app's team board (`TeamBoardSource`) keeps the state, and the stall notice reads it from there,
/// so both always agree.
public enum ContextWatch {
    public static let defaultPercent = 80
    public static let percentRange = 50...95
    /// A pane that crossed stays "high" until its figure falls this many points below the threshold, so small drops
    /// (an agent clearing old tool results) do not re-tell it.
    public static let hysteresis = 10.0
    /// `UserDefaults` key of the threshold (an app setting, not a socket method).
    public static let percentKey = "orchestration.contextPercent"

    /// The saved threshold, or the default when none is saved or it is out of range.
    public static func threshold(_ saved: Int?) -> Int {
        guard let saved, saved != 0 else { return defaultPercent }
        return min(max(saved, percentRange.lowerBound), percentRange.upperBound)
    }

    /// At or above the threshold; a missing figure never is.
    public static func isHigh(_ percent: Double?, threshold: Int) -> Bool {
        guard let percent else { return false }
        return percent >= Double(threshold)
    }

    /// Whether a pane is high now, with hysteresis: it becomes high at the threshold and stays high until its figure
    /// falls below `threshold - hysteresis`. A missing figure (after `/clear`, a new session, no agent) is never high,
    /// so an old figure is never carried over to a new session.
    public static func isHigh(_ percent: Double?, wasHigh: Bool, threshold: Int) -> Bool {
        guard let percent else { return false }
        return percent >= Double(threshold) || (wasHigh && percent >= Double(threshold) - hysteresis)
    }

    /// The command that compacts an agent of this kind; nil where none is known (agy, other agent CLIs, terminals).
    public static func compactCommand(kind: MemberKind) -> String? {
        switch kind {
        case .claude: return "/compact Keep the current task, decisions, open work and next steps."
        case .codex: return "/compact"
        default: return nil
        }
    }
}
