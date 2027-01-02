import AppKit
import CmdsCore

/// The team board (`team.status`, `cmds team`, MCP `team_status`, #839): one member per terminal pane, read with the
/// rules in CmdsCore `TeamBoard`. A timer keeps `TeamTracker` (since when, remembered agent kinds, history) current while
/// someone uses the board (docs/internals/orchestration-detail.md 2.5).
@MainActor
final class TeamBoardSource {
    /// Seconds between samples while the board is in use.
    static let interval: TimeInterval = 3
    /// The timer stops this long after the last request.
    static let keepAlive: TimeInterval = 15 * 60
    /// Settings › Orchestration: agents (MCP `team_status`) may see text read from other panes.
    static let paneTextForAgentsKey = "teamBoardPaneTextForAgents"

    private weak var controller: AppController?
    private var tracker = TeamTracker()
    private var stability: [String: ScreenStability] = [:]
    private var memo = TeamReadingMemo()
    /// The display name of the other agent CLI last seen per pane ("Gemini CLI"), kept like the tracker's kind.
    private var otherAgentNames: [String: String] = [:]
    private var timer: Timer?
    /// The agents whose context is high (#865), kept for the hysteresis: the board and the stall notice both read it.
    private var contextHighPanes: Set<String> = []
    private var lastRequest: Date?
    /// `cmds team send` records and their check times (#846).
    private(set) var orders = TeamOrderBook()
    private let ordersURL = TeamOrderBook.url()
    /// Seconds between looks at the check times: only dates are compared; panes are read when a check is due.
    static let orderInterval: TimeInterval = 15
    private var orderTimer: Timer?

    init(controller: AppController) {
        self.controller = controller
        if case .loaded(let book) = TeamOrderBook.load(from: ordersURL) { orders = book }
        startOrderTimerIfNeeded()
    }

    static var paneTextForAgents: Bool { AppSettings.shared.defaults.bool(forKey: paneTextForAgentsKey) }
    /// Settings › Agents › Orchestration's context threshold (#865).
    static var contextThreshold: Int { ContextWatch.threshold(AppSettings.shared.defaults.integer(forKey: ContextWatch.percentKey)) }

    /// The board. `all`: terminals too. `forAgent`: the caller is an agent's MCP server, which gets pane text only when
    /// the user allowed it (the socket cannot tell who asks: this is the user's setting, not a gate). `keepsTimer`
    /// false: the caller samples every few seconds itself (the console), so the board's timer is not started for it.
    /// `mayShare`: a look on a timer, for which another view's sample of the last 2 seconds does; not one after something
    /// happened.
    func info(all: Bool, group: String?, caller: String?, forAgent: Bool, keepsTimer: Bool = true, mayShare: Bool = false) -> TeamBoardInfo {
        let now = Date()
        if keepsTimer {
            lastRequest = now
            startTimer()
        }
        // A device stopped outside cmds leaves the board at the next look, not after two hours (#861).
        DeviceService.shared.refreshUsersIfStale(now: now)
        let paneText = !forAgent || Self.paneTextForAgents
        // The console reads every few seconds itself: while the board's timer runs (agents orchestrating), the sample
        // it took less than `interval` ago serves it, instead of reading every pane again.
        var at = now
        let sampled: [TeamMember]
        if !keepsTimer, caller == nil, timer != nil, let last = timerSample, now.timeIntervalSince(last.at) >= 0,
           now.timeIntervalSince(last.at) < Self.interval {
            sampled = last.members
            at = last.at
        } else if mayShare, caller == nil, let last = viewSample, now.timeIntervalSince(last.at) >= 0,
                  now.timeIntervalSince(last.at) < Self.viewShare {
            // The operations view beside the Dashboard or the console (#1488): the panes are read once.
            sampled = last.members
            at = last.at
        } else {
            sampled = sample(now: now, caller: caller)
            if !keepsTimer, caller == nil { viewSample = (now, sampled) }
        }
        let members = sampled.filter { member in
            (all || member.kind.isAgent) && (group == nil || member.group == group)
        }
        return TeamBoardInfo(members: paneText ? members : members.map(\.withoutPaneText), at: at, paneText: paneText)
    }

