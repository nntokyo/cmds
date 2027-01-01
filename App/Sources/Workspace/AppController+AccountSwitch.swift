import AppKit
import CmdsCore

/// Moving a pane's Claude Code session to another account (docs/guide/ai-agents.md "Several Claude accounts"): the
/// offer after a limit (banner, notification), the switch itself (wait until idle, Ctrl-C, resume under the next
/// account; timing in `ClaudeAccountSwitchTiming`) and the pane's account banner. Accounts and limits:
/// AppController+Accounts.
extension AppController {
    static let accountNotificationCategory = "cmds.accountLimit"
    static let accountSwitchAction = "cmds.switchAccount"
    /// Every other account is limited: "Continue When It Resets" schedules a `continue` (App/Sources/Schedule).
    static let accountLimitLaterCategory = "cmds.accountLimitLater"
    static let continueAtResetAction = "cmds.continueAtReset"

    // MARK: Offering

    /// Offers (or, with `autoSwitch`, starts) moving the pane's session to the next free account. `notify` false:
    /// only refreshes the offer (after sharing, or when the chosen account is no longer free).
    /// `announceAuto` false: an automatic switch is started without its notification (`moveOtherPanes` tells it).
    /// The account is the next one the session moves to without Claude Code's account question; when a person could
    /// still move it there, the offer says so instead of asking "Continue with …?" (`accountToOffer`, #1385). By itself
    /// cmds switches only to the first free account: when that one was passed over, the person is asked.
    func offerAccountSwitch(_ pane: Pane, from: String?, notify: Bool = true, announceAuto: Bool = true, now: Date = Date(),
                            reads: ClaudeSessionOwner.Reads = .init()) {
        let session = switchableSession(pane)
        let (target, problem, skippedOthers) = accountToOffer(pane, session: session, from: from, now: now, reads: reads)
        if let target { readConfigDifferences(from: from, to: target) }
        var change = AccountSwitch(from: from, to: target?.name, session: session, phase: .offered(problem: problem))
        change.skippedOthers = skippedOthers
        change.bar = LimitBar(since: now)
        // Made again in place of the one shown: what decides its end goes along.
        if !notify, let old = pane.accountSwitch, !old.isBusy {
            var shown = old.bar
            shown.isWayBack = old.isWayBack
            change.bar = shown.madeAgain(sameAccount: old.from == from, now: now)
        }
        let fromName = AccountSwitch.displayName(from)
        if problem == nil, !skippedOthers, notify, claudeAccounts.autoSwitch, let target {
            change.phase = .waitingForIdle
            change.automatic = true
            pane.accountSwitch = change
            updateResumeBanner(pane)
            startAccountSwitchTimer()
            if announceAuto { announceAutoSwitch(pane, from: from, to: target.name) }
            return
        }
        pane.accountSwitch = change
        updateResumeBanner(pane)
        guard notify else { return }
        let body: String
        if let problem {
            body = String(localized: "“\(fromName)” hit its limit. \(problem.localized)")
        } else {
            body = String(localized: "“\(fromName)” hit its limit. Continue with “\(target?.name ?? "")”?")
        }
        let category: String?
        if problem == nil {
            category = Self.accountNotificationCategory
        } else {
            category = continueAtResetTime(pane) != nil ? Self.accountLimitLaterCategory : nil
        }
        raiseAttention(pane: pane, title: Self.accountLimitTitle, body: body, category: category,
                       account: problem == nil ? target?.name : nil, level: .warning)
    }

    /// The input box holds typed text, or a numbered choice is on screen.
    static func holdsPersonsInput(_ terminal: TerminalSurface) -> Bool {
        let screen = terminal.visibleText()
        if ScheduleRunTiming.showsChoice(screen: screen) { return true }
        let box = terminal.visibleStyledRows().map { AgentInputBox.state(rows: $0.map(\.text), runs: $0.map(\.runs)) }
            ?? AgentInputBox.state(rows: screen.components(separatedBy: "\n"))
        return box == .typed
    }

    private func announceAutoSwitch(_ pane: Pane, from: String?, to target: String) {
        raiseAttention(pane: pane, title: Self.accountLimitTitle,
                       body: String(localized: "“\(AccountSwitch.displayName(from))” hit its limit. Continuing with “\(target)” once Claude Code is idle."))
    }

