import Foundation

/// How long the bar "“work” hit its limit" stays in a pane (#1434): until a minute after the reset, as clocks differ.
/// It is made again while it is shown (the account it offers is limited too, sessions are shared now), and what
/// decides its end goes along.
public struct LimitBar: Equatable, Sendable {
    /// When what it says came up. A limit that had ended by then is not what it is about.
    public var since: Date
    /// The limit it was made for, for an account that is none of the user's: nothing else keeps that one.
    public var limit: ClaudeAccountLimit?
    /// The way back to a session whose Claude Code was quit for a switch: stays until a person presses something.
    public var isWayBack: Bool

    public init(since: Date, limit: ClaudeAccountLimit? = nil, isWayBack: Bool = false) {
        self.since = since
        self.limit = limit
        self.isWayBack = isWayBack
    }

    /// The bar made again in place of this one. About another account it begins anew, but never stops being the way back.
    public func madeAgain(sameAccount: Bool, now: Date) -> LimitBar {
        sameAccount ? self : LimitBar(since: now, isWayBack: isWayBack)
    }

    /// Whether the bar is the way back: its Claude Code was quit for the switch, or may still quit.
    public func keepsWayBack(quitAttempts: Int, resuming: Bool, offersResume: Bool) -> Bool {
        isWayBack || quitAttempts > 0 || resuming || offersResume
    }

    /// `stored`: the limit kept for the account. One whose end is only a guess does not take the bar away: it may still hold.
    public func isOver(stored: ClaudeAccountLimit?, now: Date) -> Bool {
        guard !isWayBack, let limit = stored ?? limit, !limit.estimated else { return false }
        return since < limit.resetsAt && now >= limit.resetsAt.addingTimeInterval(60)
    }
}