    /// What the stall notice needs from one sample of the board (once a minute): the agents read as `error` now
    /// (#849), and the agents whose context is high with their figures (#865). Does not keep the board's timer going.
    /// For how long an error lasts is the caller's to count: the tracker's `since` is right only while it is sampled
    /// without a gap.
    func stallReading(now: Date) -> (errors: [String: TurnError.Kind], context: [String: Double]) {
        var errors: [String: TurnError.Kind] = [:]
        var context: [String: Double] = [:]
        for member in sample(now: now, caller: nil) where member.kind.isAgent {
            if member.state == .error, let error = member.error { errors[member.pane] = error.kind }
            if member.state != .stopped, member.contextHigh == true, let percent = member.contextPercent {
                context[member.pane] = percent
            }
        }
        return (errors, context)
    }

    private func startTimer() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        guard let lastRequest, Date().timeIntervalSince(lastRequest) < Self.keepAlive else {
            timer?.invalidate()
            timer = nil
            timerSample = nil
            return
        }
        let now = Date()
        timerSample = (now, sample(now: now, caller: nil))
    }

    // MARK: Orders (#846)

    /// `team.send`: a kept instruction (the queue decides when it may be typed: every rule of `PaneQueueHold` holds) plus
    /// its record. `checkMinutes`: tell `from` how the pane stands then.
    func send(text: String, paneID: String?, workspaceTitle: String?, from: String?, checkMinutes: Int?,
              shell: Bool = false) throws -> (TeamOrder, Int) {
        guard let controller else { throw RPCError.invalidParams("cmds is shutting down") }
        // The sender by tag: pane ids are given again after a restart, tags are kept (PaneTags).
        var fromTag: String?
        if let from {
            guard let fromPane = controller.pane(id: from), AppController.isScheduleTarget(fromPane) else {
                throw RPCError.invalidParams("from must be a local terminal pane: \(from)")
            }
            fromTag = controller.scheduleTag(for: fromPane)
        }
        if let checkMinutes, !TeamOrderBook.checkRange.contains(checkMinutes) {
            throw RPCError.invalidParams("check must be \(TeamOrderBook.checkRange.lowerBound) to \(TeamOrderBook.checkRange.upperBound) minutes")
        }
        let (item, pane, position) = try controller.paneQueue.add(text: text, paneID: paneID, workspaceTitle: workspaceTitle, from: from,
                                                                  shell: shell)
        let now = Date()
        let workspace = controller.workspace(id: pane.workspaceID)?.displayTitle ?? ""
        let order = TeamOrder(id: item.id, from: from, fromTag: fromTag, toTag: item.paneTag, toPane: pane.id, toWorkspace: workspace,
                              text: text, queuedAt: now, checkAt: checkMinutes.map { now.addingTimeInterval(TimeInterval($0) * 60) })
        orders.add(order)
        saveOrders()
        startOrderTimerIfNeeded()
        return (order, position)
    }

    /// The queue says how a kept instruction ended (`PaneQueueRunner.end`, `cancel`). `typedAt`: when Return was pressed.
    func queueItemEnded(id: String, _ outcome: PaneQueue.Outcome, at: Date, typedAt: Date? = nil) {
        guard orders.orders.contains(where: { $0.id == id }) else { return }
        orders.ended(id: id, outcome, at: at, typedAt: typedAt)
        saveOrders()
    }

    private func startOrderTimerIfNeeded() {
        guard orderTimer == nil, orders.hasOpenChecks else { return }
        let timer = Timer(timeInterval: Self.orderInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.orderTick() }
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        orderTimer = timer
    }

    private func orderTick() {
        guard orders.hasOpenChecks else {
            orderTimer?.invalidate()
            orderTimer = nil
            return
        }
        let now = Date()
        // One being typed now is checked on a later look, once the queue knows how it went.
        let due = orders.due(at: now).filter { !(controller?.paneQueue.isTyping(id: $0.id) ?? false) }
        guard !due.isEmpty else { return }
        checkOrders(due, members: sample(now: now, caller: nil), now: now)
    }

    private func checkOrders(_ due: [TeamOrder], members: [TeamMember], now: Date) {
        guard let controller else { return }
        for var order in due {
            let member = members.first { $0.tag == order.toTag }
            let target = member.flatMap { controller.pane(id: $0.pane) }
            // A turn that stopped at the account limit: checked once the switch (or the reset) let the pane go on (#858).
            // A Codex pane (#919): while its limit holds, the figures' time stands for the hit.
            let codexHold = target.flatMap { controller.paneCodexLimit($0, now: now) }
            let held = target.map { $0.isSwitchingAccount || controller.isOnLimitedAccount($0, now: now) || codexHold != nil } ?? false
            let hit = target?.limitHitAt ?? codexHold?.since
            let history = tracker.history(pane: member?.pane ?? order.toPane)
            let ended = hit.flatMap { hit in order.typedAt.map { TeamOrderBook.turnEnded(history: history, typedAt: $0, before: hit) } } ?? false
            let workedSinceHit = hit.map { target?.agentSignals.workedSince($0) ?? false } ?? false
            switch TeamOrderBook.limitCheckStep(order, limitHitAt: hit, turnEnded: ended, workedSinceHit: workedSinceHit,
                                                paneHeld: held, now: now) {
            case .putOff(let until, let settling):
                orders.putOff(id: order.id, until: until, settling: settling, at: now)
                continue
            case .check(let stopped):
                if stopped, order.stoppedAtLimit != true {
                    orders.markStoppedAtLimit(id: order.id)
                    order.stoppedAtLimit = true
                }
            }
            // The pane's own signals (hooks, title, screen) say whether it worked after Return; the board's history
            // covers the time it was in use. After a limit: work since then (the switch's `switching` does not count
            // as work on the order); not known after a restart or with the pane closed, so not claimed.
            let worked: Bool
            if order.stoppedAtLimit == true {
                worked = workedSinceHit
            } else {
                worked = order.outcome == .delivered || order.typedAt.map { typedAt in
                    (target?.agentSignals.workedSince(typedAt) ?? false)
                        || TeamOrderBook.worked(history: tracker.history(pane: member?.pane ?? order.toPane), since: typedAt)
                } ?? false
            }
            let line = TeamOrderBook.checkLine(order, member: member, worked: worked, now: now)
            // Told through the sender's own queue, only while an agent runs there: a note left in a shell would be typed
            // into whatever agent starts there later. Otherwise it stays on the record (`cmds team orders`).
            var told = false
            if let fromTag = order.fromTag, let sender = members.first(where: { $0.tag == fromTag }),
               sender.kind.isAgent, sender.state != .stopped {
                do {
                    _ = try controller.paneQueue.add(text: line, paneID: sender.pane, from: nil)
                    told = true
                } catch {
                    scheduleLog.error("team order check: cannot tell \(sender.pane, privacy: .public): \(String(describing: error), privacy: .public)")
                }
            }
            orders.checked(id: order.id, note: line, told: told, at: now)
        }
        saveOrders()
    }

    private func saveOrders() {
        do {
            try orders.save(to: ordersURL)
        } catch {
            scheduleLog.error("team orders: cannot save: \(String(describing: error), privacy: .public)")
        }
    }

    /// The board's `contextHigh` (nil without a figure), with hysteresis; keeps the state.
    private func contextHigh(_ pane: String, percent: Double?) -> Bool? {
        let high = ContextWatch.isHigh(percent, wasHigh: contextHighPanes.contains(pane), threshold: Self.contextThreshold)
        if high { contextHighPanes.insert(pane) } else { contextHighPanes.remove(pane) }
        return percent == nil ? nil : high
    }

    /// Every open terminal pane as a member, in sidebar order; updates the tracker.
    private func sample(now: Date, caller: String?) -> [TeamMember] {
        guard let controller else { return [] }
        let watched = controller.paneQueue.watchedSince
        var open: Set<String> = []
        var members: [TeamMember] = []
        for workspace in controller.workspaces {
            for pane in workspace.orderedPanes where pane.kind == .terminal && !pane.isClosing {
                guard let terminal = pane.terminal else { continue }
                open.insert(pane.id)
                members.append(member(pane, terminal: terminal, workspace: workspace, controller: controller,
                                      watched: watched, caller: caller, now: now))
            }
        }
        tracker.keep(only: open)
        memo.keep(only: open)
        contextHighPanes.formIntersection(open)
        stability = stability.filter { open.contains($0.key) }
        otherAgentNames = otherAgentNames.filter { open.contains($0.key) }
        return members
    }

    /// The board timer's last sample, and when.
    private var timerSample: (at: Date, members: [TeamMember])?
    /// The last sample a view asked for, and for how long it serves another one: shorter than the 3 seconds between a
    /// view's own looks, so that no view sees its own last sample again.
    private var viewSample: (at: Date, members: [TeamMember])?
    private static let viewShare: TimeInterval = 2

    private func member(_ pane: Pane, terminal: TerminalSurface, workspace: Workspace, controller: AppController,
                        watched: Date, caller: String?, now: Date) -> TeamMember {
        let (foreground, group) = pane.inputForeground(terminal, now: now)
        // What runs now: the agent's own report, else its process, else another agent CLI by name.
        var seen: MemberKind?
        if let usage = pane.agentUsage {
            seen = MemberKind(usage.agent)
        } else if foreground == .agent, let kind = group.flatMap(PaneProcessProbe.agentKind(of:)) {
            seen = MemberKind(kind)
        } else if foreground == .other, let group, let name = PaneProcessProbe.otherAgentName(of: group) {
            seen = .agent
            otherAgentNames[pane.id] = name
        }
        if seen == nil, foreground == .other {
            // A program that is no agent runs where an agent ran: the pane is a terminal again.
            tracker.forgetKind(pane: pane.id)
            otherAgentNames[pane.id] = nil
        }
        let kind = tracker.kind(pane: pane.id, seen: seen ?? .terminal)
        let agentNow = seen?.isAgent == true
        // Only an agent's screen is read: a terminal's state comes from its process and its last command.
        // The live rows, not old ones a person scrolled back to (#962).
        let screen = kind.isAgent ? (terminal.liveScreenText() ?? "") : ""
        var unchanged = PaneReadiness.codexIdleTime
        if kind.isAgent {
            // First look: not known to be changing, so not called working.
            let first = stability[pane.id] == nil
            var screenStability = stability[pane.id] ?? ScreenStability()
            let seenFor = screenStability.update(screen, at: now)
            stability[pane.id] = screenStability
            if !first { unchanged = seenFor }
        } else {
            stability[pane.id] = nil
        }
        var observation = TeamBoard.Observation(
            kind: kind, agentNow: agentNow, activity: pane.agentActivity, subagentRunning: pane.hasRunningSubagent,
            foreground: foreground,
            screenOnly: kind == .agent && pane.agentActivity == .none, screenUnchangedFor: unchanged,
            screen: screen, title: pane.title,
            program: foreground == .other && !agentNow ? group.flatMap(PaneProcessProbe.name(of:)) : nil,
            lastCommand: pane.lastCommand, handledLimitLines: pane.carriedLimitLines)
        observation.switching = pane.isSwitchingAccount
        if kind == .codex, let usage = pane.agentUsage, usage.agent == .codex { observation.reportedTurnError = usage.turnError }
        memo.fillChoice(pane: pane.id, &observation)
        let (reading, last) = memo.read(pane: pane.id, observation)
        let since = tracker.update(pane: pane.id, state: reading.state, now: now, watched: watched,
                                   lastWorked: kind.isAgent ? pane.agentSignals.lastWorkedAt : nil)
        let usage = pane.agentUsage
        let limits = usage.flatMap { usage in
            usage.limits.isEmpty ? controller.accountLimits(of: pane, agent: usage.agent, now: now)?.limits : usage.limits
        }
        var member = TeamMember(
            pane: pane.id, tag: pane.scheduleTag, workspace: workspace.id, workspaceTitle: workspace.displayTitle,
            group: workspace.group, host: pane.ssh?.launch.host, kind: kind, agent: agentName(kind, pane: pane.id),
            account: kind == .claude && pane.localModel == nil ? pane.claudeAccount : nil,
            switchingTo: reading.state == .switching ? pane.accountSwitch?.to : nil, state: reading.state, since: since,
            error: reading.error, ask: reading.ask, contextPercent: usage?.contextUsedPercent,
            contextHigh: contextHigh(pane.id, percent: usage?.contextUsedPercent), costUSD: usage?.costUSD,
            limits: limits, queued: controller.paneQueue.waitingCount(for: pane),
            last: last, program: observation.program,
            lastCommand: kind == .terminal ? pane.lastCommand : nil,
            devices: DeviceService.shared.users.names(pane: pane.id, now: now), isSelf: pane.id == caller)
        if kind.isAgent { member.localModel = pane.localModel?.launch.model }
        if reading.state == .asks, reading.ask == .question, let question = ClaudeQuestionScreen.parse(screen) {
            member.question = TeamQuestion(question)
        }
        return member
    }

    private func agentName(_ kind: MemberKind, pane: String) -> String? {
        switch kind {
        case .claude: return AgentKind.claude.displayName
        case .codex: return AgentKind.codex.displayName
        case .antigravity: return AgentKind.antigravity.displayName
        case .agent: return otherAgentNames[pane] ?? AgentKind.other.displayName
        case .terminal: return nil
        }
    }
}