    /// Every pane on an account moves together (#858, account-switch-detail.md section 7): `pane` hit the limit of
    /// `from` and its automatic switch started; the other local panes running Claude Code on `from` (or an account
    /// signed in to the same Claude account) move too, each once it is idle. A pane that cannot move keeps an offer
    /// that says why. One notification tells all of it (the limited pane's own one included).
    func moveOtherPanes(on from: String, with pane: Pane, now: Date = Date()) {
        let limited = Set(([from] + accountsSharingSignIn(with: from).map(\.name)).map { $0.lowercased() })
        var moving: [Pane] = []
        var stuck: [(pane: Pane, problem: AccountSwitchProblem)] = []
        let reads = ClaudeSessionOwner.Reads()
        for other in workspaces.flatMap(\.orderedPanes) where other !== pane {
            // The account its Claude Code reported (not the default-folder guess), and Claude Code itself running on
            // the terminal (not Codex or another program in a pane that once ran Claude Code).
            // Not a local model's agent (#1121): it is on no account.
            guard other.kind == .terminal, other.ssh == nil, other.localModel == nil, !other.isClosing,
                  other.accountSwitch?.isBusy != true,
                  let account = other.claudeAccount, limited.contains(account.lowercased()),
                  let terminal = other.terminal, let group = terminal.foregroundProcessGroupID,
                  // Late (#1301): what the pane's agent last reported counts, so it is not left behind.
                  PaneProcessProbe.claudeOnTerminalInTime(of: group) ?? (other.agentUsage?.agent == .claude) else { continue }
            let session = switchableSession(other)
            // The limited pane's account: free, and not signed in to the same Claude account as any of `limited`.
            let target = pane.accountSwitch?.to.flatMap { claudeAccounts.account(named: $0) }
            if let problem = switchProblem(other, session: session, from: account, target: target, byPerson: false, reads: reads) {
                stuck.append((other, problem))
                // It stays; its bar offers what works for its own session (another account, or why there is none).
                offerAccountSwitch(other, from: account, notify: false, now: now, reads: reads)
            } else if let target {
                var change = AccountSwitch(from: account, to: target.name, session: session, phase: .waitingForIdle)
                change.automatic = true
                change.together = true
                // The notice after the switch names instructions that differ between the two folders.
                readConfigDifferences(from: account, to: target)
                other.accountSwitch = change
                moving.append(other)
            }
            updateResumeBanner(other)
        }
        guard !moving.isEmpty || !stuck.isEmpty else {
            if let to = pane.accountSwitch?.to { announceAutoSwitch(pane, from: from, to: to) }
            return
        }
        if !moving.isEmpty { startAccountSwitchTimer() }
        let fromName = AccountSwitch.displayName(from)
        var parts: [String] = []
        if let to = pane.accountSwitch?.to {
            parts.append(moving.isEmpty ? String(localized: "Continuing with “\(to)” once Claude Code is idle.")
                                        : String(localized: "\(moving.count + 1) panes move to “\(to)” once idle."))
        }
        if !stuck.isEmpty {
            let list = stuck.map { "\($0.pane.id): \($0.problem.localized)" }.joined(separator: "; ")
            parts.append(String(localized: "\(stuck.count) cannot move (\(list))."))
        }
        // Sentences follow each other with a space, except in Japanese (after 「。」).
        let space = Bundle.main.preferredLocalizations.first == "ja" ? "" : " "
        raiseAttention(pane: pane, title: Self.accountLimitTitle,
                       body: ([String(localized: "“\(fromName)” hit its limit.")] + parts).joined(separator: space),
                       level: stuck.isEmpty ? .info : .warning)
    }

    /// Reads, off the main thread, which instruction items (CLAUDE.md, agents, skills, commands, output styles) differ
    /// between the two accounts' folders; kept for the switch's notice. Read only, and once for the panes of one round.
    func readConfigDifferences(from: String?, to target: ClaudeAccount) {
        let key = "\(from ?? "")→\(target.name)"
        guard accountConfigReading.insert(key).inserted else { return }
        let source = from.flatMap { name in claudeAccounts.accounts.first { $0.hasName(name) } }
            ?? ClaudeAccount(name: "claude", configDir: "~/.claude")
        let accounts: [(name: String, folder: String)] = [(source.name, ClaudeAccounts.expandedPath(source.configDir)),
                                                          (target.name, ClaudeAccounts.expandedPath(target.configDir))]
        Task { @MainActor [weak self] in
            let items = await Task.detached(priority: .utility) {
                // A folder too large to compare is not known to differ: left to the command.
                ConfigCheck.compare(accounts: accounts).filter { $0.state != .tooLarge }.filter { finding in
                    // Instructions only: settings and plugins (installed paths differ per folder) are left to the command.
                    ConfigCheck.claudeItems.first { $0.path == finding.item }.map { $0.kind != .settings && $0.path != "plugins" } ?? false
                }.map(\.item)
            }.value
            self?.accountConfigReading.remove(key)
            self?.accountConfigWarnings[key] = items
        }
    }

    /// The title of the notifications about a limit.
    private static var accountLimitTitle: String { String(localized: "Claude account limit") }

    /// The account whose limit the pane is about: the one a switch started from, else the pane's current account.
    func limitedAccount(of pane: Pane) -> String? {
        pane.accountSwitch?.from ?? currentAccount(of: pane)
    }

