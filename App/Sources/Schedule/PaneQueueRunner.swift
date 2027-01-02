import AppKit
import CmdsCore

/// Keeps instructions for panes whose agent is working and types each in when the agent is free (`cmds queue`, API
/// `queue.*`; docs/guide/queue.md). Owned by `AppController`.
///
/// - File: `pane-queue.json` in the support directory (`PaneQueue`); a damaged file is moved aside, a file that
///   cannot be read is never written over.
/// - Typing: every `ScheduleRunTiming.tickInterval` while something waits, `PaneQueueTiming.step` decides from what
///   the pane shows (the checks of a schedule run, `Pane.typingObservation`), less often while the agent reports work or
///   something else stays in the way (`PaneLooks`). One instruction per pane at a time, typed once: paste, Return, then
///   it leaves the queue whatever follows.
/// - Never logs the text.
@MainActor
final class PaneQueueRunner {
    /// The head instruction of a pane on its way in.
    private struct Delivery {
        var itemID: String
        var phase = PaneQueueTiming.Phase.waiting
        var since: Date
        var enterAt: Date?
        var screen = ScreenStability()
        var late = ScheduleRunTiming.LateSpell()
        var returnHeldSince: Date?
        var looks = PaneLooks()
        /// It waits for an input box that is not found (#1320).
        var boxMissing = false
    }

    unowned let controller: AppController
    private let url: URL
    private(set) var queue = PaneQueue()
    /// `pane-queue.json` is in place but could not be read: never written over (instructions are kept in memory only).
    private(set) var locked = false
    /// By pane tag.
    private var deliveries: [String: Delivery] = [:]
    private var holds: [String: PaneQueueHold] = [:]
    private var timer: Timer?
    /// Since when this cmds has watched its panes (`IdlePanes.Candidate.watchedSince`).
    let watchedSince = Date()

    init(controller: AppController, supportDirectory: URL = CmdsEnv.supportDirectoryURL()) {
        self.controller = controller
        url = PaneQueue.url(supportDirectory: supportDirectory)
    }

    /// After session restore (panes have their tags again): loads what waited when cmds quit.
    func start() {
        switch PaneQueue.load(from: url) {
        case .missing: break
        case .loaded(let loaded):
            queue = loaded
            let now = Date(), entered = queue.endEntered(now: now)
            for item in entered { controller.teamBoard.queueItemEnded(id: item.id, .unconfirmed, at: now, typedAt: item.enteredAt) }
            if !entered.isEmpty { save() }
        case .unreadable(let error, let movedTo):
            if case .failure = movedTo { locked = true }
            scheduleLog.error("pane queue: the file could not be read: \(String(describing: error), privacy: .public)")
        }
        startTimerIfNeeded()
    }

    // MARK: API

    /// Keeps `text` for the pane (`paneID` nil: the focused one). The pane gets a tag, so it is found after a restart.
    /// `workspaceTitle` instead: the only terminal pane of the workspace with that title.
    /// `shell`: a one-line shell command for the pane's shell, typed only at its empty prompt (#841). `expiresAt`: taken
    /// out when not typed by then (`onLapsed`).
    func add(text: String, paneID: String?, workspaceTitle: String? = nil, from: String?, shell: Bool = false,
             expiresAt: Date? = nil) throws
        -> (item: PaneQueue.Item, pane: Pane, position: Int) {
        let pane: Pane
        if let workspaceTitle {
            guard paneID == nil else { throw RPCError.invalidParams("give pane or workspace, not both") }
            switch controller.resolveScheduleTarget(.workspace(title: workspaceTitle)) {
            case .pane(let id): pane = try controller.resolvePane(id)
            case .notFound: throw RPCError.notFound("no workspace titled \(workspaceTitle) with a terminal pane")
            case .ambiguous: throw RPCError.invalidParams("several terminal panes match the workspace title \(workspaceTitle); name one with pane")
            }
        } else {
            pane = try controller.resolvePane(paneID)
        }
        guard AppController.isScheduleTarget(pane) else {
            throw RPCError.invalidParams("instructions can be kept for local terminal panes only")
        }
        // An agent whose input box cmds cannot read (an unknown CLI): the instruction would wait forever as "another
        // program runs in the pane", so it is refused now (#919). The Antigravity CLI is read by its screen (#841).
        if !shell, let kind = Self.unreadableAgent(in: pane) {
            throw RPCError.invalidParams(PaneQueue.Problem.unsupportedAgent(kind).message)
        }
        // Nothing is ever typed while ssh runs in front, and an agent on a server can stay open for days (#1305).
        // A shell command waits for ssh to end, as for any program.
        if !shell, Self.runsRemoteShell(pane) { throw RPCError.invalidParams(PaneQueue.Problem.remoteProgram.message) }
        if !shell, PaneQueueTiming.opensAntigravityList(text), Self.runsAntigravity(pane) {
            throw RPCError.invalidParams(PaneQueue.Problem.antigravityCommand.message)
        }
        let item: PaneQueue.Item
        do {
            item = try queue.add(text: text, paneTag: controller.scheduleTag(for: pane), from: from, shell: shell,
                                 expiresAt: expiresAt, now: Date())
        } catch let problem as PaneQueue.Problem {
            throw RPCError.invalidParams(problem.message)
        }
        save()
        scheduleLog.info("pane queue: \(item.id, privacy: .public) kept for pane \(pane.id, privacy: .public)")
        startTimerIfNeeded()
        tick()
        return (item, pane, queue.position(of: item.id) ?? 1)
    }

