import AppKit
import CmdsCore
import SwiftUI

/// What the dashboard's Workspaces section shows (#1118, #1152; the Dashboard window and the console's overview): every
/// workspace in the sidebar's order, by group, with its folder and branch, its panes, its agents with their state and
/// since when, and what runs in its terminals. Read from the workspaces and the team board, as the rest of the
/// dashboard is.
struct ConsoleWorkspaces: Equatable {
    struct Agent: Identifiable, Equatable {
        var id: String          // pane id
        /// As the board names it ("Claude", "Codex"), numbered when the workspace has two of a kind ("Claude 2").
        var name: String
        var state: MemberState
        var since: Date
        /// The question's heading, the error's label, or the last line shown.
        var detail: String?
        /// Its turn can be stopped now, as the chat's Stop does (Esc): an agent whose screen cmds reads says it works.
        var canStop = false
    }

    struct Workspace: Identifiable, Equatable {
        var id: String
        var title: String
        var group: String?
        var selected: Bool
        /// The folder's name, or the SSH host.
        var place: String?
        var branch: String?
        var attention: Bool
        /// Panes by kind, in the order its card shows them.
        var terminals = 0, browsers = 0, previews = 0, files = 0
        var agents: [Agent]
        /// Programs running in its terminals that are not agents (a dev server, a build), by name.
        var programs: [String]
        /// When a command last finished in one of its terminals, and its exit code.
        var lastCommandAt: Date?
        var lastExit: Int?
        /// An agent can be started in it: a terminal on this Mac, or its folder on this Mac for a new one.
        var canStart = true
        /// The agent a Start waits to type in it ("Claude Code"), until the shell is ready.
        var starting: String?
        /// The agent a Start was dropped for lately: no terminal got ready in time.
        var notStarted: String?
    }

    var workspaces: [Workspace]
    /// The sidebar's groups, in order (Move to Group).
    var groups: [String]

    /// A workspace closed in this run of cmds, to open again (`AppController.closedWorkspaces`), newest first.
    struct Closed: Identifiable, Equatable {
        var id: Int
        var title: String
        var place: String?
        var group: String?
        var panes: Int
        var agents: Int
        var at: Date
    }

    var closed: [Closed] = []

    /// A run of workspaces of one group (or of none) as the sidebar keeps them together.
    struct Section: Identifiable {
        var id: String
        var group: String?
        var workspaces: [Workspace]
    }

    var sections: [Section] {
        ConsoleWorkspaceOrder.runs(workspaces, group: \.group).enumerated().map { index, run in
            Section(id: "\(index)-\(run.group ?? "")", group: run.group, workspaces: run.items)
        }
    }

    /// What the section's buttons and menus do (`ConsoleViewController`, `DashboardWindowController`).
    struct Actions {
        var go: (String) -> Void
        var rename: (String) -> Void
        /// To a group by name; nil: out of its group.
        var moveToGroup: (String, String?) -> Void
        var newGroup: (String) -> Void
        var close: (String) -> Void
        /// An agent's command ("claude", "codex") started in the workspace.
        var start: (String, String) -> Void
        /// Agent panes: talk to it in the chat (the console only; nil in the Dashboard window, which has no chat), show
        /// its pane, stop its turn.
        var talk: ((String) -> Void)?
        var showPane: (String) -> Void
        var stop: (String) -> Void
        /// A closed workspace opened again, by its `Closed.id`.
        var reopen: (Int) -> Void
    }

    /// Posted when an agent was started or stopped from a workspace card: the other dashboard (the window, the
    /// console's overview) reads again soon, as the team board would only see it at its next read.
    static let didAct = Notification.Name("cmdsDashboardWorkspacesDidAct")

    /// The agent commands the section offers to start, with their names.
    static let startable: [(command: String, name: String)] = [("claude", "Claude Code"), ("codex", "Codex")]
}

