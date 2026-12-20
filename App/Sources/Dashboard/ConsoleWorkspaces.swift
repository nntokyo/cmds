import AppKit
import CmdsCore
import SwiftUI

/// What the console's Workspaces tab shows (#1118): every workspace in the sidebar's order, by group, with its folder
/// and branch, its panes, its agents with their state and since when, and what runs in its terminals. Read from the
/// workspaces and the team board, as the overview is.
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
        /// Panes by kind, in the order the tab shows them.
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

    /// What the tab's buttons and menus do (`ConsoleViewController`).
    struct Actions {
        var go: (String) -> Void
        var rename: (String) -> Void
        /// To a group by name; nil: out of its group.
        var moveToGroup: (String, String?) -> Void
        var newGroup: (String) -> Void
        var close: (String) -> Void
        /// An agent's command ("claude", "codex") started in the workspace.
        var start: (String, String) -> Void
        /// Agent panes: talk to it in the chat, show its pane, stop its turn.
        var talk: (String) -> Void
        var showPane: (String) -> Void
        var stop: (String) -> Void
        /// A closed workspace opened again, by its `Closed.id`.
        var reopen: (Int) -> Void
    }

    /// The agent commands the tab offers to start, with their names.
    static let startable: [(command: String, name: String)] = [("claude", "Claude Code"), ("codex", "Codex")]
}

@MainActor
extension ConsoleWorkspaces {
    /// `stopped`: panes whose Stop was pressed a moment ago (no second Stop while the Esc takes effect).
    static func read(_ controller: AppController, stopped: Set<String> = []) -> ConsoleWorkspaces {
        // Every pane the board knows, shells too (`all`); the console reads every few seconds itself. The rest from the
        // workspaces themselves (not `listWorkspaces`, which probes every pane's processes again).
        let members = controller.teamBoard.info(all: true, group: nil, caller: nil, forAgent: false, keepsTimer: false).members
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

@MainActor
final class ConsoleWorkspacesModel: ObservableObject {
    @Published var snapshot: ConsoleWorkspaces?
}

/// The console's Workspaces tab.
@MainActor
struct ConsoleWorkspacesView: View {
    @ObservedObject var model: ConsoleWorkspacesModel
    let actions: ConsoleWorkspaces.Actions

    var body: some View {
        if let snapshot = model.snapshot {
            if snapshot.workspaces.isEmpty && snapshot.closed.isEmpty {
                Text("No workspaces")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(snapshot.sections) { section in
                            if let group = section.group {
                                GroupTitle(name: group, count: section.workspaces.count)
                                    .padding(.top, 6)
                            }
                            ForEach(section.workspaces) { workspace in
                                WorkspaceCard(workspace: workspace, groups: snapshot.groups, actions: actions)
                            }
                        }
                        if !snapshot.closed.isEmpty {
                            ClosedList(closed: snapshot.closed, actions: actions)
                                .padding(.top, snapshot.workspaces.isEmpty ? 0 : 10)
                        }
                    }
                    .padding(12)
                }
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel(String(localized: "Reading the console", comment: "console (#1118): VoiceOver while its first read is pending"))
        }
    }
}

@MainActor
private struct GroupTitle: View {
    let name: String
    let count: Int

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "folder")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(name)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(verbatim: "\(count)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "\(name), \(count) workspaces", comment: "console workspaces (#1118): VoiceOver for a group's title: its name and how many workspaces it has"))
        .accessibilityAddTraits(.isHeader)
    }
}

@MainActor
private struct WorkspaceCard: View {
    let workspace: ConsoleWorkspaces.Workspace
    let groups: [String]
    let actions: ConsoleWorkspaces.Actions

