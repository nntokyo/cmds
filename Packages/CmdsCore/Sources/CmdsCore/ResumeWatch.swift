import Foundation

/// What became of a resume that cmds typed (#1345), until the agent reports: Claude Code may first ask whether to trust the folder, and
/// ends when nobody answers. Without a look a bare shell was all that was left.
public struct ResumeWatch: Equatable, Sendable {
    public enum Step: Equatable, Sendable {
        /// Look again after this time.
        case wait(TimeInterval)
        /// It asks whether to trust the folder: the person is told, once. This watch never answers; only a schedule's run or an account
        /// switch does, for a folder the person trusts under another of their accounts (#775). Look again.
        case tellQuestion
        /// It ended without the session: offered again.
        case ended
        /// The agent reported, or it took too long to be told.
        case done
    }

    /// Looked at for so long; a question may wait for the person for a while.
    public static let lasts: TimeInterval = 3600
    /// The agent takes the terminal within this time, also from a shell that loads much first on a busy Mac.
    public static let starts = ResumeTurns.givesBackAfter
    /// A schedule's run may answer the question itself, for a folder trusted under another account.
    public static let tellsAfter: TimeInterval = 5

    public let typedAt: Date
    private var questionSince: Date?
    public private(set) var told = false
    private var agentSeen = false

    public init(typedAt: Date) { self.typedAt = typedAt }

    /// Whether a Claude Code that does not report waits, or waited a moment ago (`askedAt`), at a question of its start for a resume that cmds
    /// typed: its session must not be taken for an older one. Without a question it runs and never reports, and nothing is kept for it.
    /// `resumed`: the session typed into the pane, and when.
    public static func asks(for sessionID: String, resumed: (sessionID: String, at: Date)?, processStarted: Date, askedAt: Date?, now: Date) -> Bool {
        guard let resumed, resumed.sessionID == sessionID, let askedAt, now.timeIntervalSince(askedAt) < 60 else { return false }
        return (-1...60).contains(processStarted.timeIntervalSince(resumed.at))
    }

    public mutating func look(reported: Bool, foreground: PaneForeground, trustQuestion: Bool, now: Date) -> Step {
        let since = now.timeIntervalSince(typedAt)
        guard !reported, (0..<Self.lasts).contains(since) else { return .done }
        if foreground == .agent { agentSeen = true }
        if foreground == .shell, agentSeen || since >= Self.starts { return .ended }
        questionSince = trustQuestion ? questionSince ?? now : nil
        if !told, let questionSince, now.timeIntervalSince(questionSince) >= Self.tellsAfter {
            told = true
            return .tellQuestion
        }
        return .wait(since < 60 ? 1 : 5)
    }
}