@MainActor
extension ConsoleWorkspaces {
    /// `stopped`: panes whose Stop was pressed a moment ago (no second Stop while the Esc takes effect; by default the
    /// ones `stopTurn` pressed). `members`: the team board read already, shells too (the dashboard reads it once for
    /// both); nil reads it here.
    static func read(_ controller: AppController, stopped: Set<String>? = nil, members: [TeamMember]? = nil) -> ConsoleWorkspaces {
        // Every pane the board knows, shells too (`all`); the dashboard reads every few seconds itself. The rest from
        // the workspaces themselves (not `listWorkspaces`, which probes every pane's processes again).
        let members = members ?? controller.teamBoard.info(all: true, group: nil, caller: nil, forAgent: false, keepsTimer: false).members
        let stopped = stopped ?? stopsPending()
        let byWorkspace = Dictionary(grouping: members, by: \.workspace)
        let starting = startsWaiting(controller)
        var groups: [String] = []
        let workspaces = controller.workspaces.map { source -> Workspace in
            if let group = source.group, !groups.contains(group) { groups.append(group) }
            let own = byWorkspace[source.id] ?? []
            var seen = Set<String>()
            var agents = own.filter { $0.kind.isAgent && seen.insert($0.pane).inserted }.map { member in
                // The agents whose turn the chat's Stop can end (Esc once their screen says they work; checked again on
                // the click): Claude Code and Antigravity on this Mac. Not Codex, whose screen the chat does not read,
                // nor a subagent's run after the turn (`background`).
                let canStop = member.state == .working && (member.kind == .claude || member.kind == .antigravity)
                    && controller.pane(id: member.pane)?.ssh == nil && !stopped.contains(member.pane)
                return Agent(id: member.pane, name: member.agent ?? member.program ?? member.kind.rawValue,
                             state: member.state, since: member.since,
                             detail: member.question?.heading ?? member.error?.label ?? member.last, canStop: canStop)
            }
            // Two of one kind numbered in the order their panes opened, as the chat's menu names them ("Claude 2").
            // Pane ids are "p" and a number given in order of opening.
            let byName = Dictionary(grouping: agents, by: \.name).mapValues { same in
                same.map(\.id).sorted { ($0.count, $0) < ($1.count, $1) }
            }
            for index in agents.indices {
                let same = byName[agents[index].name] ?? []
                if same.count > 1, let number = same.firstIndex(of: agents[index].id) { agents[index].name += " \(number + 1)" }
            }
            let shells = own.filter { !$0.kind.isAgent }
            let last = shells.compactMap(\.lastCommand).max { $0.finishedAt < $1.finishedAt }
            var workspace = Workspace(id: source.id, title: source.displayTitle, group: source.group,
                                      selected: source.id == controller.selectedWorkspaceID,
                                      place: source.remoteHost ?? source.workingDirectory.map { ConsoleWorkspaceOrder.folderName($0) },
                                      branch: source.gitBranch, attention: source.attention || source.notificationText != nil,
                                      agents: ConsoleWorkspaceOrder.agents(agents, state: \.state, since: \.since),
                                      programs: Array(Set(shells.compactMap(\.program))).sorted(),
                                      lastCommandAt: last?.finishedAt, lastExit: last?.exitCode)
            workspace.canStart = source.agentStartFolder != nil
            workspace.starting = starting[source.id]
            workspace.notStarted = starting[source.id] == nil ? notStartedLately(in: source.id) : nil
            for pane in source.orderedPanes {
                switch pane.kind {
                case .terminal: workspace.terminals += 1
                case .browser: workspace.browsers += 1
                case .preview: workspace.previews += 1
                case .files: workspace.files += 1
                }
            }
            return workspace
        }
        let closed = controller.closedWorkspaces.entries.map { entry in
            Closed(id: entry.id, title: entry.title, place: entry.place, group: entry.group, panes: entry.panes,
                   agents: entry.agents, at: entry.at)
        }
        return ConsoleWorkspaces(workspaces: workspaces, groups: groups, closed: closed)
    }
}

/// A group's title over its workspaces; nil: the workspaces outside any group (titled too when the sidebar has
/// groups, so they do not read as part of the group above them).
@MainActor
struct GroupTitle: View {
    let name: String?
    let count: Int

