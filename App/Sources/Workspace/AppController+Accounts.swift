import AppKit
import CmdsCore

/// Several Claude Code accounts of the user (docs/guide/ai-agents.md "Several Claude accounts").
///
/// - Accounts: names and config directories (`ClaudeAccountSettings`, saved in `claude-accounts.json` in the support
///   directory). A pane created with an account gets its `CLAUDE_CONFIG_DIR`; `cmds hook claude-status` reports the
///   `CLAUDE_CONFIG_DIR` Claude Code actually runs with, which names the pane's account.
/// - Limits: every metadata scan (2 s) reads the screen of local panes running Claude Code for a limit message
///   (`ClaudeLimitDetector`); status-line windows at 100 % count too. The account's reset time is recorded.
/// - Switching (AppController+AccountSwitch): offered in the pane (banner, notification with an action), or started
///   by itself with `autoSwitch`. Once Claude Code is idle at its prompt it gets Ctrl-C (twice, as Claude Code asks);
///   when the shell is back the session is handed to the resume machinery (AppController+AgentSessions) as
///   `env CLAUDE_CONFIG_DIR='<next>' claude --resume <id>`. Only when the transcript is reachable from the next
///   account (`ClaudeSessionSharing`), never mid-turn, never in SSH panes.
extension AppController {
    static let accountsDidChange = Notification.Name("cmdsClaudeAccountsDidChange")
    /// A pane's agent hit its usage limit (not a rate limit) while working in the last minutes (not a line of a
    /// transcript resumed at launch): Claude Code once per limit line or status-line reset (#612), Codex when its
    /// account's limit reaches 100 % (#620). `userInfo` `panes` (their IDs, hit together), `resetsAt` (a Date, when
    /// known). For the assistant's announcement.
    static let agentLimitHit = Notification.Name("cmdsAgentLimitHit")
    /// cmds moved a pane's Claude Code session to another account by itself (Switch automatically) and it goes on
    /// there: `userInfo` `pane` (its ID), `account` (the account's name). For the assistant (#623).
    static let agentAccountSwitched = Notification.Name("cmdsAgentAccountSwitched")
    /// A limit counts as just hit when the agent worked this recently.
    static let limitHitRecentWork: TimeInterval = 5 * 60
    /// The same limit line of an account in a pane is handled once until its limit ends, at least this long; then
    /// only once Claude Code shows another one (`SeenLimitLines`).
    static let limitLineMemory = ClaudeLimitDetector.sessionWindow
    /// JSON-RPC "internal error": sharing failed on the Mac, not because of the request.
    private static let internalErrorCode = -32603

    // MARK: Accounts (account.*)

    /// Set when `claude-accounts.json` could not be read and could not be moved aside: saving would overwrite it (#46).
    private static var claudeAccountsSaveBlocked = false

    /// The accounts in `claude-accounts.json`. A damaged file is moved aside (kept) and reported, and cmds starts
    /// without accounts; one that cannot be read stays in place and is never saved over this run (#46).
    static func loadClaudeAccounts() -> ClaudeAccountSettings {
        let loaded = ClaudeAccountStore.load(from: ClaudeAccountStore.url())
        if let error = loaded.error {
            if let moved = loaded.movedAside {
                NSLog("cmds: could not read Claude accounts (\(error)); moved them to \(moved.path)")
                showClaudeAccountsMovedAsideAlert(moved)
            } else {
                NSLog("cmds: could not read Claude accounts (\(error)); not saving them this run")
                claudeAccountsSaveBlocked = true
            }
        }
        return loaded.settings
    }

