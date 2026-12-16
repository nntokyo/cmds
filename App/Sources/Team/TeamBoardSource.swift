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
    /// The display name of the other agent CLI last seen per pane ("Gemini CLI"), kept like the tracker's kind.
    private var otherAgentNames: [String: String] = [:]
    private var timer: Timer?
    private var lastRequest: Date?

    init(controller: AppController) {
        self.controller = controller
    }

    static var paneTextForAgents: Bool { UserDefaults.standard.bool(forKey: paneTextForAgentsKey) }

    /// The board. `all`: terminals too. `forAgent`: the caller is an agent's MCP server, which gets pane text only when
    /// the user allowed it (the socket cannot tell who asks: this is the user's setting, not a gate).
    func info(all: Bool, group: String?, caller: String?, forAgent: Bool) -> TeamBoardInfo {
        let now = Date()
        lastRequest = now
        startTimer()
        let paneText = !forAgent || Self.paneTextForAgents
        let members = sample(now: now, caller: caller).filter { member in
            (all || member.kind.isAgent) && (group == nil || member.group == group)
        }
        return TeamBoardInfo(members: paneText ? members : members.map(\.withoutPaneText), at: now, paneText: paneText)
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
            return
        }
        _ = sample(now: Date(), caller: nil)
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
        stability = stability.filter { open.contains($0.key) }
        otherAgentNames = otherAgentNames.filter { open.contains($0.key) }
        return members
    }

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
        let screen = kind.isAgent ? terminal.visibleText() : ""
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
        let observation = TeamBoard.Observation(
            kind: kind, agentNow: agentNow, activity: pane.agentActivity, subagentRunning: pane.hasRunningSubagent,
            foreground: foreground,
            screenOnly: kind == .agent && pane.agentActivity == .none, screenUnchangedFor: unchanged,
            choiceOnScreen: kind.isAgent && agentNow && ScheduleRunTiming.showsChoice(screen: screen),
            screen: screen, title: pane.title,
            program: foreground == .other && !agentNow ? group.flatMap(PaneProcessProbe.name(of:)) : nil,
            lastCommand: pane.lastCommand, handledLimitLines: pane.carriedLimitLines)
        let reading = TeamBoard.read(observation)
        let since = tracker.update(pane: pane.id, state: reading.state, now: now, watched: watched)
        let usage = pane.agentUsage
        let limits = usage.flatMap { usage in
            usage.limits.isEmpty ? controller.activeAgentLimits(now: now).first { $0.agent == usage.agent }?.limits : usage.limits
        }
        return TeamMember(
            pane: pane.id, tag: pane.scheduleTag, workspace: workspace.id, workspaceTitle: workspace.displayTitle,
            group: workspace.group, host: pane.ssh?.launch.host, kind: kind, agent: agentName(kind, pane: pane.id),
            account: kind == .claude ? pane.claudeAccount : nil, state: reading.state, since: since,
            error: reading.error, ask: reading.ask, contextPercent: usage?.contextUsedPercent, costUSD: usage?.costUSD,
            limits: limits, queued: controller.paneQueue.waitingCount(for: pane),
            last: TeamBoard.last(observation, state: reading.state), program: observation.program,
            lastCommand: kind == .terminal ? pane.lastCommand : nil, isSelf: pane.id == caller)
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