    private var title: String {
        name ?? String(localized: "Not in a Group", comment: "dashboard workspaces (#1152): the title over the workspaces outside any sidebar group")
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: name == nil ? "tray" : "folder")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(verbatim: title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(verbatim: "\(count)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "\(title), \(count) workspaces", comment: "console workspaces (#1118): VoiceOver for a group's title: its name and how many workspaces it has"))
        .accessibilityAddTraits(.isHeader)
    }
}

/// A workspace's commands, in its menu button and its context menu.
@MainActor
struct WorkspaceMenu: View {
    let workspace: ConsoleWorkspaces.Workspace
    let groups: [String]
    let actions: ConsoleWorkspaces.Actions

    var body: some View {
        Button(String(localized: "Go to Workspace", comment: "console workspaces (#1118): menu item")) { actions.go(workspace.id) }
        Button(String(localized: "Rename…")) { actions.rename(workspace.id) }
        Menu(String(localized: "Move to Group", comment: "sidebar context menu: submenu")) {
            ForEach(groups.filter { $0 != workspace.group }, id: \.self) { name in
                Button(name) { actions.moveToGroup(workspace.id, name) }
            }
            if groups.contains(where: { $0 != workspace.group }) { Divider() }
            Button(String(localized: "New Group…")) { actions.newGroup(workspace.id) }
            if workspace.group != nil {
                Button(String(localized: "Remove from Group")) { actions.moveToGroup(workspace.id, nil) }
            }
        }
        if workspace.canStart {
            Divider()
            ForEach(ConsoleWorkspaces.startable, id: \.command) { agent in
                Button(String(localized: "Start \(agent.name)", comment: "console workspaces (#1118): menu item; types the agent's command at a terminal's prompt in the workspace")) {
                    actions.start(workspace.id, agent.command)
                }
                .disabled(workspace.starting != nil)
            }
        }
        Divider()
        Button(String(localized: "Close Workspace")) { actions.close(workspace.id) }
    }
}

@MainActor
struct PaneCounts: View {
    let workspace: ConsoleWorkspaces.Workspace

    var body: some View {
        let counts: [(symbol: String, count: Int, label: String)] = [
            ("terminal", workspace.terminals, String(localized: "\(workspace.terminals) terminal panes", comment: "console workspaces (#1118): VoiceOver")),
            ("globe", workspace.browsers, String(localized: "\(workspace.browsers) browser panes", comment: "console workspaces (#1118): VoiceOver")),
            ("doc.text", workspace.previews, String(localized: "\(workspace.previews) preview panes", comment: "console workspaces (#1118): VoiceOver")),
            ("folder", workspace.files, String(localized: "\(workspace.files) files panes", comment: "console workspaces (#1118): VoiceOver")),
        ].filter { $0.count > 0 }
        HStack(spacing: 10) {
            ForEach(counts, id: \.symbol) { item in
                HStack(spacing: 3) {
                    Image(systemName: item.symbol)
                    Text(verbatim: "\(item.count)").monospacedDigit()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(item.label)
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
    }
}

/// Workspaces closed in this run of cmds, newest first, each with Reopen (File › Reopen Closed Workspace opens the
/// newest).
@MainActor
struct ClosedList: View {
    let closed: [ConsoleWorkspaces.Closed]
    let actions: ConsoleWorkspaces.Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(String(localized: "Recently Closed", comment: "console workspaces (#1118): the header of the workspaces closed in this run of cmds"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            ForEach(closed) { entry in
                ClosedRow(entry: entry, actions: actions)
            }
        }
    }
}

@MainActor
private struct ClosedRow: View {
    let entry: ConsoleWorkspaces.Closed
    let actions: ConsoleWorkspaces.Actions

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: entry.title)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                HStack(spacing: 4) {
                    let details = [entry.place == entry.title ? nil : entry.place, entry.group].compactMap { $0 }
                    if !details.isEmpty {
                        Text(verbatim: details.joined(separator: " · "))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Text(entry.panes == 1 ? String(localized: "1 pane") : String(localized: "\(entry.panes) panes"))
                    Text(String(localized: "closed at \(entry.at.formatted(date: .omitted, time: .shortened))", comment: "console workspaces (#1118): when a workspace was closed (a time of day)"))
                        .monospacedDigit()
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Button(String(localized: "Reopen", comment: "console workspaces (#1118): opens a closed workspace again")) {
                actions.reopen(entry.id)
            }
            .controlSize(.small)
            .help(String(localized: "Open this workspace again as it was: its panes, folders and agent sessions", comment: "console workspaces (#1118): tooltip of Reopen"))
            .accessibilityLabel(String(localized: "Reopen \(entry.title)", comment: "console workspaces (#1118): VoiceOver for Reopen with the closed workspace's name"))
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 10)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
    }
}

/// A workspace without agents: what runs in its terminals, or when a command last finished there.
@MainActor
struct ShellLine: View {
    let workspace: ConsoleWorkspaces.Workspace
    /// The dashboard's read time (#1156).
    let now: Date

    var body: some View {
        if !workspace.programs.isEmpty {
            Text(String(localized: "Running: \(workspace.programs.joined(separator: ", "))", comment: "console workspaces (#1118): programs running in a workspace's terminals"))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        } else if let at = workspace.lastCommandAt {
            HStack(spacing: 4) {
                Text(String(localized: "Since the last command", comment: "console workspaces (#1118): followed by the time since a command last finished in a workspace's terminals (2 sec)"))
                Text(verbatim: ConsoleWorkspaces.shown(at, now: now))
                    .monospacedDigit()
                if let exit = workspace.lastExit, exit != 0 {
                    Text(verbatim: "exit \(exit)")
                        .foregroundStyle(.red)
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }
}

@MainActor
extension ConsoleWorkspaces {
    /// "5 min", "1 hr, 5 min", "< 1 min": how long since `date` (or, for a time ahead, until it) at `now`, in whole
    /// minutes (#1156). `now` is the dashboard's read time (`DashboardSnapshot.at`, new once a minute), so the text
    /// changes only when the read does: a text that counts the seconds by itself laid the whole view out again every
    /// second.
    static func shown(_ date: Date, now: Date) -> String {
        let minutes = Int(min(abs(date.timeIntervalSince(now)) / 60, 1e9))
        guard minutes >= 1 else {
            return String(localized: "< 1 min", comment: "dashboard and console (#1156): how long an agent has been in its state, or until a time, when under a minute")
        }
        return formatted(minutes, by: shortFormatter, in: &shownTexts)
    }

    /// "5 minutes", "less than a minute": how long since `date` at `now`, for VoiceOver; in whole minutes as `shown`.
    static func spoken(since date: Date, now: Date) -> String {
        let minutes = Int(min(max(0, now.timeIntervalSince(date)) / 60, 1e9))
        guard minutes >= 1 else {
            return String(localized: "less than a minute", comment: "dashboard workspaces (#1156): VoiceOver for how long an agent has been in its state, when under a minute")
        }
        return formatted(minutes, by: spokenFormatter, in: &spokenTexts)
    }

    /// The texts made so far, by minutes: every card's time is made again whenever the dashboard is drawn again, and a
    /// formatter is slow next to a lookup.
    private static var shownTexts: [Int: String] = [:]
    private static var spokenTexts: [Int: String] = [:]

    private static func formatted(_ minutes: Int, by formatter: DateComponentsFormatter, in texts: inout [Int: String]) -> String {
        if let text = texts[minutes] { return text }
        let text = formatter.string(from: TimeInterval(minutes) * 60) ?? ""
        if texts.count > 2000 { texts.removeAll() }
        texts[minutes] = text
        return text
    }

    private static let shortFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .short
        formatter.maximumUnitCount = 2
        formatter.allowedUnits = [.day, .hour, .minute]
        return formatter
    }()

    private static let spokenFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.maximumUnitCount = 1
        formatter.allowedUnits = [.day, .hour, .minute]
        return formatter
    }()

    /// When Stop was pressed, by pane (the console's overview and the Dashboard window share it): as the chat's Stop,
    /// hidden for `ChatComposerView.stopAgainAfter` while the Esc takes effect (the screen still says the agent works
    /// for a moment; a second Esc would reach it at rest).
    private static var stopsPressed: [String: Date] = [:]

    /// The panes whose Stop was pressed within `ChatComposerView.stopAgainAfter`.
    static func stopsPending(now: Date = Date()) -> Set<String> {
        stopsPressed = stopsPressed.filter { now.timeIntervalSince($0.value) < ChatComposerView.stopAgainAfter }
        return Set(stopsPressed.keys)
    }

    /// An agent's turn stopped, as the chat's Stop does (Esc in its CLI); a beep when it is not working. Once per
    /// `ChatComposerView.stopAgainAfter`. True when the Esc was sent (the caller reads again now, and once more after
    /// the pause, when the button is back if the agent still works).
    @discardableResult
    static func stopTurn(of paneID: String, controller: AppController) -> Bool {
        if let at = stopsPressed[paneID], Date().timeIntervalSince(at) < ChatComposerView.stopAgainAfter { return false }
        guard let pane = controller.pane(id: paneID), pane.chatAgentWorking else {
            NSSound.beep()
            return false
        }
        controller.chatStop(pane)
        stopsPressed[paneID] = Date()
        NotificationCenter.default.post(name: didAct, object: nil)
        return true
    }

    /// What a Start keeps in the pane queue (`PaneQueue.Item.from`).
    static let startSource = "console.start"
    /// A Start not typed by then is taken out (the queue checks it by the clock, also across a sleep): the shell never
    /// got ready, and an agent must not start minutes later by itself.
    static let startDeadline: TimeInterval = 30
    /// How long a card says a Start was dropped.
    static let notStartedShown: TimeInterval = 20

    /// The tabs opened for a Start, by queue item: closed again when it is dropped and nothing was done in them.
    private static var openedForStart: [String: String] = [:]
    /// Starts dropped lately, by workspace id: the agent's name and when.
    private static var notStarted: [String: (name: String, at: Date)] = [:]
    /// A Start dropped (`startLapsed`): its tab's pane id and the agent's name, before the tab is closed (the console's
    /// chat, which waits for that agent, says so).
    static var onStartLapsed: ((_ paneID: String, _ name: String) -> Void)?
    /// A Start typed, but no agent runs in its tab `startCheckDelay` later (not installed, it exited at once, or the
    /// typing failed): its tab's pane id and the agent's name (the chat stops waiting and says so).
    static var onStartGone: ((_ paneID: String, _ name: String) -> Void)?
    /// How long after a Start is typed its agent must run in the tab (Claude Code and Codex take a few seconds).
    static let startCheckDelay: TimeInterval = 15

    /// The console's chat waits for the agent `command` starts: not for Codex, whose conversation it cannot show (it
    /// runs in its tab). Tests start other commands, waited for as Claude Code is.
    static func chatShows(_ command: String) -> Bool { command != "codex" }

    /// The agent each workspace waits to start (a Start in its queue), by workspace id.
    static func startsWaiting(_ controller: AppController) -> [String: String] {
        var waiting: [String: String] = [:]
        for item in controller.paneQueue.queue.items where item.from == startSource {
            guard let pane = controller.workspaces.lazy.flatMap(\.orderedPanes).first(where: { $0.scheduleTag == item.paneTag })
            else { continue }
            waiting[pane.workspaceID] = agentName(item.text)
        }
        return waiting
    }

    /// The agent a Start was dropped for lately in the workspace (the card says so for `notStartedShown`).
    static func notStartedLately(in workspaceID: String, now: Date = Date()) -> String? {
        guard let entry = notStarted[workspaceID], now.timeIntervalSince(entry.at) < notStartedShown else { return nil }
        return entry.name
    }

    static func agentName(_ command: String) -> String {
        startable.first { $0.command == command }?.name ?? command
    }

    /// Starts `command` (an agent's, "claude") in the workspace, once at a time, without putting a terminal in front of
    /// you: in a new terminal opened as a background tab beside the workspace's focused pane, in its folder (the
    /// layout, a zoomed pane included, stays as it is; none of your terminals is typed into). Talk to the agent in the
    /// console's chat; the tab shows its CLI. The pane queue types the command once the new shell waits at an empty
    /// prompt (#841); not typed within `startDeadline`, it is taken out (`startLapsed`). The new tab's pane id.
    @discardableResult
    static func start(_ command: String, in workspaceID: String, controller: AppController) throws -> String {
        guard let workspace = controller.workspace(id: workspaceID) else {
            throw RPCError.notFound("workspace not found: \(workspaceID)")
        }
        if startsWaiting(controller)[workspaceID] != nil {
            throw RPCError.invalidParams("an agent is already starting in this workspace")
        }
        guard let folder = workspace.agentStartFolder else {
            throw RPCError.invalidParams("the workspace has no folder on this Mac to start an agent in")
        }
        // Beside the focused pane, whose group has the keys: the tab stays in the background there.
        let panes = workspace.orderedPanes.filter { !$0.isClosing }
        guard let beside = panes.first(where: { $0.id == workspace.focusedPaneID }) ?? panes.first else {
            throw RPCError.notFound("the workspace has no pane")
        }
        // The workspace's Claude account (#438), as its terminals have it: the agent runs signed in as they are.
        let terminals = panes.filter { $0.kind == .terminal && $0.ssh == nil }
        let account = (terminals.first { $0.id == workspace.focusedPaneID } ?? terminals.first { $0.claudeAccount != nil })?
            .claudeAccount.flatMap { controller.claudeAccounts.account(named: $0) }
        let paneID = try controller.newTab(paneID: beside.id, kind: .terminal, cwd: folder, focus: false, keepsZoom: true,
                                           account: account).id
        let item: PaneQueue.Item
        do {
            item = try controller.paneQueue.add(text: command, paneID: paneID, from: startSource, shell: true,
                                                expiresAt: Date().addingTimeInterval(startDeadline)).item
        } catch {
            // The tab opened for it is not left behind empty.
            try? controller.closePane(id: paneID, refocus: false)
            throw error
        }
        // Starts typed or taken out otherwise need no tab kept for them.
        let waiting = Set(controller.paneQueue.queue.items.map(\.id))
        openedForStart = openedForStart.filter { waiting.contains($0.key) }
        openedForStart[item.id] = paneID
        notStarted[workspaceID] = nil
        NotificationCenter.default.post(name: didAct, object: nil)
        return paneID
    }

    /// At launch, once the pane queue is read: a Start left by a cmds that quit before it was typed is taken out (not
    /// typed later by itself). `AppController.installPaneQueueStarts` reports the ones that run out of time or end.
    static func installStartHandling(_ controller: AppController) {
        controller.paneQueue.cancelWaiting(from: startSource)
    }

    /// A Start's typing ended: when it failed, or no agent runs in the tab a moment after it was typed, the chat that
    /// waits for the agent stops waiting and says so.
    static func startEnded(_ item: PaneQueue.Item, _ outcome: PaneQueue.Outcome, controller: AppController) {
        openedForStart[item.id] = nil
        guard outcome != .cancelled,
              let pane = controller.workspaces.lazy.flatMap(\.orderedPanes).first(where: { $0.scheduleTag == item.paneTag })
        else { return }
        let name = agentName(item.text)
        let paneID = pane.id
        let check = { [weak controller] in
            guard let controller, let pane = controller.pane(id: paneID), let terminal = pane.terminal else { return }
            let (foreground, group) = pane.inputForeground(terminal, now: Date())
            let runs = foreground != .shell || group.map { PaneProcessProbe.agentOnTerminal(of: $0) } ?? false
            if !runs { onStartGone?(paneID, name) }
        }
        if outcome == .failed {
            onStartGone?(paneID, name)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + startCheckDelay) { MainActor.assumeIsolated { check() } }
        }
    }

    /// A Start dropped for want of a ready prompt: a beep, the card and the chat say so, and its tab is closed again
    /// when nothing was typed or run in it.
    static func startLapsed(_ item: PaneQueue.Item, controller: AppController) {
        NSSound.beep()
        let name = agentName(item.text)
        let pane = controller.workspaces.lazy.flatMap(\.orderedPanes).first { $0.scheduleTag == item.paneTag }
        if let pane {
            notStarted[pane.workspaceID] = (name, Date())
            onStartLapsed?(pane.id, name)
        }
        // Entries are pruned at the next Start, not here: another Start may lapse in the same tick.
        if let opened = openedForStart.removeValue(forKey: item.id), let pane, pane.id == opened,
           closesQuietly(pane, controller: controller) {
            try? controller.closePane(id: opened, refocus: false)
        }
    }

    /// The tab of a dropped Start can go without a trace: nothing was typed or run in it, only its own shell runs
    /// there (not a program a script started), nothing waits for it, and it is not its workspace's last pane (closing
    /// that would close the workspace).
    private static func closesQuietly(_ pane: Pane, controller: AppController) -> Bool {
        guard pane.lastCommand == nil, pane.terminal?.lastKeyDownAt == nil, controller.paneQueue.waitingCount(for: pane) == 0,
              let terminal = pane.terminal, let workspace = controller.workspace(id: pane.workspaceID),
              workspace.panes.count > 1,
              // Text on its prompt line that came without keys (dropped there) is not thrown away with it.
              terminal.shellPromptState?.isEmptyCommandLine != false else { return false }
        let (foreground, group) = pane.inputForeground(terminal, now: Date())
        guard foreground == .shell, let group else { return false }
        return PaneProcessProbe.isOwnShell(group) && !PaneProcessProbe.agentOnTerminal(of: group)
    }
}

extension Workspace {
    /// Where a new terminal for an agent would work (the console's Start, #1118): the folder of a terminal on this Mac
    /// (the focused one first), else the workspace's own folder when it is on this Mac; nil when it has neither (an SSH
    /// workspace: the pane queue does not type into SSH panes).
    var agentStartFolder: String? {
        let terminals = orderedPanes.filter { $0.kind == .terminal && $0.ssh == nil && !$0.isClosing }
        if let pane = terminals.first(where: { $0.id == focusedPaneID }) ?? terminals.first, let folder = pane.workingDirectory {
            return folder
        }
        return isRemote ? nil : workingDirectory
    }
}

#if DEBUG
extension ConsoleWorkspaces {
    /// What `debug.console` gives of the overview's closed workspaces (tests only).
    var debugClosedJSON: JSONValue {
        .array(closed.map { entry in
            .object(["id": .number(Double(entry.id)), "title": .string(entry.title), "place": entry.place.map(JSONValue.string) ?? .null,
                     "group": entry.group.map(JSONValue.string) ?? .null, "panes": .number(Double(entry.panes)),
                     "agents": .number(Double(entry.agents))])
        })
    }

    /// What `debug.console` gives of the overview's Workspaces section (tests only).
    var debugJSON: JSONValue {
        .array(workspaces.map { workspace in
            var object: [String: JSONValue] = [
                "id": .string(workspace.id), "title": .string(workspace.title), "selected": .bool(workspace.selected),
                "terminals": .number(Double(workspace.terminals)), "browsers": .number(Double(workspace.browsers)),
                "previews": .number(Double(workspace.previews)), "files": .number(Double(workspace.files)),
                "programs": .array(workspace.programs.map(JSONValue.string)), "can_start": .bool(workspace.canStart),
                "attention": .bool(workspace.attention),
                "agents": .array(workspace.agents.map { agent in
                    .object(["pane": .string(agent.id), "name": .string(agent.name), "state": .string(agent.state.rawValue),
                             "detail": agent.detail.map(JSONValue.string) ?? .null, "can_stop": .bool(agent.canStop)])
                }),
            ]
            object["group"] = workspace.group.map(JSONValue.string) ?? .null
            object["place"] = workspace.place.map(JSONValue.string) ?? .null
            object["branch"] = workspace.branch.map(JSONValue.string) ?? .null
            object["last_exit"] = workspace.lastExit.map { .number(Double($0)) } ?? .null
            object["last_command_at"] = workspace.lastCommandAt.map { .number($0.timeIntervalSince1970) } ?? .null
            object["starting"] = workspace.starting.map(JSONValue.string) ?? .null
            object["not_started"] = workspace.notStarted.map(JSONValue.string) ?? .null
            return .object(object)
        })
    }
}
#endif