    /// The agent running in `pane` when it is one cmds cannot type into safely (it cannot tell when it is free).
    static func unreadableAgent(in pane: Pane) -> AgentKind? {
        // The foreground process when it can be read (a shell there: nothing to refuse, an agent may start later; a
        // one-shot `agy -p` or `agy update` is a command that ends, not an agent waiting for input); else what the
        // pane's agent last reported.
        guard let group = pane.terminal?.foregroundProcessGroupID else {
            return pane.agentUsage.map(\.agent).flatMap { PaneQueueTiming.typesInto($0) ? nil : $0 }
        }
        if PaneProcessProbe.otherAgentName(of: PaneProcessProbe.frontProcess(ofGroup: group)) != nil { return .other }
        return nil
    }

    /// `ssh` is in front in `pane`.
    static func runsRemoteShell(_ pane: Pane) -> Bool {
        pane.terminal?.foregroundProcessGroupID.map { PaneProcessProbe.isRemoteShell(PaneProcessProbe.frontProcess(ofGroup: $0)) } ?? false
    }

    /// The interactive Antigravity CLI is in front in `pane` (else what its agent last reported, when that cannot be read).
    static func runsAntigravity(_ pane: Pane) -> Bool {
        guard let group = pane.terminal?.foregroundProcessGroupID else { return pane.agentUsage?.agent == .antigravity }
        return PaneProcessProbe.isInteractiveAntigravity(PaneProcessProbe.frontProcess(ofGroup: group))
    }

    /// `id` is being pasted or confirmed now (its outcome is not known yet).
    func isTyping(id: String) -> Bool {
        deliveries.values.contains { $0.itemID == id && $0.phase != .waiting }
    }

    /// Takes a waiting instruction out. Not one that is being typed.
    func cancel(id: String) throws {
        guard let item = queue.items.first(where: { $0.id == id }) else { throw RPCError.notFound("instruction not found: \(id)") }
        if let delivery = deliveries[item.paneTag], delivery.itemID == id, delivery.phase != .waiting {
            throw RPCError.invalidParams("\(id) is being typed")
        }
        // Only the first instruction of a pane has a delivery and a hold: one taken out behind it leaves them alone
        // (the first may be pasted and waiting for its Return or its confirmation; it must not be typed again).
        let first = queue.head(of: item.paneTag)?.id == id
        queue.end(id: id, .cancelled, now: Date())
        controller.teamBoard.queueItemEnded(id: id, .cancelled, at: Date())
        if first {
            deliveries[item.paneTag] = nil
            holds[item.paneTag] = nil
        }
        save()
        tellEnded(item, .cancelled, typedAt: nil)
    }

