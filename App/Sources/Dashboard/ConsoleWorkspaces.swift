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

        /// Its turn can be stopped (Esc, as the chat's Stop).
        var isWorking: Bool { state == .working || state == .background }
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
        /// An agent can be started in it: it has a pane on this Mac (the queue types only into local terminals).
        var canStart = true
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
        // Every pane the board knows, shells too (`all`); the console reads every few seconds itself.
        let members = controller.teamBoard.info(all: true, group: nil, caller: nil, forAgent: false, keepsTimer: false).members
        let byWorkspace = Dictionary(grouping: members, by: \.workspace)
        var groups: [String] = []
        let workspaces = controller.listWorkspaces().map { info -> Workspace in
            if let group = info.group, !groups.contains(group) { groups.append(group) }
            let own = byWorkspace[info.id] ?? []
            var seen = Set<String>()
            var agents = own.filter { $0.kind.isAgent && seen.insert($0.pane).inserted }.map { member in
                Agent(id: member.pane, name: member.agent ?? member.program ?? member.kind.rawValue,
                      state: member.state, since: member.since,
                      detail: member.question?.heading ?? member.error?.label ?? member.last)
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
            // As the sidebar names it ("Workspace 2" in the person's language).
            let title = controller.workspace(id: info.id)?.displayTitle ?? info.title
            var workspace = Workspace(id: info.id, title: title, group: info.group, selected: info.selected,
                                      place: info.remoteHost ?? info.workingDirectory.map { ConsoleWorkspaceOrder.folderName($0) },
                                      branch: info.gitBranch, attention: info.attention || info.notificationText != nil,
                                      agents: ConsoleWorkspaceOrder.agents(agents, state: \.state, since: \.since),
                                      programs: Array(Set(shells.compactMap(\.program))).sorted(),
                                      lastCommandAt: last?.finishedAt, lastExit: last?.exitCode)
            workspace.canStart = controller.workspace(id: info.id)?.orderedPanes.contains { $0.ssh == nil && !$0.isClosing } ?? false
            for pane in info.panes {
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
                                .accessibilityLabel(String(localized: "Has a notification", comment: "console workspaces (#1118): VoiceOver for a workspace's bell"))
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(String(localized: "Go to this workspace", comment: "console workspaces (#1118): tooltip of a workspace's name"))
                .accessibilityLabel(workspace.selected
                    ? String(localized: "\(workspace.title), shown", comment: "console workspaces (#1118): VoiceOver for the workspace shown now")
                    : workspace.title)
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
            if agent.isWorking {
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
            if agent.isWorking {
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
    /// Starts `command` (an agent's, "claude") in the workspace: typed at the prompt of one of its terminals on this Mac
    /// that runs nothing (the focused one first), else of a new terminal split off a pane on this Mac (the focused one
    /// first), which keeps the keyboard where it is. Typed by the pane queue only once the shell waits at an empty
    /// prompt (#841). The pane it goes to.
    @discardableResult
    static func start(_ command: String, in workspaceID: String, controller: AppController) throws -> String {
        guard let workspace = controller.workspace(id: workspaceID) else {
            throw RPCError.notFound("workspace not found: \(workspaceID)")
        }
        let idle = Set(controller.teamBoard.info(all: true, group: nil, caller: nil, forAgent: false, keepsTimer: false).members
            .filter { $0.workspace == workspaceID && $0.kind == .terminal && $0.program == nil }.map(\.pane))
        let terminals = workspace.orderedPanes.filter { AppController.isScheduleTarget($0) && idle.contains($0.id) }
        let paneID: String
        if let pane = terminals.first(where: { $0.id == workspace.focusedPaneID }) ?? terminals.first {
            paneID = pane.id
        } else {
            // Off a pane on this Mac: one over SSH would open the new terminal on its host, where the queue does not type.
            let local = workspace.orderedPanes.filter { $0.ssh == nil && !$0.isClosing }
            guard let source = local.first(where: { $0.id == workspace.focusedPaneID }) ?? local.first else {
                throw RPCError.invalidParams("the workspace has no pane on this Mac to start an agent beside")
            }
            paneID = try controller.split(paneID: source.id, direction: .right, kind: .terminal, focus: false).id
        }
        try controller.paneQueue.add(text: command, paneID: paneID, from: nil, shell: true)
        return paneID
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
                             "detail": agent.detail.map(JSONValue.string) ?? .null])
                }),
            ]
            object["group"] = workspace.group.map(JSONValue.string) ?? .null
            object["place"] = workspace.place.map(JSONValue.string) ?? .null
            object["branch"] = workspace.branch.map(JSONValue.string) ?? .null
            object["last_exit"] = workspace.lastExit.map { .number(Double($0)) } ?? .null
            object["last_command_at"] = workspace.lastCommandAt.map { .number($0.timeIntervalSince1970) } ?? .null
            return .object(object)
        })
    }
}
#endif