    /// Its name for VoiceOver, with what the marks beside it show (the button's label replaces theirs).
    private var accessibilityTitle: String {
        var title = workspace.title
        if workspace.selected {
            title = String(localized: "\(title), shown", comment: "console workspaces (#1118): VoiceOver for the workspace shown now")
        }
        if workspace.attention {
            title = String(localized: "\(title), has a notification", comment: "console workspaces (#1118): VoiceOver for a workspace with a notification")
        }
        return title
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button { actions.go(workspace.id) } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(workspace.selected ? Color.accentColor : Color.clear)
                            .overlay(Circle().strokeBorder(Color.secondary.opacity(workspace.selected ? 0 : 0.6), lineWidth: 1))
                            .frame(width: 8, height: 8)
                        Text(workspace.title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        if workspace.attention {
                            Image(systemName: "bell.fill")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                                .accessibilityHidden(true)  // said in the button's label
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(String(localized: "Go to this workspace", comment: "console workspaces (#1118): tooltip of a workspace's name"))
                .accessibilityLabel(accessibilityTitle)
                Menu {
                    WorkspaceMenu(workspace: workspace, groups: groups, actions: actions)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(String(localized: "Workspace actions", comment: "console workspaces (#1118): tooltip and VoiceOver of a workspace's menu button"))
                .accessibilityLabel(String(localized: "Actions for \(workspace.title)", comment: "console workspaces (#1118): VoiceOver of a workspace's menu button"))
            }
            // The folder unless the title is its name already (a workspace named after its folder, `~`).
            let place = workspace.place == workspace.title ? nil : workspace.place
            let location = [place, workspace.branch].compactMap { $0?.isEmpty == false ? $0 : nil }
            if !location.isEmpty {
                Text(location.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            PaneCounts(workspace: workspace)
            if let starting = workspace.starting {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(String(localized: "Starting \(starting)…", comment: "console workspaces (#1118): a Start waits for a terminal's prompt to type the agent's command"))
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            } else if let name = workspace.notStarted {
                Label {
                    Text(String(localized: "\(name) did not start: no terminal was ready in time", comment: "console workspaces (#1118): a Start dropped after 30 s without a ready shell prompt"))
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            ForEach(workspace.agents) { agent in
                AgentLine(agent: agent, actions: actions)
            }
            if workspace.agents.isEmpty {
                ShellLine(workspace: workspace)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.background.secondary))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(workspace.selected ? Color.accentColor.opacity(0.6) : Color(nsColor: .separatorColor),
                              lineWidth: workspace.selected ? 1.2 : 0.5)
        )
        .contextMenu {
            WorkspaceMenu(workspace: workspace, groups: groups, actions: actions)
        }
    }
}

/// A workspace's commands, in its menu button and its context menu.
@MainActor
private struct WorkspaceMenu: View {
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
private struct PaneCounts: View {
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

/// An agent of the workspace: a click talks to it in the chat (or shows its pane); Stop while it works.
@MainActor
private struct AgentLine: View {
    let agent: ConsoleWorkspaces.Agent
    let actions: ConsoleWorkspaces.Actions

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Button { actions.talk(agent.id) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Circle().fill(agent.state.color).frame(width: 7, height: 7)
                        Text(agent.name)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                        Text(agent.state.label)
                            .font(.caption)
                            .foregroundStyle(agent.state.color)
                        Spacer(minLength: 4)
                        Text(agent.since, style: .relative)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    if let detail = agent.detail, !detail.isEmpty {
                        Text(detail)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .padding(.leading, 13)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(String(localized: "Talk to this agent in the chat", comment: "console workspaces (#1118): tooltip of an agent"))
            .accessibilityElement(children: .combine)
            .accessibilityLabel(String(localized: "\(agent.name), \(agent.state.label), \(ConsoleWorkspaces.spoken(since: agent.since))", comment: "console workspaces (#1118): VoiceOver for an agent: its name, state and for how long (5 minutes)"))
            .accessibilityValue(agent.detail ?? "")
            if agent.canStop {
                Button { actions.stop(agent.id) } label: {
                    Image(systemName: "stop.circle")
                }
                .buttonStyle(.borderless)
                .help(String(localized: "Stop the agent's turn (Esc in the CLI)", comment: "chat view (#593): Stop button"))
                .accessibilityLabel(String(localized: "Stop \(agent.name)", comment: "console workspaces (#1118): VoiceOver of an agent's Stop button"))
            }
        }
        .contextMenu {
            Button(String(localized: "Talk in Chat", comment: "console workspaces (#1118): an agent's context menu")) { actions.talk(agent.id) }
            Button(String(localized: "Show Pane")) { actions.showPane(agent.id) }
            if agent.canStop {
                Divider()
                Button(String(localized: "Stop", comment: "chat view (#593): stop the agent's turn")) { actions.stop(agent.id) }
            }
        }
    }
}

/// Workspaces closed in this run of cmds, newest first, each with Reopen (File › Reopen Closed Workspace opens the
/// newest).
@MainActor
private struct ClosedList: View {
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
private struct ShellLine: View {
    let workspace: ConsoleWorkspaces.Workspace

    var body: some View {
        if !workspace.programs.isEmpty {
            Text(String(localized: "Running: \(workspace.programs.joined(separator: ", "))", comment: "console workspaces (#1118): programs running in a workspace's terminals"))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        } else if let at = workspace.lastCommandAt {
            HStack(spacing: 4) {
                Text(String(localized: "Since the last command", comment: "console workspaces (#1118): followed by the time since a command last finished in a workspace's terminals (2 sec)"))
                Text(at, style: .relative)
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
    /// "5 minutes": how long since `date`, for VoiceOver.
    static func spoken(since date: Date, now: Date = Date()) -> String {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.maximumUnitCount = 1
        formatter.allowedUnits = [.day, .hour, .minute, .second]
        return formatter.string(from: max(0, now.timeIntervalSince(date)).rounded()) ?? ""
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
        return paneID
    }

    /// At launch, once the pane queue is read: a Start left by a cmds that quit before it was typed is taken out (not
    /// typed later by itself), and a Start that runs out of time is reported.
    static func installStartHandling(_ controller: AppController) {
        controller.paneQueue.cancelWaiting(from: startSource)
        // A launch on a local model (#1121) left by a cmds that quit is not typed later either.
        controller.paneQueue.cancelWaiting(from: AppController.localModelLaunchSource)
        controller.paneQueue.onLapsed = { [weak controller] item in
            guard let controller else { return }
            if item.from == AppController.localModelLaunchSource { return controller.localModelLaunchLapsed(item) }
            guard item.from == startSource else { return }
            startLapsed(item, controller: controller)
        }
        controller.paneQueue.onEnded = { [weak controller] item, outcome in
            guard let controller else { return }
            if item.from == AppController.localModelLaunchSource { return controller.localModelLaunchEnded(item, outcome) }
            guard item.from == startSource else { return }
            startEnded(item, outcome, controller: controller)
        }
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
    /// What `debug.console` gives of the Workspaces tab's closed workspaces (tests only).
    var debugClosedJSON: JSONValue {
        .array(closed.map { entry in
            .object(["id": .number(Double(entry.id)), "title": .string(entry.title), "place": entry.place.map(JSONValue.string) ?? .null,
                     "group": entry.group.map(JSONValue.string) ?? .null, "panes": .number(Double(entry.panes)),
                     "agents": .number(Double(entry.agents))])
        })
    }

    /// What `debug.console` gives of the Workspaces tab (tests only).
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