    /// What waits, for the operations view (#1488).
    func instructions() -> [OperationsList.Instruction] {
        queue.items.map { item in
            let pane = pane(tag: item.paneTag)
            return OperationsList.Instruction(id: item.id, paneTag: item.paneTag, pane: pane?.id,
                                              workspace: pane.flatMap { controller.workspace(id: $0.workspaceID)?.displayTitle },
                                              text: item.text, createdAt: item.createdAt, hold: pane == nil ? .paneNotFound : holds[item.paneTag])
        }
    }

    func list() -> PaneQueueList {
        let formatter = ISO8601DateFormatter()
        let waiting = queue.items.map { item -> PaneQueueList.Entry in
            let pane = pane(tag: item.paneTag)
            let position = queue.position(of: item.id) ?? 1
            return PaneQueueList.Entry(id: item.id, pane: pane?.id,
                                       workspaceTitle: pane.flatMap { controller.workspace(id: $0.workspaceID)?.title },
                                       text: item.text, createdAt: formatter.string(from: item.createdAt), position: position,
                                       hold: position == 1 ? (pane == nil ? .paneNotFound : holds[item.paneTag]) : nil,
                                       shell: item.isShellCommand)
        }
        let recent = queue.recent.map {
            PaneQueueList.Ended(id: $0.id, pane: pane(tag: $0.paneTag)?.id, outcome: $0.outcome, endedAt: formatter.string(from: $0.endedAt),
                                leftAtPrompt: $0.leftAtPrompt == true)
        }
        return PaneQueueList(waiting: waiting, recent: recent)
    }

    /// An instruction is being pasted or sent in the pane: a schedule run waits (`otherInputInProgress`).
    func isTyping(in pane: Pane) -> Bool {
        guard let tag = pane.scheduleTag, let delivery = deliveries[tag] else { return false }
        return delivery.phase != .waiting
    }

    /// The pane is closed (by the person or its shell exiting, not by quitting cmds): what waits for it goes, as
    /// cancelled (#919). Its tag is never given to another pane.
    func paneClosed(_ pane: Pane) {
        guard let tag = pane.scheduleTag else { return }
        let now = Date()
        // One being typed (pasted, or Return sent: a queued `exit` closes its own pane) ends as its delivery says.
        let typing = deliveries[tag].flatMap { $0.phase != .waiting ? $0.itemID : nil }
        let waiting = queue.items.filter { $0.paneTag == tag && $0.id != typing }
        guard !waiting.isEmpty else { return }
        for item in waiting {
            queue.end(id: item.id, .cancelled, now: now)
            controller.teamBoard.queueItemEnded(id: item.id, .cancelled, at: now)
        }
        if typing == nil {
            deliveries[tag] = nil
            holds[tag] = nil
        }
        save()
    }

    /// Instructions waiting for the pane.
    func waitingCount(for pane: Pane) -> Int {
        guard let tag = pane.scheduleTag else { return 0 }
        return queue.items.filter { $0.paneTag == tag }.count
    }

    /// Takes out every waiting instruction from `source` (`PaneQueue.Item.from`), not one being typed: a schedule's
    /// kept prompt when the schedule types again, changes or goes (#738).
    func cancelWaiting(from source: String) {
        for item in queue.items where item.from == source { try? cancel(id: item.id) }
    }

    /// An instruction from `source` (`PaneQueue.Item.from`) waits for the pane.
    func hasWaiting(from source: String, for pane: Pane) -> Bool {
        guard let tag = pane.scheduleTag else { return false }
        return queue.items.contains { $0.paneTag == tag && $0.from == source }
    }

    /// The first instruction waiting for each pane: its pane (nil: not open) and why it is not typed yet
    /// (`StallNotice`).
    func heads() -> [(item: PaneQueue.Item, pane: Pane?, hold: PaneQueueHold?)] {
        queue.paneTags.compactMap { tag in
            guard let item = queue.head(of: tag) else { return nil }
            let pane = pane(tag: tag).flatMap { $0.isClosing ? nil : $0 }
            return (item, pane, pane == nil ? .paneNotFound : holds[tag])
        }
    }

    // MARK: Typing

    private func pane(tag: String) -> Pane? {
        guard case .pane(let id) = controller.resolveScheduleTarget(.tag(tag)) else { return nil }
        return controller.pane(id: id)
    }

