import Foundation
import CmdsCore

/// An account switch offered or in progress in a pane (`Pane.accountSwitch`, AppController+AccountSwitch).
struct AccountSwitch {
    enum Phase: Equatable {
        /// Shown in the pane's banner and notified; waits for the user. `problem`: why it cannot switch now.
        case offered(problem: AccountSwitchProblem?)
        /// Asked for (button, notification, `account.switch`, automatic): waits for Claude Code to sit idle.
        case waitingForIdle
        /// A double Ctrl-C sent; waits for the shell to come back.
        case quitting
        /// Claude Code has quit and the session is resumed under `to` (#858): until the pane reports the session or a
        /// copy of it (`Pane.sessionLineage`), or the person answers Claude Code's account question with Exit or
        /// Change login. Saved, so a restart meanwhile resumes it under `to` again, never under its owner.
        case resuming(since: Date)
    }

    /// What is saved of a switch that is resuming (`SessionState.PaneAgentSession.switchResuming`).
    struct Saved: Codable, Equatable {
        var from: String?
        var to: String
        var since: Date
        var automatic: Bool?
    }

    /// The account that hit its limit (nil: not one of the user's accounts).
    var from: String?
    /// The account to continue with; nil when none is free.
    var to: String?
    var session: AgentSession?
    var phase: Phase
    /// When the bar goes by itself.
    var bar = LimitBar(since: Date())
    /// Started by cmds itself (Switch automatically), not by the user: the assistant may tell (#623).
    var automatic = false
    /// Moved because another pane on its account hit the limit (#858): the person may not have seen it stop, so it
    /// is not quit while its input box holds typed text or it shows a choice.
    var together = false
    /// Asked for by the person (the account menu, the banner's Continue, the notification): they are there to answer
    /// Claude Code's account question. Otherwise (the API and CLI, automatic switches) a switch that would stop at it
    /// is not started (`AccountSwitchProblem.ownerQuestion`).
    var byPerson = false
    /// cmds chose `to`, and passed over an account before it in the order (`ClaudeAccounts.Offer`).
    var skippedOthers = false
    /// Attempts to quit (a double Ctrl-C each), and when the last one was.
    var quitAttempts = 0
    var lastQuitAt: Date?
    /// The pane's screen while waiting for idle, and since when it has looked like that.
    var screen = ScreenStability()
    /// Idle, but with background commands running (`ClaudeBackgroundCommands`): since when, and how many. The switch
    /// waits up to `ClaudeBackgroundCommands.waitLimit`, or until "Switch Now".
    var backgroundSince: Date?
    var backgroundCount = 0
    /// When the agent's children were last looked at while waiting (`ClaudeBackgroundCommands.probeInterval`).
    var lastBackgroundProbe: Date?
    var switchNow = false
    /// Background commands still running when Claude Code was quit: named in the continue note.
    var stopped: [String] = []

    /// Claude Code showed its account question while resuming: the person answers it (the banner says so).
    var questionShown = false
    /// Claude Code was seen running while resuming: when the shell is back after that, it exited (Exit, Change login).
    var agentSeen = false
    /// When the resuming pane was last looked at (`ClaudeAccountSwitchTiming.resumingCheckInterval`).
    var lastLookAt: Date?
    /// Since when Claude Code has run without its account question and without reporting (nil: not so now).
    var quietSince: Date?
    /// Since when macOS has been late to tell what runs in the pane (#1312).
    var late = ScheduleRunTiming.LateSpell()

    var isInProgress: Bool { phase == .waitingForIdle || phase == .quitting }

    /// Quitting Claude Code or resuming the session: no other offer or switch may replace it.
    var isBusy: Bool { isInProgress || isResuming }

    var isResuming: Bool {
        if case .resuming = phase { return true }
        return false
    }

    /// The bar is the way back to a session whose Claude Code was quit for the switch, or may still quit.
    var isWayBack: Bool {
        var offersResume = false
        if case .offered(let problem?) = phase { offersResume = problem.offersResume }
        return bar.keepsWayBack(quitAttempts: quitAttempts, resuming: isResuming, offersResume: offersResume)
    }

    /// It cannot go on: the bar says why. That is new, so a limit that had ended by now does not take it away.
    func stopped(by problem: AccountSwitchProblem, now: Date = Date()) -> AccountSwitch {
        var stopped = self
        stopped.bar.since = now
        stopped.bar.isWayBack = isWayBack
        stopped.phase = .offered(problem: problem)
        return stopped
    }

    /// What a press on the button that names `to` is made on.
    var pressed: ClaudeSessionOwner.Pressed {
        if isInProgress { return .underWay }
        if case .offered(let problem?) = phase, problem.offersResume { return .resumeAgain }
        return .offer
    }

    var saved: Saved? {
        guard case .resuming(let since) = phase, let to else { return nil }
        return Saved(from: from, to: to, since: since, automatic: automatic ? true : nil)
    }

    /// How the account that hit its limit is named to the user: its name, else Claude Code itself.
    static func displayName(_ account: String?) -> String { account ?? "Claude Code" }
}