    /// The Claude Code session to continue: the one seen in the pane now, else the one an earlier offer kept (Claude
    /// Code may have exited since), else one offered for resuming.
    func switchableSession(_ pane: Pane) -> AgentSession? {
        if let session = pane.agentSession, session.agent == .claude { return session }
        if let session = pane.accountSwitch?.session { return session }
        if let offer = pane.resumeOffer, offer.agent == .claude { return offer }
        return nil
    }

    /// The account to offer for the pane's session, or to switch it to without a name: the next free one after `from` it
    /// moves to without a problem, Claude Code's account question included; else the next free one and why not
    /// (`ClaudeAccounts.toOffer`). Never one signed in to the same Claude account as `from`: that has the same limit.
    private func accountToOffer(_ pane: Pane, session: AgentSession?, from: String?, now: Date, reads: ClaudeSessionOwner.Reads)
        -> (account: ClaudeAccount?, problem: AccountSwitchProblem?, skippedOthers: Bool) {
        let source = from.flatMap { claudeAccounts.account(named: $0) }
        let usable: (ClaudeAccount) -> Bool = { account in
            ClaudeAccounts.configDirExists(account) && source.map { reads.sameSignIn($0, account) } != true
        }
        let paneProblem = paneSwitchProblem(pane, session: session)
        guard paneProblem == nil, let session else {
            return (ClaudeAccounts.next(after: from, in: claudeAccounts.accounts, now: now, usable: usable), paneProblem ?? .noSession, false)
        }
        let offer = ClaudeAccounts.toOffer(after: from, in: claudeAccounts.accounts, now: now, usable: usable) { account -> ClaudeAccounts.Fit<AccountSwitchProblem> in
            if reads.leavesConversation(session, configDir: account.configDir) { return .problem(.notShared(account: account.name)) }
            switch reads.resume(session, configDir: account.configDir) {
            case .continues: return .works
            case .asks: return .problem(.ownerQuestion(account: account.name))
            case .unknownLogin: return .unknownLogin
            }
        }
        return offer.map { ($0.account, $0.problem, $0.skippedOthers) } ?? (nil, .noOtherAccount, false)
    }

    private func switchProblem(_ pane: Pane, session: AgentSession?, from: String?, target: ClaudeAccount?,
                               byPerson: Bool, reads: ClaudeSessionOwner.Reads = .init()) -> AccountSwitchProblem? {
        if let problem = paneSwitchProblem(pane, session: session) { return problem }
        guard let session else { return .noSession }
        guard let target else { return .noOtherAccount }
        guard ClaudeAccounts.configDirExists(target) else { return .notSignedIn(account: target.name) }
        if let source = from.flatMap({ claudeAccounts.account(named: $0) }), reads.sameSignIn(source, target) {
            return .sameSignIn(account: target.name)
        }
        // Not reachable from the target: sessions are not shared, unless the session has no conversation yet (never
        // prompted, so Claude Code wrote no transcript): then nothing is lost and Claude Code starts anew under the
        // target (`AgentResume.typedCommand`).
        if reads.leavesConversation(session, configDir: target.configDir) { return .notShared(account: target.name) }
        // Resumed under `target`, Claude Code would stop at "This session belongs to another account". An unknown login
        // is no reason to refuse: an API key has none.
        if !byPerson, reads.resume(session, configDir: target.configDir) == .asks { return .ownerQuestion(account: target.name) }
        return nil
    }

    /// Why the pane's session cannot move to any account.
    private func paneSwitchProblem(_ pane: Pane, session: AgentSession?) -> AccountSwitchProblem? {
        guard pane.ssh == nil else { return .notLocal }
        // A local model's agent (#1121): its conversation must never be resumed on an account.
        guard pane.localModel == nil else { return .localModel }
        // A Claude Code that does not report: the session cmds knows (if any) is not the one running (#360).
        if let silent = silentClaude(in: pane) {
            return .notReporting(configDir: (silent.configDir as NSString).abbreviatingWithTildeInPath)
        }
        guard let session, session.host == nil else { return .noSession }
        return nil
    }

    /// Why the pane's session cannot move to `name` now (the sidebar's account menu, before it asks): nil when it can.
    func accountSwitchProblem(_ pane: Pane, to name: String) -> AccountSwitchProblem? {
        switchProblem(pane, session: switchableSession(pane), from: limitedAccount(of: pane),
                      target: claudeAccounts.account(named: name), byPerson: true)
    }

    // MARK: Switching