    private static func showClaudeAccountsMovedAsideAlert(_ moved: URL) {
        let name = moved.lastPathComponent
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.messageText = String(localized: "Claude accounts could not be read")
            alert.informativeText = String(localized: "The damaged file was kept as \(name) in the cmds support folder, and cmds started with an empty one.")
            alert.addButton(withTitle: String(localized: "OK"))
            if let window = AppController.shared.window, window.isVisible {
                alert.beginSheetModal(for: window)
            } else {
                alert.ask()
            }
        }
    }

    func saveClaudeAccounts() {
        if Self.claudeAccountsSaveBlocked {
            NSLog("cmds: not saving Claude accounts: claude-accounts.json could not be read")
        } else {
            do {
                try ClaudeAccountStore.save(claudeAccounts, to: ClaudeAccountStore.url())
            } catch {
                NSLog("cmds: could not save Claude accounts: \(error)")
            }
        }
        NotificationCenter.default.post(name: Self.accountsDidChange, object: nil)
    }

    func accountList(now: Date = Date()) -> ClaudeAccountList {
        let accounts = claudeAccounts.accounts
        var signIns: [String: String] = [:]
        for account in accounts { signIns[account.name] = ClaudeAccounts.signIn(of: account) }
        let statuses = accounts.map { account -> ClaudeAccountStatus in
            let panes = workspaces.flatMap(\.orderedPanes)
                .filter { $0.claudeAccount.map(account.hasName) ?? false }.map(\.id)
            return ClaudeAccountStatus(name: account.name, configDir: account.configDir,
                                       exists: ClaudeAccounts.configDirExists(account),
                                       limit: account.isLimited(at: now) ? account.limit : nil,
                                       sessions: ClaudeSessionSharing.link(of: account, in: accounts), panes: panes,
                                       sameSignInAs: signIns[account.name].flatMap { id in
                                           accounts.first { !$0.hasName(account.name) && signIns[$0.name] == id }?.name
                                       },
                                       needsSetup: ClaudeAccountSetup.state(of: account).map { !$0.isComplete },
                                       signInFailedAt: account.signInFailed(at: now) ? account.signInFailedAt : nil)
        }
        let missing = chromeHostMissing()
        return ClaudeAccountList(accounts: statuses, autoSwitch: claudeAccounts.autoSwitch,
                                 chromeHostMissing: missing.isEmpty ? nil : missing)
    }

    func addAccount(name: String, configDir: String) throws {
        let name = name.trimmingCharacters(in: .whitespaces)
        let configDir = configDir.trimmingCharacters(in: .whitespaces)
        if let problem = ClaudeAccounts.nameProblem(name) { throw RPCError.invalidParams(problem) }
        if let problem = ClaudeAccounts.pathProblem(configDir) { throw RPCError.invalidParams(problem) }
        guard claudeAccounts.account(named: name) == nil else { throw RPCError.invalidParams("an account named \(name) exists") }
        let expanded = ClaudeAccounts.expandedPath(configDir)
        if let other = claudeAccounts.accounts.first(where: { ClaudeAccounts.expandedPath($0.configDir) == expanded }) {
            throw RPCError.invalidParams("account \(other.name) already uses \(configDir)")
        }
        guard claudeAccounts.accounts.count < ClaudeAccounts.maxAccounts else {
            throw RPCError.invalidParams("at most \(ClaudeAccounts.maxAccounts) accounts")
        }
        claudeAccounts.accounts.append(ClaudeAccount(name: name, configDir: configDir))
        saveClaudeAccounts()
    }

    /// Removes the account from cmds only; its config directory is left as it is. Panes keep running.
    func removeAccount(name: String) throws {
        let account = try account(named: name)
        claudeAccounts.accounts.removeAll { $0.name == account.name }
        for pane in workspaces.flatMap(\.orderedPanes) where pane.accountSwitch?.to == account.name && pane.accountSwitch?.isBusy == false {
            dismissAccountSwitch(pane)
        }
        // Panes no longer show (or save) an account cmds does not know (#44). Their shells keep the config directory
        // they were started with; `cmds hook claude-status` reports it again if the account is added back.
        for pane in workspaces.flatMap(\.orderedPanes) where pane.claudeAccount.map(account.hasName) ?? false {
            pane.claudeAccount = nil
            emit(.pane(workspaceID: pane.workspaceID, paneID: pane.id))
            scheduleSave()
        }
        saveClaudeAccounts()
    }

    func moveAccount(name: String, to index: Int) throws {
        let account = try account(named: name)
        if let problem = ClaudeAccounts.positionProblem(index, count: claudeAccounts.accounts.count) {
            throw RPCError.invalidParams(problem)
        }
        claudeAccounts.accounts.removeAll { $0.name == account.name }
        claudeAccounts.accounts.insert(account, at: index)
        saveClaudeAccounts()
    }

    func setAccountAutoSwitch(_ on: Bool) {
        claudeAccounts.autoSwitch = on
        saveClaudeAccounts()
    }

    /// The other accounts signed in to the same Claude account as `name` (they share its limit); none when `name` is
    /// not one of the user's accounts or is not signed in.
    func accountsSharingSignIn(with name: String?) -> [ClaudeAccount] {
        guard let name, let account = claudeAccounts.account(named: name) else { return [] }
        return ClaudeAccounts.sameSignIn(as: account, in: claudeAccounts.accounts)
    }

    /// Set Up (the sidebar's account menu, Settings › Claude Accounts, `account.setup`): adds cmds's status line and
    /// hooks to the account's `settings.json` when missing (`ClaudeAccountSetup.apply`; the previous file is kept).
    @discardableResult
    func setUpAccount(name: String) throws -> ClaudeAccountSetup.Result {
        let account = try account(named: name)
        do {
            let result = try ClaudeAccountSetup.apply(to: account, in: claudeAccounts.accounts)
            NotificationCenter.default.post(name: Self.accountsDidChange, object: nil)
            return result
        } catch let error as ClaudeAccountSetup.SetupError {
            throw RPCError.invalidParams("account \(account.name): \(error.description)")
        } catch {
            throw RPCError(code: Self.internalErrorCode, message: "setting up \(account.name) failed: \(error)")
        }
    }

    /// The shell command that signs a config directory in (`claude auth login`), run in a workspace under the account.
    static let signInCommand = "claude auth login"

    /// Sign In (the sidebar's account menu, Settings › Claude Accounts, `account.login`): a new workspace under the
    /// account whose shell runs `claude auth login` and stays open. Claude Code creates the directory when missing.
    @discardableResult
    func signInToAccount(name: String, select: Bool = true) throws -> WorkspaceInfo {
        let account = try account(named: name)
        let shell = ProcessInfo.processInfo.environment["SHELL"].flatMap { AgentResume.quotedPath($0) != nil ? $0 : nil } ?? "/bin/zsh"
        let command = "\(shell) -lic '\(Self.signInCommand); exec \(shell) -l'"
        return createWorkspace(title: String(localized: "Sign in: \(account.name)"), command: command, account: account, select: select)
    }

    /// Forget an account's limit (the user knows it has reset, or the detection was wrong).
    func clearAccountLimit(name: String) throws {
        let account = try account(named: name)
        guard let index = claudeAccounts.accounts.firstIndex(where: { $0.name == account.name }) else { return }
        claudeAccounts.accounts[index].limit = nil
        saveClaudeAccounts()
    }

    /// `account.share` without `apply`: what sharing the session transcripts would do.
    func accountSharingPlan() -> [ClaudeSessionSharing.Step] {
        ClaudeSessionSharing.plan(claudeAccounts.accounts)
    }

    /// `account.share` with `apply`: shares the session transcripts (`ClaudeSessionSharing.apply`, which never deletes
    /// anything). Returns the steps it carried out.
    func shareAccountSessions() throws -> [ClaudeSessionSharing.Step] {
        let accounts = claudeAccounts.accounts
        let steps = ClaudeSessionSharing.plan(accounts)
        do {
            try ClaudeSessionSharing.apply(steps, accounts: accounts)
        } catch {
            NotificationCenter.default.post(name: Self.accountsDidChange, object: nil)
            throw RPCError(code: Self.internalErrorCode, message: "sharing sessions failed: \(error)")
        }
        NotificationCenter.default.post(name: Self.accountsDidChange, object: nil)
        // Offers that waited for sharing may work now; also those that name an account which would ask its question,
        // as another account may reach the session now (#1385).
        let reads = ClaudeSessionOwner.Reads()
        for pane in workspaces.flatMap(\.orderedPanes) {
            switch pane.accountSwitch?.phase {
            case .offered(.notShared?)?, .offered(.ownerQuestion?)?:
                offerAccountSwitch(pane, from: pane.accountSwitch?.from, notify: false, reads: reads)
            default:
                break
            }
        }
        return steps
    }

    func account(named name: String) throws -> ClaudeAccount {
        guard let account = claudeAccounts.account(named: name) else { throw RPCError.notFound("no account named \(name)") }
        return account
    }

    /// `--account NAME|auto` of `workspace.create` / `pane.split`.
    func resolveAccountParam(_ raw: String?) throws -> ClaudeAccount? {
        guard let raw else { return nil }
        if raw.lowercased() == ClaudeAccounts.automatic {
            guard !claudeAccounts.accounts.isEmpty else { throw RPCError.invalidParams("no accounts (cmds accounts add NAME DIR)") }
            guard let account = ClaudeAccounts.firstAvailable(in: claudeAccounts.accounts) else {
                throw RPCError.invalidParams("every account has hit its limit")
            }
            return account
        }
        return try account(named: raw)
    }

    /// The account of a pane's Claude Code: the one it was given or reported, else the account using the default
    /// config directory (a plain `claude`).
    func currentAccount(of pane: Pane) -> String? {
        pane.claudeAccount ?? ClaudeAccounts.account(forConfigDir: nil, in: claudeAccounts.accounts)?.name
    }

    // MARK: Learning a pane's account (agent.report)

    /// `configDir` as reported by `cmds hook claude-status` (its `CLAUDE_CONFIG_DIR`; "" = not set). Local panes only.
    func noteClaudeConfigDir(_ pane: Pane, configDir: String?) {
        guard let configDir, pane.ssh == nil else { return }
        let name = pane.accountLookup.name(forConfigDir: configDir, in: claudeAccounts.accounts,
                                           now: ProcessInfo.processInfo.systemUptime)
        // Claude Code runs here: a good moment to see that Claude in Chrome can reach it (throttled).
        checkChromeHostSoon()
        // An account signed in while cmds runs gets cmds' MCP server too (MCPAutoRegistration, throttled).
        MCPAutoRegistration.runSoon()
        guard name != pane.claudeAccount else { return }
        pane.claudeAccount = name
        emit(.pane(workspaceID: pane.workspaceID, paneID: pane.id))
        scheduleSave()
    }

    /// Fills in the account of a Claude Code session remembered in a local pane (resuming it uses the same account).
    func applyAccount(to session: inout AgentSession, in pane: Pane) {
        guard session.agent == .claude, pane.ssh == nil else { return }
        if let name = pane.claudeAccount, let account = claudeAccounts.account(named: name) {
            session.account = account.name
            // On every status report (#1165): expanded again only for another folder.
            let now = ProcessInfo.processInfo.systemUptime
            session.configDir = pane.accountLookup.expandedPath(account.configDir, now: now)
        } else {
            session.account = nil
            session.configDir = nil
        }
    }

    // MARK: Failed sign-ins (#797)

    /// A prompt in `pane` was answered with a failed sign-in (true) or seen working (false): notes it on the pane's
    /// account, so switches skip it until it works again.
    /// The account is the one of the session's config directory (the transcript the failure was read from), not the
    /// pane's (stale during a switch); nothing when none matches.
    func noteSignIn(failed: Bool, in pane: Pane, now: Date = Date()) {
        guard pane.ssh == nil, let dir = pane.agentSession?.configDir,
              let account = ClaudeAccounts.account(forConfigDir: dir, in: claudeAccounts.accounts),
              let index = claudeAccounts.accounts.firstIndex(where: { $0.hasName(account.name) }) else { return }
        // A prompt that worked clears it; one that worked while nothing was noted changes nothing (no save).
        guard failed || claudeAccounts.accounts[index].signInFailedAt != nil else { return }
        claudeAccounts.accounts[index].signInFailedAt = failed ? now : nil
        saveClaudeAccounts()
    }

    // MARK: Detecting limits

    /// From the metadata scan: the screens of local panes running Claude Code.
    func scanClaudeLimits(now: Date = Date()) {
        // Not a local model's agent (#1121): text on its screen says nothing about an account.
        for pane in workspaces.flatMap(\.orderedPanes) where pane.kind == .terminal && pane.ssh == nil && !pane.isClosing
            && pane.localModel == nil {
            guard pane.agentUsage?.agent == .claude || (pane.claudeAccount != nil && pane.agentActivity != .none),
                  let terminal = pane.terminal else { continue }
            // Scrolled up, the view shows old lines, not what Claude Code says now: looked at once it is back (#1216).
            if let bar = terminal.scrollbar(), bar.offset + bar.rows < bar.total { continue }
            // Read again only after Claude Code wrote to its terminal (#1158); what is done with it is the same.
            // In one read where it gives the same answers, else row by row (#1179).
            let screen = pane.limitScreenCache.value(terminal) {
                PerfProbe.measure("claudeLimits.read") {
                    guard let quick = terminal.visibleTextInOneRead() else { return terminal.visibleText() }
                    return ClaudeLimitDetector.screenToScan(quick: quick.text, rows: quick.rows) {
                        PerfProbe.measure("claudeLimits.readRows") { terminal.visibleText() }
                    }
                }
            }
            let found = PerfProbe.measure("claudeLimits.detect") { () -> ClaudeLimitHit? in
                pane.seenLimitLines.look(at: now, counts: ClaudeLimitDetector.hitCounts(screen: screen, memo: pane.limitLineMemo))
                if carriesLimitLines(pane, screen: screen) { return nil }
                return ClaudeLimitDetector.detect(screen: screen, now: now, ignoring: pane.carriedLimitLines,
                                                  memo: pane.limitLineMemo)
            }
            guard let hit = found else { continue }
            let account = currentAccount(of: pane)
            let key = SeenLimitLines.Key(.screen, account: account, line: hit.line)
            // A session cmds resumed shows its old limit lines again before it works: over, but for the newest when it
            // is about the limit the account still has (#1216).
            if let resumedAt = pane.resumedAt, !pane.agentSignals.workedSince(resumedAt) {
                let limit = account.flatMap { claudeAccounts.account(named: $0)?.limit }
                let current = limit.map { $0.isActive(at: now) && hit.shows($0) } ?? false
                let handled = pane.seenLimitLines.contains(key)
                for line in ClaudeLimitDetector.hitLines(screen: screen, memo: pane.limitLineMemo) where line != hit.line || !current {
                    let old = SeenLimitLines.Key(.screen, account: account, line: line)
                    if !pane.seenLimitLines.contains(old) { pane.seenLimitLines.insert(old, until: now) }
                }
                if !handled, !current { continue }
            }
            handleLimitHit(pane, hit, key: key, now: now)
        }
    }

    /// After a switch: until Claude Code works on a prompt under the new account, every limit line on the screen is the
    /// resumed transcript's (true: nothing to detect yet). Later, carried lines are ignored while they stay on screen.
    private func carriesLimitLines(_ pane: Pane, screen: String) -> Bool {
        if let since = pane.holdsLimitLinesSince {
            // Working on a prompt: a limit line from now on can be the new account's (it may come back at once).
            if pane.agentSignals.workedSince(since) {
                pane.holdsLimitLinesSince = nil
            } else {
                pane.carriedLimitLines.formUnion(ClaudeLimitDetector.hitLines(screen: screen, memo: pane.limitLineMemo))
                return true
            }
        }
        if !pane.carriedLimitLines.isEmpty {
            pane.carriedLimitLines.formIntersection(ClaudeLimitDetector.hitLines(screen: screen, memo: pane.limitLineMemo))
        }
        return false
    }

    /// A switch to another account is done: the limit lines on the screen and the ones the previous account hit are
    /// carried, and so is every one shown until Claude Code works under the new account (`carriesLimitLines`).
    func carryLimitLines(_ pane: Pane, from account: String?, now: Date) {
        var lines = pane.seenLimitLines.screenLines(account: account)
        if let terminal = pane.terminal { lines.formUnion(ClaudeLimitDetector.hitLines(screen: terminal.visibleText())) }
        pane.carriedLimitLines = lines
        pane.holdsLimitLinesSince = now
    }

    /// From `agent.report`: a status-line window at 100 %.
    func noteStatusLineLimits(_ pane: Pane, usage: AgentUsage, now: Date = Date()) {
        guard usage.agent == .claude, pane.ssh == nil, let hit = ClaudeLimitDetector.hit(fromLimits: usage.limits, now: now) else { return }
        handleLimitHit(pane, hit, key: .init(.statusLine, account: currentAccount(of: pane),
                                             line: "\(hit.resetsAt?.timeIntervalSince1970 ?? 0)"), now: now)
    }

    /// Claude answered under an account that was noted as limited: the note ends, for every pane on it.
    func endDisprovedLimit(_ pane: Pane, usage: AgentUsage, after previous: AgentUsage) {
        guard let name = pane.claudeAccount,
              let limit = claudeAccounts.account(named: name)?.limit, limit.isDisproved(by: usage, after: previous) else { return }
        // Those with the same sign-in were marked with it.
        let names = [name] + accountsSharingSignIn(with: name).map(\.name)
        for index in claudeAccounts.accounts.indices where names.contains(claudeAccounts.accounts[index].name) { claudeAccounts.accounts[index].limit = nil }
        saveClaudeAccounts()
        for other in workspaces.flatMap(\.orderedPanes) where other.claudeAccount.map(names.contains) == true {
            // The message taken for this account's: not again, but a later one that reads the same is new.
            if let terminal = other.terminal { other.carriedLimitLines.formUnion(ClaudeLimitDetector.hitLines(screen: terminal.visibleText())) }
            names.forEach { other.seenLimitLines.forgetScreen(account: $0) }
            // Nobody asked for this move, and its reason is gone.
            if let change = other.accountSwitch, change.automatic, !change.byPerson, change.phase == .waitingForIdle { dismissAccountSwitch(other) }
        }
    }

    /// A local pane whose Claude account is at its limit, with no switch moving it: queued instructions and team orders
    /// wait (`PaneQueueHold.accountLimited`, #858).
    /// Only the account the pane's Claude Code reported (never the default-folder guess), only a limit of the whole
    /// account, and not once the pane's Claude Code has worked since the limit was seen (it is not limited after all).
    func isOnLimitedAccount(_ pane: Pane, now: Date = Date()) -> Bool {
        paneAccountLimit(pane, now: now) != nil
    }

    /// A pane running Codex whose account has used up a usage window (or had a turn refused at its limit) that has not
    /// reset: queued instructions, team orders and schedule runs wait instead of getting the limit error (#919).
    /// The newer of the pane's own figures and Codex's account limits (`AgentLimits.paneHold`; the account's only for a
    /// local pane: an SSH host has its own sign-in); not once the pane's Codex has worked since those figures (it is
    /// not limited after all; the turn that ran into the limit may still look busy for a moment, hence
    /// `codexLimitSettle`).
    func paneCodexLimit(_ pane: Pane, now: Date = Date()) -> (blocked: AgentLimits.Blocked, since: Date)? {
        guard pane.localModel == nil, let usage = pane.agentUsage, usage.agent == .codex else { return nil }
        let own = usage.limits.isEmpty ? nil
            : AgentLimits(agent: .codex, limits: usage.limits, plan: usage.plan, updatedAt: usage.updatedAt)
        let account = pane.ssh == nil ? agentLimitsByKind[.codex] : nil
        guard let hold = AgentLimits.paneHold(own: own, account: account, now: now),
              !pane.agentSignals.workedSince(hold.since.addingTimeInterval(Self.codexLimitSettle)) else { return nil }
        return hold
    }

    static let codexLimitSettle: TimeInterval = 60

    /// The limit `isOnLimitedAccount` goes by, for when it resets.
    func paneAccountLimit(_ pane: Pane, now: Date = Date()) -> ClaudeAccountLimit? {
        // A local model's agent (#1121) is on no account: a limited one never holds typing into it.
        guard pane.ssh == nil, pane.localModel == nil, pane.accountSwitch?.isBusy != true, let name = pane.claudeAccount,
              let account = claudeAccounts.account(named: name), account.isLimited(at: now),
              let limit = account.limit, limit.coversWholeAccount,
              !pane.agentSignals.workedSince(limit.detectedAt) else { return nil }
        return limit
    }

    private func handleLimitHit(_ pane: Pane, _ hit: ClaudeLimitHit, key: SeenLimitLines.Key, now: Date) {
        let signals = pane.agentSignals
        guard pane.seenLimitLines.isNew(key, at: now, workedSince: signals.workedSince) else { return }
        let limit = hit.limit(now: now)
        // At least the usage window: a line Claude Code keeps showing after the reset is not a new limit.
        pane.seenLimitLines.insert(key, until: max(limit.resetsAt, now.addingTimeInterval(Self.limitLineMemory)))
        // Only a limit that stops a turn: the whole account's usage limit (not a rate limit or one model's window).
        if hit.kind == .usageLimit, limit.coversWholeAccount { pane.limitHitAt = now }
        if hit.kind == .usageLimit, pane.agentSignals.workedSince(now.addingTimeInterval(-Self.limitHitRecentWork)) {
            var info: [String: Any] = ["panes": [pane.id]]
            if let resetsAt = hit.resetsAt { info["resetsAt"] = resetsAt }
            NotificationCenter.default.post(name: Self.agentLimitHit, object: nil, userInfo: info)
        }
        guard !claudeAccounts.accounts.isEmpty, pane.accountSwitch?.isBusy != true else { return }
        let from = currentAccount(of: pane)
        if let from, let index = claudeAccounts.accounts.firstIndex(where: { $0.name == from }) {
            // Accounts signed in to the same Claude account have hit the same limit.
            let limited = [index] + accountsSharingSignIn(with: from).compactMap { other in
                claudeAccounts.accounts.firstIndex { $0.hasName(other.name) }
            }
            for index in limited {
                claudeAccounts.accounts[index].limit = ClaudeAccounts.merge(claudeAccounts.accounts[index].limit, limit, now: now)
            }
            saveClaudeAccounts()
            refreshOffers(to: from, except: pane, now: now)
        }
        // With automatic switching, the other panes on the account move too, told in one notification (#858).
        let together = claudeAccounts.autoSwitch && from != nil && limit.coversWholeAccount
        offerAccountSwitch(pane, from: from, announceAuto: !together, now: now)
        if together, pane.accountSwitch?.phase == .waitingForIdle, let from {
            moveOtherPanes(on: from, with: pane, now: now)
        }
    }

    /// `name` hit its limit: offers elsewhere to continue with it are worked out again (the next free account, or why
    /// there is none), so Continue never moves a session to an account that is limited.
    private func refreshOffers(to name: String, except pane: Pane, now: Date) {
        let reads = ClaudeSessionOwner.Reads()
        for other in workspaces.flatMap(\.orderedPanes) where other !== pane {
            guard let change = other.accountSwitch, !change.isBusy, change.to == name else { continue }
            offerAccountSwitch(other, from: change.from, notify: false, now: now, reads: reads)
        }
    }
}