    private func startTimerIfNeeded() {
        guard timer == nil, !queue.items.isEmpty else { return }
        let timer = Timer(timeInterval: ScheduleRunTiming.tickInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// An instruction taken out because its `expiresAt` came before it could be typed.
    var onLapsed: ((PaneQueue.Item) -> Void)?
    /// An instruction whose typing ended (typed, or not, `PaneQueue.Outcome`), on a run-loop turn of its own.
    /// The third value: when its Return was typed (nil when it never was).
    var onEnded: ((PaneQueue.Item, PaneQueue.Outcome, Date?) -> Void)?

    private func tick() {
        let now = Date()
        // Past its deadline before it could be typed (checked by the clock, before anything is typed this tick, so also
        // after a sleep): taken out. Not one being typed.
        var lapsed: [PaneQueue.Item] = []
        for item in queue.lapsed(now: now) {
            if let delivery = deliveries[item.paneTag], delivery.itemID == item.id, delivery.phase != .waiting { continue }
            let first = queue.head(of: item.paneTag)?.id == item.id
            queue.end(id: item.id, .cancelled, now: now)
            controller.teamBoard.queueItemEnded(id: item.id, .cancelled, at: now)
            if first {
                deliveries[item.paneTag] = nil
                holds[item.paneTag] = nil
            }
            lapsed.append(item)
        }
        if !lapsed.isEmpty {
            save()
            // On a turn of its own in the default mode (not inside an `add` that ticked, nor while a menu is open):
            // what it does (a beep, a tab closed) does not run in the middle of another change.
            RunLoop.main.perform(inModes: [.default]) { [weak self] in
                MainActor.assumeIsolated { for item in lapsed { self?.onLapsed?(item) } }
            }
        }
        // Waiting a day for a pane that is not open: it is not coming back (#919).
        let expired = queue.expired(now: now) { pane(tag: $0) != nil }
        if !expired.isEmpty {
            for item in expired {
                queue.end(id: item.id, .cancelled, now: now)
                controller.teamBoard.queueItemEnded(id: item.id, .cancelled, at: now)
                deliveries[item.paneTag] = nil
                holds[item.paneTag] = nil
            }
            save()
        }
        for tag in queue.paneTags {
            guard let item = queue.head(of: tag) else { continue }
            var delivery = deliveries[tag].flatMap { $0.itemID == item.id ? $0 : nil } ?? Delivery(itemID: item.id, since: now)
            step(item, tag: tag, delivery: &delivery, now: now)
            if queue.head(of: tag)?.id == item.id { deliveries[tag] = delivery } else { deliveries[tag] = nil }
        }
        let boxless = queue.paneTags.filter { deliveries[$0]?.boxMissing == true }.compactMap { pane(tag: $0)?.id }
        controller.inputBoxMissing(in: Set(boxless), for: .queue, now: now)
        if queue.items.isEmpty {
            timer?.invalidate()
            timer = nil
            deliveries.removeAll()
            holds.removeAll()
        }
    }

    private func step(_ item: PaneQueue.Item, tag: String, delivery: inout Delivery, now: Date) {
        let pane = pane(tag: tag).flatMap { $0.isClosing ? nil : $0 }
        let terminal = pane?.terminal
        let report = pane?.looksReport ?? PaneLooks.Report()
        var observation = ScheduleRunTiming.Observation()
        if let pane, let terminal {
            guard delivery.looks.due(at: now, report: report) else { return }
            observation = pane.typingObservation(terminal, stability: &delivery.screen, late: &delivery.late, checksAgentOnTerminal: delivery.phase == .waiting,
                                                 checksOwnShell: item.isShellCommand, enterAt: delivery.enterAt, now: now)
            observation.otherInputInProgress = controller.scheduleRunner.active.contains { $0.record.pane == pane.id }
            switch observation.agent {
            case .claude?: observation.paneAccountLimited = controller.isOnLimitedAccount(pane, now: now)
            case .codex?: observation.paneAccountLimited = controller.paneCodexLimit(pane, now: now) != nil
            default: break
            }
        } else {
            observation.paneExists = false
        }
        delivery.boxMissing = !item.isShellCommand && delivery.phase == .waiting && InputBoxWait.isMissing(observation, before: delivery.boxMissing)
        if item.isShellCommand, let pane, let enterAt = delivery.enterAt, let last = pane.lastCommand, last.finishedAt >= enterAt {
            observation.shellCommandSeen = true
        }
        switch PaneQueueTiming.step(phase: delivery.phase, observation: observation, elapsed: now.timeIntervalSince(delivery.since),
                                    shell: item.isShellCommand) {
        case .hold(let seen):
            let hold = seen == .otherProgram && pane.map(Self.runsRemoteShell) == true ? .remoteProgram : seen
            holds[tag] = hold
            delivery.looks.looked(at: now, report: report, saw: observation.lateFor != nil ? .late : PaneQueueTiming.obstacle(hold, agent: observation.agent, report: report))
        case .wait:
            if observation.lateFor != nil { delivery.looks.looked(at: now, report: report, saw: .late) }
        case .paste:
            guard let terminal else { return }
            // A recovery line (#904) only while the error it answers is still there.
            if item.from == Recovery.queueSource, let pane, !controller.recovery.stillWanted(item, in: pane, now: now) {
                return end(item, .cancelled, now: now)
            }
            holds[tag] = nil
            // One paste (bracketed when the agent asks for it), so line breaks stay in the text; Return follows (#762).
            terminal.pastePrompt(item.text)
            if let pane { controller.inputBoxTyped(paneID: pane.id) }
            move(&delivery, to: .typing, now: now)
        case .enter:
            guard let terminal else { return end(item, .failed, now: now, leftAtPrompt: item.isShellCommand) }
            // Read the box again before Return (#858): only the pasted instruction may be sent. A shell command: the
            // prompt line must end with it (#841).
            let check = item.isShellCommand ? terminal.shellReturnCheck(after: item.text)
                : terminal.returnCheck(after: item.text, agent: observation.agent)
            if !check.go {
                let since = delivery.returnHeldSince ?? now
                delivery.returnHeldSince = since
                if now.timeIntervalSince(since) < check.grace { return }
                scheduleLog.notice("queue: input box changed before Return in \(tag, privacy: .public), not sent")
                return end(item, .failed, now: now, leftAtPrompt: item.isShellCommand)
            }
            queue.entered(id: item.id, at: now)
            save()
            terminal.sendText("\r")
            delivery.enterAt = now
            move(&delivery, to: .confirming, now: now)
        case .end(let outcome):
            // A shell command that fails while typing was pasted and not sent.
            end(item, outcome, now: now, typedAt: delivery.enterAt,
                leftAtPrompt: item.isShellCommand && outcome == .failed && delivery.phase == .typing)
        }
    }

    private func move(_ delivery: inout Delivery, to phase: PaneQueueTiming.Phase, now: Date) {
        delivery.phase = phase
        delivery.since = now
        delivery.screen.reset()
        delivery.late = ScheduleRunTiming.LateSpell()
        delivery.looks.reset()
    }

    private func end(_ item: PaneQueue.Item, _ outcome: PaneQueue.Outcome, now: Date, typedAt: Date? = nil,
                     leftAtPrompt: Bool = false) {
        queue.end(id: item.id, outcome, now: now, leftAtPrompt: leftAtPrompt)
        controller.teamBoard.queueItemEnded(id: item.id, outcome, at: now, typedAt: typedAt)
        holds[item.paneTag] = nil
        save()
        scheduleLog.info("pane queue: \(item.id, privacy: .public) \(outcome.rawValue, privacy: .public)")
        tellEnded(item, outcome, typedAt: typedAt)
    }

    private func tellEnded(_ item: PaneQueue.Item, _ outcome: PaneQueue.Outcome, typedAt: Date?) {
        guard onEnded != nil else { return }
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated { self?.onEnded?(item, outcome, typedAt) }
        }
    }

    private func save() {
        guard !locked else { return }
        do {
            try queue.save(to: url)
        } catch {
            scheduleLog.error("pane queue: cannot save: \(String(describing: error), privacy: .public)")
        }
    }
}

extension Pane {
    /// What the agent reports now, for `PaneLooks`.
    @MainActor
    var looksReport: PaneLooks.Report { .init(activity: agentActivity, subagentRunning: hasRunningSubagent) }