    /// `account.switch` / the banner / the notification: continue the pane's session with `to` (default: the next
    /// free account) once Claude Code is idle. Returns the account.
    @discardableResult
    func requestAccountSwitch(paneID: String?, to name: String?, byPerson: Bool = false) throws -> String {
        let pane = try resolvePane(paneID)
        guard pane.kind == .terminal else { throw RPCError.invalidParams("pane \(pane.id) is not a terminal") }
        let from = limitedAccount(of: pane)
        let session = switchableSession(pane)
        let reads = ClaudeSessionOwner.Reads()
        var target: ClaudeAccount?
        var skippedOthers = false
        if let name {
            target = try account(named: name)
            if target?.name == from, from != nil {
                // Staying on the account it uses: a switch that still waits for Claude Code to be idle is dropped,
                // as the banner's Cancel does (asking for the current account used to keep it waiting).
                if let change = pane.accountSwitch, case .waitingForIdle = change.phase {
                    dismissAccountSwitch(pane)
                    return from ?? name
                }
                throw RPCError.invalidParams("pane \(pane.id) already uses \(name)")
            }
        }
        // Resuming: Claude Code (or its account question) is the person's until the session is back (#858).
        if pane.accountSwitch?.isResuming == true {
            throw RPCError.invalidParams("pane \(pane.id) is resuming its session under \(pane.accountSwitch?.to ?? "another account"): answer Claude Code in the pane, or cancel the switch first")
        }
        let problem: AccountSwitchProblem?
        if name == nil {
            // The account a limit's offer names. Without one that works there is nothing to choose, also for a person:
            // answering Claude Code's account question is a choice of the account by name.
            (target, problem, skippedOthers) = accountToOffer(pane, session: session, from: from, now: Date(), reads: reads)
        } else {
            problem = switchProblem(pane, session: session, from: from, target: target, byPerson: byPerson, reads: reads)
        }
        if let problem { throw RPCError.invalidParams(problem.english) }
        guard let target else { throw RPCError.invalidParams(AccountSwitchProblem.noOtherAccount.english) }
        if pane.accountSwitch?.isInProgress == true, pane.accountSwitch?.to == target.name {
            // Chosen again by the person: theirs now, not held for a draft or a choice as a pane moved with another.
            if byPerson {
                pane.accountSwitch?.byPerson = true
                pane.accountSwitch?.together = false
            }
            return target.name
        }
        // A press on the way back must not forget that it is one, should the switch stop again (#1434).
        let isWayBack = pane.accountSwitch?.isWayBack ?? false
        pane.accountSwitch = AccountSwitch(from: from, to: target.name, session: session, phase: .waitingForIdle)
        pane.accountSwitch?.bar.isWayBack = isWayBack
        pane.accountSwitch?.byPerson = byPerson
        pane.accountSwitch?.skippedOthers = skippedOthers
        updateResumeBanner(pane)
        startAccountSwitchTimer()
        return target.name
    }

    /// The banner's Continue and the notification's action: the account it named (`named`). When that is not the one
    /// offered now (an older notification), or it cannot be used any more (it hit its limit meanwhile, sessions are not
    /// shared…), the offer is worked out again and shown instead: a press never moves to an account it did not name.
    func continueAccountSwitch(_ pane: Pane, named: String?) {
        // Resuming: Claude Code is the person's until the session is back (#858).
        // Quitting: an offer in place of the switch would leave the session quit (#1389).
        guard let change = pane.accountSwitch, !change.isResuming, change.phase != .quitting else { return }
        guard let named, named == change.to else {
            // A switch under way goes on: its bar names the account and has Cancel.
            if !change.isInProgress { offerAccountSwitch(pane, from: change.from, notify: false) }
            return
        }
        if let name = change.to, let target = claudeAccounts.account(named: name),
           target.isLimited() || target.signInFailed() {
            return offerAccountSwitch(pane, from: change.from, notify: false)
        }
        // An older notification's button: the offer became "it would ask, choose the account yourself" since. A click on
        // "Continue with Next Account" is not that choice.
        if case .offered(.ownerQuestion?) = change.phase {
            return offerAccountSwitch(pane, from: change.from, notify: false)
        }
        // Offered because it worked, and since then signed in to another Claude account, or (chosen in place of another
        // account) signed out.
        if let session = switchableSession(pane), let target = claudeAccounts.account(named: named) {
            switch ClaudeSessionOwner.afterPress(change.pressed, resume: ClaudeSessionOwner.Reads().resume(session, configDir: target.configDir),
                                                 skippedOthers: change.skippedOthers) {
            case .goesOn: break
            case .offersAgain: return offerAccountSwitch(pane, from: change.from, notify: false)
            case .leaves: return
            }
        }
        do {
            try requestAccountSwitch(paneID: pane.id, to: named, byPerson: true)
        } catch {
            offerAccountSwitch(pane, from: change.from, notify: false)
        }
    }

    /// `account.switch_cancel` (`cmds accounts switch --cancel`): drops the switch of `paneID`, or with `all` of every
    /// pane (but those already quitting or resuming), as the banner's Cancel does. Returns the panes whose switch was dropped.
    func cancelAccountSwitches(paneID: String?, all: Bool) throws -> [String] {
        let panes = all ? workspaces.flatMap(\.orderedPanes) : [try resolvePane(paneID)]
        var cancelled: [String] = []
        for pane in panes {
            guard let change = pane.accountSwitch else { continue }
            // Quitting or resuming: Claude Code is already being quit, or is starting (or asking) under the new
            // account; only the pane's own Cancel (or `--pane`) drops those, never a sweep over every pane.
            if all, change.phase == .quitting || change.isResuming { continue }
            dismissAccountSwitch(pane)
            cancelled.append(pane.id)
        }
        return cancelled
    }

