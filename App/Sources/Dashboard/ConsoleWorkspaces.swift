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
    }

    var workspaces: [Workspace]
    /// The sidebar's groups, in order (Move to Group).
    var groups: [String]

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
    }

    /// The agent commands the tab offers to start, with their names.
    static let startable: [(command: String, name: String)] = [("claude", "Claude Code"), ("codex", "Codex")]
}

@MainActor
extension ConsoleWorkspaces {
    static func read(_ controller: AppController) -> ConsoleWorkspaces {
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
                // Read now, as the chat's Stop is: only a turn cmds sees under way can be stopped (not Codex, whose
                // screen the chat does not read, nor a subagent's run after the turn).
                let canStop = member.state == .working && controller.pane(id: member.pane)?.chatAgentWorking == true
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
        return ConsoleWorkspaces(workspaces: workspaces, groups: groups)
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
            if snapshot.workspaces.isEmpty {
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
        .accessibilityElement(children: .combine)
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
                .accessibilityLabel(String(localized: "Workspace actions", comment: "console workspaces (#1118): tooltip and VoiceOver of a workspace's menu button"))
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
            .accessibilityLabel(String(localized: "\(agent.name), \(agent.state.label)", comment: "console workspaces (#1118): VoiceOver for an agent: its name and state"))
            .accessibilityValue(agent.detail ?? "")
            if agent.canStop {
                Button { actions.stop(agent.id) } label: {
                    Image(systemName: "stop.circle")
                }
                .buttonStyle(.borderless)
                .help(String(localized: "Stop the agent's turn (Esc in the CLI)", comment: "chat view (#593): Stop button"))
                .accessibilityLabel(String(localized: "Stop", comment: "chat view (#593): stop the agent's turn"))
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
    /// What a Start keeps in the pane queue (`PaneQueue.Item.from`).
    static let startSource = "console.start"
    /// A Start not typed by then is taken out: the shell never got ready (another program, a nested shell, no shell
    /// integration), and an agent must not start minutes later by itself.
    static let startDeadline: TimeInterval = 30

    /// The agent each workspace waits to start (a Start in its queue), by workspace id.
    static func startsWaiting(_ controller: AppController) -> [String: String] {
        var waiting: [String: String] = [:]
        for item in controller.paneQueue.queue.items where item.from == startSource {
            guard let pane = controller.workspaces.lazy.flatMap(\.orderedPanes).first(where: { $0.scheduleTag == item.paneTag })
            else { continue }
            waiting[pane.workspaceID] = startable.first { $0.command == item.text }?.name ?? item.text
        }
        return waiting
    }

    /// Starts `command` (an agent's, "claude") in the workspace, once at a time: typed at the prompt of one of its
    /// terminals on this Mac that runs nothing (the focused one first; one whose agent exited counts) and has nothing
    /// waiting, else of a new terminal split off beside it in its folder, which keeps the keyboard where it is. The pane
    /// queue types it only once the shell waits at an empty prompt (#841); not typed within `startDeadline`, it is
    /// taken out. The pane it goes to.
    @discardableResult
    static func start(_ command: String, in workspaceID: String, controller: AppController) throws -> String {
        guard let workspace = controller.workspace(id: workspaceID) else {
            throw RPCError.notFound("workspace not found: \(workspaceID)")
        }
        if startsWaiting(controller)[workspaceID] != nil {
            throw RPCError.invalidParams("an agent is already starting in this workspace")
        }
        let members = controller.teamBoard.info(all: true, group: nil, caller: nil, forAgent: false, keepsTimer: false).members
        let idle = Set(members.filter { member in
            member.workspace == workspaceID
                && ((member.kind == .terminal && member.program == nil) || (member.kind.isAgent && member.state == .stopped))
        }.map(\.pane))
        // Read now (the board's sample can be seconds old): nothing waiting for it, and a prompt cmds can tell is ready.
        let terminals = workspace.orderedPanes.filter { pane in
            AppController.isScheduleTarget(pane) && idle.contains(pane.id) && controller.paneQueue.waitingCount(for: pane) == 0
                && (pane.lastCommand != nil || pane.terminal?.shellPromptState?.atPrompt == true)
        }
        let paneID: String
        var opened: String?
        if let pane = terminals.first(where: { $0.id == workspace.focusedPaneID }) ?? terminals.first {
            paneID = pane.id
        } else {
            guard let folder = workspace.agentStartFolder else {
                throw RPCError.invalidParams("the workspace has no folder on this Mac to start an agent in")
            }
            // Beside the focused pane when it is on this Mac, else beside a local one; in the folder found, so an SSH
            // pane next to it does not make the new terminal an SSH one.
            let local = workspace.orderedPanes.filter { $0.ssh == nil && !$0.isClosing }
            let beside = local.first { $0.id == workspace.focusedPaneID } ?? local.first ?? workspace.focusedPane
            paneID = try controller.split(paneID: beside?.id, direction: .right, kind: .terminal, cwd: folder, focus: false).id
            opened = paneID
        }
        let item: PaneQueue.Item
        do {
            item = try controller.paneQueue.add(text: command, paneID: paneID, from: startSource, shell: true).item
        } catch {
            // The terminal opened for it is not left behind empty.
            if let opened { try? controller.closePane(id: opened) }
            throw error
        }
        let id = item.id
        DispatchQueue.main.asyncAfter(deadline: .now() + startDeadline) { [weak controller] in
            MainActor.assumeIsolated { try? controller?.paneQueue.cancel(id: id) }
        }
        return paneID
    }

    /// A Start left in the queue by a cmds that quit before it was typed: taken out at launch, not typed later.
    static func dropLeftoverStarts(_ controller: AppController) {
        controller.paneQueue.cancelWaiting(from: startSource)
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
            return .object(object)
        })
    }
}
#endif