/// Why a pane cannot move to another account now.
enum AccountSwitchProblem: Equatable {
    case notLocal
    case noSession
    /// Claude Code runs in the pane but does not report (#360): `configDir` (abbreviated) has no cmds status line.
    case notReporting(configDir: String)
    case noOtherAccount
    case notShared(account: String)
    /// `account` is signed in to the same Claude account as the pane's: the limit is the same one.
    case sameSignIn(account: String)
    /// `account`'s config directory does not exist yet (nobody signed in there), or it signed out while a switch to it
    /// waited.
    case notSignedIn(account: String)
    case didNotQuit
    /// macOS did not tell whether Claude Code quit (#1312).
    case quitUnknown
    /// The person answered Claude Code's account question with Exit or Change login (or it exited while resuming):
    /// the resume is offered again.
    case resumeDeclined
    /// Resuming did not come back within a day.
    case resumeDidNotComeBack
    /// The session was started under another Claude login than `account`'s: resumed there, Claude Code stops at "This
    /// session belongs to another account" (Exit / Change login / Copy to … and continue). Not done unattended.
    case ownerQuestion(account: String)
    /// The pane's agent runs on a local model (#1121): it uses no account, and its conversation must not be resumed
    /// on one.
    case localModel

    /// The resume can be asked for again from the banner (Continue).
    var offersResume: Bool { self == .resumeDeclined || self == .resumeDidNotComeBack }

    /// No account takes the session unasked: the bar offers Continue at the reset. The other problems are for the
    /// person to put right.
    var waitsForReset: Bool {
        if case .ownerQuestion = self { return true }
        return self == .noOtherAccount
    }

    /// Sharing the sessions (Settings › Claude Accounts) would solve it.
    var needsSharing: Bool {
        if case .notShared = self { return true }
        return false
    }

    /// For the API and CLI (English, docs/internals/localization.md).
    var english: String {
        switch self {
        case .notLocal: return "accounts are for local terminal panes, not SSH panes"
        case .noSession: return "no Claude Code session id is known for this pane (add `cmds hook claude-status` to the status line in the account's settings.json)"
        case .notReporting(let dir): return "Claude Code in this pane does not report to cmds: \(dir)/settings.json has no `cmds hook claude-status` status line (set it up: cmds accounts setup NAME, after cmds accounts add NAME \(dir) if it is no account)"
        case .noOtherAccount: return "every other account has hit its limit (or there is no other account)"
        case .notShared(let account): return "the session's transcript is not reachable from account \(account): share sessions first (cmds accounts share)"
        case .sameSignIn(let account): return "account \(account) is signed in to the same Claude account, so it has the same limit (sign it in to another one: cmds accounts login \(account))"
        case .notSignedIn(let account): return "account \(account) is not signed in: cmds accounts login \(account)"
        case .quitUnknown: return "macOS did not tell in time whether Claude Code quit; look at the pane, then run cmds accounts switch again"
        case .didNotQuit: return "Claude Code did not quit (Ctrl-C); quit it yourself and run cmds accounts switch again"
        case .resumeDeclined: return "Claude Code exited before continuing the session (Exit or Change login at its account question); switch again to resume it"
        case .resumeDidNotComeBack: return "the resumed session did not come back within a day; switch again to resume it"
        case .ownerQuestion(let account): return "the session was started under another Claude login than account \(account)'s, so Claude Code would stop at \"This session belongs to another account\" and wait for an answer; not switched (switch from the pane's account menu and answer it there, or start a new session under \(account))"
        case .localModel: return "the pane's agent runs on a local model (ollama launch): it uses no account"
        }
    }

    var localized: String {
        switch self {
        case .notLocal: return String(localized: "Accounts are for local terminal panes, not SSH panes.")
        case .noSession: return String(localized: "The session id is not known: add cmds hook claude-status to the status line in this account’s settings.json.")
        case .notReporting(let dir): return String(localized: "Claude Code here does not report to cmds: \(dir) is not set up for cmds. Set it up in Settings › Claude Accounts (add the folder as an account if it is none).")
        case .noOtherAccount: return String(localized: "Every other account has hit its limit.")
        case .notShared(let account): return String(localized: "The session cannot be reached from “\(account)”: share sessions in Settings › Claude Accounts first.")
        case .sameSignIn(let account): return String(localized: "“\(account)” is signed in to the same Claude account, so it has the same limit. Sign it in to another account (the account menu’s Sign In).")
        case .notSignedIn(let account): return String(localized: "“\(account)” is not signed in. Sign in first (the account menu’s Sign In).")
        case .quitUnknown: return String(localized: "macOS did not tell in time whether Claude Code quit. Look at the pane, then try again.")
        case .didNotQuit: return String(localized: "Claude Code did not quit. Quit it yourself, then try again.")
        case .resumeDeclined: return String(localized: "Claude Code exited before continuing the session. Resume it again?")
        case .resumeDidNotComeBack: return String(localized: "The resumed session did not come back. Resume it again?")
        case .ownerQuestion(let account): return String(localized: "This session was started under another login than “\(account)”, so Claude Code would stop and ask whether to copy it there. cmds does not switch it without you: choose “\(account)” in the pane’s account menu and answer Claude Code in the pane.")
        case .localModel: return String(localized: "This agent runs on a local model: it uses no account.", comment: "account switch (#1121): refused for an agent started with ollama launch")
        }
    }
}

extension Pane {
    /// An account switch moves the pane's session now (waiting for idle, quitting, or resuming without Claude Code's
    /// account question on screen): the team board says `switching`, and the stall notice leaves the pane out (#858).
    /// A resuming pane that shows the question waits for the person, so it is not hidden.
    var isSwitchingAccount: Bool {
        guard let change = accountSwitch else { return false }
        return change.isInProgress || (change.isResuming && !change.questionShown)
    }
}