    /// What a typing check sees in the pane (`ScheduleRunTiming.Observation`): a schedule run's and a queued
    /// instruction's. `checksAgentOnTerminal`: also list the terminal's processes for an agent behind a shell (before
    /// typing only). `checksOwnShell`: also whether the shell is the pane's own (a queued shell command). `enterAt`: when Return was pressed, to see the agent start. `late`: how long macOS has been late to
    /// tell what runs there (#1311).
    @MainActor
    func typingObservation(_ terminal: TerminalSurface, stability: inout ScreenStability,
                           late: inout ScheduleRunTiming.LateSpell, checksAgentOnTerminal: Bool,
                           checksOwnShell: Bool = false, enterAt: Date?, now: Date) -> ScheduleRunTiming.Observation {
        var o = ScheduleRunTiming.Observation()
        let front = inputForegroundInTime(terminal, now: now)
        let (foreground, group) = (front.foreground, front.group)
        var isLate = front.late
        let screen = terminal.visibleText()
        o.pane = inputObservation(terminal, screen: screen, foreground: foreground, stability: &stability, now: now)
        o.personTyping = terminal.isComposing
            || terminal.lastKeyDownAt.map { now.timeIntervalSince($0) < ScheduleRunTiming.personTypingQuiet } == true
        if foreground == .shell, let group, checksAgentOnTerminal {
            let agent = PaneProcessProbe.agentOnTerminalInTime(of: group)
            o.agentOnTerminal = agent ?? true
            isLate = isLate || agent == nil
        }
        // For queued shell commands (#841): the pane's own shell, and its prompt as the shell reported it.
        if foreground == .shell, let group {
            if checksOwnShell {
                let own = PaneProcessProbe.isOwnShellInTime(group)
                o.ownShell = own ?? false
                isLate = isLate || own == nil
            }
            o.shellPrompt = terminal.shellPromptState
            o.shellIntegration = lastCommand != nil || o.shellPrompt?.atPrompt == true
        }
        if foreground == .agent {
            // Which agent: its process, else what it reports. `agy -p` or `agy update` is a command, not its UI.
            o.agent = front.agent ?? agentUsage?.agent
            if o.agent == .antigravity, let group {
                let interactive = PaneProcessProbe.antigravityIsInteractiveInTime(group)
                if interactive != true { o.agent = .other }
                isLate = isLate || interactive == nil
            }
            o.choiceOnScreen = ScheduleRunTiming.showsChoice(screen: screen)
            o.workingOnScreen = PaneReadiness.showsWorking(screen: screen)
            if o.agent == .claude, agentActivity == .busy {
                o.noConnection = AgentTurnError.retrying(kind: .claude, screen: screen)?.kind == .network
            }
            if o.agent == .antigravity {
                // agy's screen as the chat view reads it (#841): its box between rules, empty and in the normal mode;
                // "esc to cancel" while it works; a numbered question, a dialog or a menu keeps the text back.
                let styled = terminal.visibleStyledRows()
                let rows = styled?.map(\.text) ?? screen.components(separatedBy: "\n")
                o.workingOnScreen = ChatSendGate.antigravityWorking(rows: rows)
                // Its status line reports turn it "working" at a key press too: only the screen tells.
                o.activity = o.workingOnScreen ? .busy : .none
                let verdict = ChatSendGate.verdict(rows: rows, runs: styled?.map(\.runs), agent: .antigravity)
                switch verdict {
                case .ready: break
                case .question: o.choiceOnScreen = true
                case .typed, .otherMode: o.inputHasText = true
                case .notAtPrompt: o.inputBoxMissing = true
                }
                if enterAt != nil {
                    // Working on it, or the box emptied after Return (a short answer can come and go between ticks).
                    o.promptSubmitted = o.workingOnScreen || verdict == .ready
                }
            } else if agentActivity != .busy, !o.workingOnScreen {
                // Read with the styles only when the rest would let a prompt in (a placeholder is told by its style).
                let box: AgentInputBox.State
                if let rows = terminal.visibleStyledRows() {
                    box = AgentInputBox.state(rows: rows.map(\.text), runs: rows.map(\.runs))
                } else {
                    box = AgentInputBox.state(rows: screen.components(separatedBy: "\n"))
                }
                o.inputHasText = box == .typed
                // Codex draws no box cmds can be sure of: only Claude Code must show one.
                o.inputBoxMissing = box == .missing && o.agent == .claude
            }
        } else {
            o.agent = agentUsage?.agent
        }
        if let usage = agentUsage, usage.agent == o.agent {
            o.agentReported = true
            o.sessionID = usage.sessionID
        } else if foreground == .agent, let remembered = agentSession, remembered.agent == o.agent,
                  let group, let started = PaneProcessProbe.startDate(of: group), started <= remembered.lastSeen {
            o.rememberedSessionID = remembered.sessionID
        }
        // Nothing is typed while a switch quits Claude Code or resumes the session (#858).
        o.accountSwitchInProgress = accountSwitch.map { $0.isInProgress || $0.isResuming } ?? false
        o.resumeQueued = resumeRequestedAt != nil && resumeOffer != nil
        o.lateFor = late.update(late: isLate, at: now)
        o.hadLateLook = late.sawLate
        if let enterAt, o.agent != .antigravity {
            o.promptSubmitted = agentActivity == .busy || agentSignals.workedSince(enterAt)
        }
        return o
    }
}

/// `queue.*` and `agent.idle` on the local socket (docs/reference/api.md). Never on an SSH pane's socket: the methods
/// are not in `RemoteAPIPolicy.allowedMethods`.
@MainActor
enum PaneQueueAPI {
    static func perform(_ method: String, _ params: Params, runner: PaneQueueRunner) throws -> JSONValue? {
        switch method {
        case "queue.add":
            let (text, shell) = try instructionOrCommand(params)
            let (item, pane, position) = try runner.add(text: text, paneID: try params.string("pane"),
                                                        workspaceTitle: try params.string("workspace"),
                                                        from: try params.string("from"), shell: shell)
            return ["id": .string(item.id), "pane": .string(pane.id), "position": .number(Double(position))]
        case "queue.list":
            return try .from(runner.list())
        case "queue.cancel":
            try runner.cancel(id: try params.required("id"))
            return nil
        default:
            throw RPCError.methodNotFound(method)
        }
    }