    /// Dismiss / Cancel: nothing more is sent to the pane.
    func dismissAccountSwitch(_ pane: Pane) {
        guard pane.accountSwitch != nil else { return }
        pane.accountSwitch = nil
        updateResumeBanner(pane)
        scheduleSave()  // a cancelled resuming phase is not restored
    }

    func startAccountSwitchTimer() {
        guard accountSwitchTimer == nil else { return }
        let timer = Timer(timeInterval: ClaudeAccountSwitchTiming.tickInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.accountSwitchTick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        accountSwitchTimer = timer
    }

    /// Moves every switch in progress on; stops the timer when there is none.
    private func accountSwitchTick(now: Date = Date()) {
        var active = false
        for pane in workspaces.flatMap(\.orderedPanes) {
            if let change = pane.accountSwitch, change.isResuming {
                active = true
                watchResuming(pane, change, now: now)
                continue
            }
            guard var change = pane.accountSwitch, change.isInProgress else { continue }
            active = true
            guard change.late.due(at: now) else { continue }
            guard !pane.isClosing, let terminal = pane.terminal, let group = terminal.foregroundProcessGroupID else { continue }
            let (foreground, agentThere, late) = PaneProcessProbe.shellIsBack(group)
            let lateFor = change.late.update(late: late, at: now)
            pane.accountSwitch = change
            if foreground == .shell, agentThere == false {
                finishAccountSwitch(pane, change, now: now)
            } else if change.phase == .waitingForIdle {
                quitWhenIdle(pane, change, terminal: terminal, foreground: foreground, now: now)
            } else if change.phase == .quitting {
                keepQuitting(pane, change, terminal: terminal, agentInForeground: foreground == .agent,
                             lateFor: lateFor, now: now)
            }
        }
        if !active {
            accountSwitchTimer?.invalidate()
            accountSwitchTimer = nil
        }
    }

    /// `resuming` (#858): nothing is typed; the banner follows Claude Code's account question, which only the person
    /// answers. Ends when the session (or a copy) is back, when Claude Code exits (Exit, Change login: the resume is
    /// offered again) or after a day.
    private func watchResuming(_ pane: Pane, _ change: AccountSwitch, now: Date) {
        guard case .resuming(let since) = change.phase else { return }
        var change = change
        func offerAgain(_ problem: AccountSwitchProblem) {
            change.phase = .offered(problem: problem)
            change.questionShown = false
            change.agentSeen = false
            pane.accountSwitch = change
            updateResumeBanner(pane)
            scheduleSave()
            // This tells the end of the resume: not `watchResumes` as well, and not behind its question.
            if let mark = pane.resumeWatchMark, pane.attentionKind == .question, pane.attentionDate == mark { clearAttention(pane) }
            pane.resumeWatch = nil
            pane.resumeWatchMark = nil
            raiseAttention(pane: pane, title: Self.accountLimitTitle, body: problem.localized, level: .warning)
        }
        if now.timeIntervalSince(since) >= ClaudeAccountSwitchTiming.resumingLimit { return offerAgain(.resumeDidNotComeBack) }
        if let last = change.lastLookAt, now.timeIntervalSince(last) < ClaudeAccountSwitchTiming.resumingCheckInterval { return }
        guard change.late.due(at: now) else { return }
        change.lastLookAt = now
        pane.accountSwitch = change
        guard !pane.isClosing, let terminal = pane.terminal, let group = terminal.foregroundProcessGroupID else { return }
        let (foreground, agentThere, late) = PaneProcessProbe.shellIsBack(
            group, asksForAgent: change.agentSeen && pane.resumeOffer == nil)
        _ = change.late.update(late: late, at: now)
        pane.accountSwitch = change
        // Not known now (#1312): the question, and since when Claude Code has been quiet, stay as last seen.
        if late { return }
        if foreground == .agent { change.agentSeen = true }
        // The resume typed, Claude Code ran and the shell is back: it exited before continuing.
        if foreground == .shell, change.agentSeen, pane.resumeOffer == nil, agentThere == false {
            return offerAgain(.resumeDeclined)
        }
        let question = foreground == .agent && ClaudeSessionOwner.accountQuestionShown(screen: terminal.visibleText())
        if question {
            // A copy made once it is answered is followed for a while after (`SessionLineage.questionGrace`).
            pane.lineageWatchUntil = now.addingTimeInterval(SessionLineage.questionGrace)
        }
        // Claude Code runs without the question and never reports (its account has no cmds status line, or the copy
        // was not recognized): after a while the switch is over, quietly; nothing is held for it any longer.
        // The question about the folder's trust waits for the person too (#1345).
        let waits = question || ScheduleRunTiming.showsChoice(screen: terminal.visibleText())
        change.quietSince = foreground == .agent && !waits ? (change.quietSince ?? now) : nil
        if let quiet = change.quietSince, now.timeIntervalSince(quiet) >= ClaudeAccountSwitchTiming.resumingQuietLimit {
            pane.accountSwitch = nil
            updateResumeBanner(pane)
            scheduleSave()
            return
        }
        let changed = question != change.questionShown
        change.questionShown = question
        pane.accountSwitch = change
        if changed { updateResumeBanner(pane) }
        // Back already (reported while the question still showed).
        if !question, let id = pane.agentUsage?.sessionID { endResumingIfBack(pane, sessionID: id) }
    }

    /// `waitingForIdle`: never mid-turn. Once Claude Code is idle (and its background commands ended, or the wait is
    /// over), the first double Ctrl-C.
    private func quitWhenIdle(_ pane: Pane, _ change: AccountSwitch, terminal: TerminalSurface,
                              foreground: PaneForeground, now: Date) {
        var change = change
        let observation = pane.inputObservation(terminal, screen: terminal.visibleText(), foreground: foreground,
                                                stability: &change.screen, now: now)
        guard PaneReadiness.isAgentIdle(observation) else {
            pane.accountSwitch = change
            return
        }
        // Moved with another pane (#858): the person may not have seen this one stop, so a draft in its input box or
        // a choice on screen (a permission prompt, a question) is never cleared by the Ctrl-C; it waits.
        if change.together, Self.holdsPersonsInput(terminal) {
            pane.accountSwitch = change
            return
        }
        // Waiting for background commands: look again only now and then (Switch Now: at once). The checks below read
        // folders and processes.
        if change.backgroundSince != nil, !change.switchNow, let last = change.lastBackgroundProbe,
           now.timeIntervalSince(last) < ClaudeBackgroundCommands.probeInterval {
            pane.accountSwitch = change
            return
        }
        // A first prompt sent while waiting wrote the transcript under the old account: if the target cannot reach
        // it, stop here, with Claude Code still running (#724).
        let reads = ClaudeSessionOwner.Reads()
        if let session = change.session, let target = change.to.flatMap({ claudeAccounts.account(named: $0) }),
           reads.leavesConversation(session, configDir: target.configDir) {
            stopAccountSwitch(pane, change, problem: .notShared(account: target.name))
            return
        }
        // Background commands the agent started would end with it: wait for them, up to the limit or "Switch Now".
        // Time Claude Code spends busy meanwhile counts toward the limit.
        let running = terminal.foregroundProcessGroupID.map { PaneProcessProbe.backgroundCommands(onTerminalOf: $0) } ?? []
        change.lastBackgroundProbe = now
        if !running.isEmpty, !change.switchNow,
           now.timeIntervalSince(change.backgroundSince ?? now) < ClaudeBackgroundCommands.waitLimit {
            let changed = change.backgroundSince == nil || change.backgroundCount != running.count
            change.backgroundSince = change.backgroundSince ?? now
            change.backgroundCount = running.count
            pane.accountSwitch = change
            if changed { updateResumeBanner(pane) }
            return
        }
        change.stopped = running
        // After a wait the accounts may have changed: as `continueAccountSwitch` does, a target that cannot take the
        // session any more is not quit for, and an automatic switch whose account is free again is dropped.
        if change.backgroundSince != nil {
            if change.automatic, !change.switchNow, let from = change.from,
               let source = claudeAccounts.account(named: from), !source.isLimited(at: now) {
                return dismissAccountSwitch(pane)
            }
            if let name = change.to, let target = claudeAccounts.account(named: name),
               target.isLimited(at: now) || target.signInFailed(at: now) {
                offerAccountSwitch(pane, from: change.from, notify: change.automatic, now: now)
                // Switching automatically to the next account: the time waited so far still counts.
                if var next = pane.accountSwitch, next.phase == .waitingForIdle {
                    next.backgroundSince = change.backgroundSince
                    next.backgroundCount = change.backgroundCount
                    pane.accountSwitch = next
                    updateResumeBanner(pane)
                }
                return
            }
        }
        // Nobody asked for it in person: a session Claude Code would stop at its account question is not quit for it
        // (it would wait there unanswered, #1044). Read once, just before the quit: the session running now (it may
        // have been given its first prompt, or another session resumed, since the switch was asked for).
        if !change.byPerson, let session = switchableSession(pane) ?? change.session,
           let target = change.to.flatMap({ claudeAccounts.account(named: $0) }) {
            switch reads.resume(session, configDir: target.configDir) {
            case .asks:
                stopAccountSwitch(pane, change, problem: .ownerQuestion(account: target.name))
                return
            case .unknownLogin where change.skippedOthers:
                // Chosen by `cmds accounts switch` in place of another account because it worked, and signed out since.
                stopAccountSwitch(pane, change, problem: .notSignedIn(account: target.name))
                return
            case .unknownLogin, .continues:
                break
            }
        }
        terminal.sendText(ClaudeAccountSwitchTiming.quit)
        change.phase = .quitting
        change.quitAttempts = 1
        change.lastQuitAt = now
        pane.accountSwitch = change
        updateResumeBanner(pane)
    }

    /// A switch in progress cannot go on: the banner offers the problem again, and the person is told (it may have
    /// started automatically while nobody watched).
    private func stopAccountSwitch(_ pane: Pane, _ change: AccountSwitch, problem: AccountSwitchProblem) {
        pane.accountSwitch = change.stopped(by: problem)
        updateResumeBanner(pane)
        raiseAttention(pane: pane, title: Self.accountLimitTitle, body: problem.localized + Self.stoppedText(change),
                       level: .warning)
    }

    /// " Its background commands may have been stopped: …" when Claude Code was quit with some running (the continue
    /// note names them only when the switch goes through); else "".
    private static func stoppedText(_ change: AccountSwitch) -> String {
        guard !change.stopped.isEmpty else { return "" }
        let named = change.stopped.prefix(3).joined(separator: ", ") + (change.stopped.count > 3 ? ", …" : "")
        return " " + String(localized: "Its background commands may have been stopped: \(named).")
    }

    /// `quitting`: another double Ctrl-C now and then until the shell is back, or give up and say so.
    private func keepQuitting(_ pane: Pane, _ change: AccountSwitch, terminal: TerminalSurface, agentInForeground: Bool,
                              lateFor: TimeInterval?, now: Date) {
        var change = change
        let sinceLast = now.timeIntervalSince(change.lastQuitAt ?? now)
        switch ClaudeAccountSwitchTiming.quitStep(attempts: change.quitAttempts, sinceLast: sinceLast,
                                                  agentInForeground: agentInForeground, lateFor: lateFor) {
        case .wait:
            return
        case .retry:
            terminal.sendText(ClaudeAccountSwitchTiming.quit)
            change.quitAttempts += 1
            change.lastQuitAt = now
            pane.accountSwitch = change
        case .giveUp:
            let problem = lateFor == nil ? AccountSwitchProblem.didNotQuit : .quitUnknown
            pane.accountSwitch = change.stopped(by: problem, now: now)
            updateResumeBanner(pane)
            raiseAttention(pane: pane, title: Self.accountLimitTitle, body: problem.localized,
                           level: .warning)
        }
    }

    /// Claude Code has exited: hand the session to the resume machinery under the new account.
    func finishAccountSwitch(_ pane: Pane, _ change: AccountSwitch, now: Date) {
        func fail(_ problem: AccountSwitchProblem) {
            pane.accountSwitch = change.stopped(by: problem, now: now)
            updateResumeBanner(pane)
            // Nobody is told otherwise that Claude Code's background commands were cut off.
            if !change.stopped.isEmpty {
                raiseAttention(pane: pane, title: Self.accountLimitTitle,
                               body: problem.localized + Self.stoppedText(change), level: .warning)
            }
        }
        guard let name = change.to, let target = claudeAccounts.account(named: name) else { return fail(.noOtherAccount) }
        guard var session = change.session else { return fail(.noSession) }
        // Checked again now (#724; `quitWhenIdle` checks before quitting, this catches a prompt sent in between):
        // starting anew under an account that cannot reach the transcript would leave the conversation behind.
        // Claude Code has quit: its session stays offered for resuming under the old account.
        if ClaudeSessionOwner.Reads().leavesConversation(session, configDir: target.configDir) {
            pane.agentSession = session
            pane.resumeOffer = session
            return stopAccountSwitch(pane, change, problem: .notShared(account: target.name))
        }
        session.account = target.name
        session.configDir = ClaudeAccounts.expandedPath(target.configDir)
        session.lastSeen = now
        guard AgentResume.command(for: session) != nil else { return fail(.noSession) }
        // Resuming until the session or its copy is back (#858): saved, so a restart resumes it here again.
        var resuming = AccountSwitch(from: change.from, to: target.name, session: session, phase: .resuming(since: now))
        resuming.automatic = change.automatic
        pane.accountSwitch = resuming
        carryLimitLines(pane, from: change.from, now: now)
        // The agent is gone (as when its process is seen exiting).
        pane.agentUsage = nil
        pane.agentSource = nil
        pane.agentSignals.hasUsage = false
        pane.agentSignals.endedAt = now
        dropSubagents(of: pane)
        pane.claudeAccount = target.name
        pane.agentSession = session
        pane.resumeOffer = session
        pane.resumeRequestedAt = now
        updateAgentActivity(pane, now: now, emitChange: false)
        updateResumeBanner(pane)
        startResumeTimerIfNeeded()
        scheduleSave()
        emit(.pane(workspaceID: pane.workspaceID, paneID: pane.id))
        let from = AccountSwitch.displayName(change.from)
        // The resumed Claude Code waits at its prompt: tell it to go on (and to create its scheduled jobs again).
        prepareResumeNote(pane, session: session, reason: .accountSwitch(from: from, to: target.name), cutOff: true,
                          stopped: change.stopped)
        var body = String(localized: "Continuing the session with “\(target.name)” (was “\(from)”).")
        // Used once: a later switch between the same accounts reads the folders again when it is offered.
        if let items = accountConfigWarnings.removeValue(forKey: "\(change.from ?? "")→\(target.name)"), !items.isEmpty {
            let named = items.prefix(3).joined(separator: ", ")
            body += " " + String(localized: "Its instructions differ (\(named)): cmds accounts check-config shows them.")
        }
        raiseAttention(pane: pane, title: String(localized: "Claude account switched"), body: body)
        if change.automatic {
            NotificationCenter.default.post(name: Self.agentAccountSwitched, object: nil,
                                            userInfo: ["pane": pane.id, "account": target.name])
        }
    }

    // MARK: Banner

    /// Shows the pane's account banner; false when it has none (the resume banner may show instead).
    func showAccountBanner(_ pane: Pane) -> Bool {
        guard let change = pane.accountSwitch else { return false }
        let from = AccountSwitch.displayName(change.from)
        let reset = change.from.flatMap { claudeAccounts.account(named: $0)?.limit }.map(Self.localizedReset)
        let lead = reset.map { String(localized: "“\(from)” hit its limit (\($0)).") } ?? String(localized: "“\(from)” hit its limit.")
        let banner: AccountSwitchBannerView
        switch change.phase {
        case .offered(let problem?) where problem.offersResume:
            banner = AccountSwitchBannerView(state: .offered(text: "\(lead) \(problem.localized)", target: change.to ?? ""))
        case .offered(let problem?):
            let later = problem.waitsForReset ? continueAtResetTime(pane).map { $0.formatted(date: .omitted, time: .shortened) } : nil
            banner = AccountSwitchBannerView(state: .problem(text: "\(lead) \(problem.localized)", canShare: problem.needsSharing, carriesOn: canCarryOn(change),
                                                             continueAt: later))
        case .offered(nil):
            banner = AccountSwitchBannerView(state: .offered(text: lead, target: change.to ?? ""))
        case .waitingForIdle where change.backgroundSince != nil && !change.switchNow:
            let minutes = Int(ClaudeBackgroundCommands.waitLimit / 60)
            banner = AccountSwitchBannerView(state: .waitingForCommands(text: String(localized: "Switching to “\(change.to ?? "")” when background commands end (\(change.backgroundCount) running, up to \(minutes) min)…")))
        case .waitingForIdle:
            banner = AccountSwitchBannerView(state: .switching(text: String(localized: "Switching to “\(change.to ?? "")” once Claude Code is idle…")))
        case .quitting:
            banner = AccountSwitchBannerView(state: .switching(text: String(localized: "Switching to “\(change.to ?? "")”: quitting Claude Code…")))
        case .resuming:
            // No button that sends keys: the account question is the person's (#858).
            banner = AccountSwitchBannerView(state: .switching(text: change.questionShown
                ? String(localized: "Continuing with “\(change.to ?? "")”: answer Claude Code’s question in the pane.")
                : String(localized: "Continuing with “\(change.to ?? "")”: waiting for Claude Code…")))
        }
        banner.onSwitch = { [weak self, weak pane] in
            guard let self, let pane else { return }
            self.continueAccountSwitch(pane, named: change.to)
        }
        banner.onSwitchNow = { [weak self, weak pane] in
            guard let self, let pane, var change = pane.accountSwitch, change.phase == .waitingForIdle else { return }
            change.switchNow = true
            change.byPerson = true  // a click: the person is there for Claude Code's account question
            pane.accountSwitch = change
            self.updateResumeBanner(pane)
        }
        banner.onContinueLater = { [weak self, weak pane] in
            guard let self, let pane else { return }
            self.continueWhenLimitResets(pane)
        }
        banner.onCarryOn = { [weak self, weak pane] in
            guard let self, let pane else { return }
            self.openCarryOn(pane)
        }
        banner.onDismiss = { [weak self, weak pane] in
            guard let self, let pane else { return }
            self.dismissAccountSwitch(pane)
        }
        banner.onSettings = {
            ClaudeAccountsWindowController.shared.showWindow(nil)
        }
        pane.container.setBanner(banner)
        return true
    }

    /// `resets 15:00` / `resets Fri 09:00`, marked when estimated.
    static func localizedReset(_ limit: ClaudeAccountLimit) -> String {
        let sameDay = Calendar.current.isDate(limit.resetsAt, inSameDayAs: Date())
        let time = sameDay ? limit.resetsAt.formatted(date: .omitted, time: .shortened)
            : limit.resetsAt.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())
        return limit.estimated ? String(localized: "resets around \(time)") : String(localized: "resets \(time)")
    }
}