    /// `text` (an instruction for an agent) or `command` (a shell command, #841), one of them. A shell command never
    /// comes as `text`, so an older app, which only knows `text`, refuses it instead of typing it into an agent.
    static func instructionOrCommand(_ params: Params) throws -> (text: String, shell: Bool) {
        let command = try params.string("command"), text = try params.string("text")
        switch (text, command) {
        case (let text?, nil): return (text, false)
        case (nil, let command?): return (command, true)
        default: throw RPCError.invalidParams("give either text (an instruction) or command (a shell command)")
        }
    }
}

extension AppController {
    /// `agent.idle`: panes whose agent has had nothing in progress for `minutes` (`IdlePanes`).
    func idlePanes(minutes: Int?) throws -> IdlePaneReport {
        let minutes = minutes ?? IdlePanes.defaultMinutes
        guard IdlePanes.minutesRange.contains(minutes) else {
            throw RPCError.invalidParams("minutes must be \(IdlePanes.minutesRange.lowerBound) to \(IdlePanes.minutesRange.upperBound)")
        }
        let started = paneQueue.watchedSince
        let candidates = workspaces.flatMap { workspace in
            workspace.orderedPanes.filter { $0.kind == .terminal && !$0.isClosing }.map { pane -> IdlePanes.Candidate in
                // An agent never seen working: idle since it started, at the earliest since this cmds did.
                let agentStarted = pane.terminal?.foregroundProcessGroupID.flatMap(PaneProcessProbe.startDate(of:)) ?? .distantPast
                let typing = scheduleRunner.active.contains { $0.record.pane == pane.id } || paneQueue.isTyping(in: pane)
                return IdlePanes.Candidate(pane: pane.id, workspace: workspace.id, workspaceTitle: workspace.title,
                                           agent: pane.agentUsage?.agent, activity: pane.agentActivity,
                                           subagentRunning: pane.hasRunningSubagent, inputInProgress: typing,
                                           lastWorkAt: pane.agentSignals.lastBusyAt, watchedSince: max(started, agentStarted),
                                           queued: paneQueue.waitingCount(for: pane))
            }
        }
        return IdlePanes.report(candidates, minutes: minutes, now: Date())
    }
}
