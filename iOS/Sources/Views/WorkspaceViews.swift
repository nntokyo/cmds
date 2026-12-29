import CmdsCore
import SwiftUI

/// Sidebar + detail. On iPhone (compact width) NavigationSplitView collapses into a stack.
struct MainView: View {
    @Environment(CompanionClient.self) private var client
    /// `-mockWorkspace <id>` preselects a workspace (screenshots / UI checks).
    @State private var selectedWorkspaceID: String? = UserDefaults.standard.string(forKey: "mockWorkspace")
    @State private var columnVisibility = NavigationSplitViewVisibility.automatic

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            WorkspaceListView(selection: $selectedWorkspaceID)
        } detail: {
            if let workspace = client.workspace(selectedWorkspaceID) {
                WorkspaceDetailView(workspace: workspace)
                    .id(workspace.id)
            } else {
                ContentUnavailableView {
                    Label(client.workspaces.isEmpty ? client.status.label : String(localized: "Select a workspace"),
                          systemImage: "terminal")
                } description: {
                    if case .reconnecting(_, let reason?) = client.status { Text(reason) }
                    if case .failed(let message) = client.status { Text(message) }
                }
            }
        }
        .onChange(of: client.workspaces) { _, workspaces in
            // Keep selection valid; on iPad pick the workspace selected on the Mac.
            if let id = selectedWorkspaceID, !workspaces.contains(where: { $0.id == id }) {
                selectedWorkspaceID = nil
            }
            if selectedWorkspaceID == nil, UIDevice.current.userInterfaceIdiom == .pad {
                selectedWorkspaceID = workspaces.first(where: \.selected)?.id ?? workspaces.first?.id
            }
        }
        .onChange(of: selectedWorkspaceID) { _, id in
            if id == nil { client.setVisiblePanes([]) }
        }
    }
}

/// A group's section header (#529): name, how many workspaces, and how many need you (orange); tap to open or close.
private struct GroupHeader: View {
    let name: String
    let count: Int
    let waiting: Int
    let expanded: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                Text(verbatim: name)
                    .lineLimit(1)
                Spacer()
                if waiting > 0 {
                    Label { Text(verbatim: "\(waiting)") } icon: { Image(systemName: StateMark.question.symbol) }
                        .labelStyle(.titleAndIcon)
                        .foregroundStyle(.orange)
                }
                Text(verbatim: "\(count)")
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: name))
        .accessibilityValue(GroupHeader.value(count: count, waiting: waiting, expanded: expanded))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("group-\(name)")
    }

    static func value(count: Int, waiting: Int, expanded: Bool) -> Text {
        let state = expanded ? String(localized: "Expanded") : String(localized: "Collapsed")
        let workspaces = String(AttributedString(localized: "^[\(count) workspace](inflect: true)").characters)
        guard waiting > 0 else { return Text(verbatim: "\(state), \(workspaces)") }
        return Text(verbatim: "\(state), \(workspaces), " + String(localized: "\(waiting) need input"))
    }
}

struct WorkspaceListView: View {
    @Environment(CompanionClient.self) private var client
    @Binding var selection: String?
    @State private var showingRemoteAccess = false
    @State private var showingSettings = false
    @State private var showingSchedules = UserDefaults.standard.bool(forKey: "mockShowSchedules")
    @State private var showingAssistant = UserDefaults.standard.bool(forKey: "mockShowAssistant")
    @State private var showingSignIns = UserDefaults.standard.bool(forKey: "mockShowSignIns")

    /// Groups opened or closed on the phone; the others follow the Mac (`groupCollapsed`). Never sent to the Mac.
    @State private var expanded: [String: Bool] = [:]

    private func isExpanded(_ group: String, _ members: [WorkspaceInfo]) -> Bool {
        expanded[group] ?? (members.first?.groupCollapsed != true)
    }

    private func openGroup(of id: String?) {
        guard let id, let workspace = client.workspaces.first(where: { $0.id == id }), let group = workspace.group,
              !isExpanded(group, client.workspaces.filter { $0.group == group }) else { return }
        expanded[group] = true
    }

    private func row(_ workspace: WorkspaceInfo) -> some View {
        NavigationLink(value: workspace.id) {
            WorkspaceRow(workspace: workspace, mark: client.mark(workspace),
                         agentLimits: client.agentLimits, accountLimits: client.accountLimits)
        }
        .contextMenu {
            Button {
                client.selectWorkspaceOnMac(workspace.id)
            } label: {
                Label("Show on Mac", systemImage: "desktopcomputer")
            }
        }
    }

    var body: some View {
        List(selection: $selection) {
            // The Mac's sidebar groups (#529): a section per group, in the Mac's order; ungrouped runs without a header.
            // Identified by group and first member, so a section added above another moves instead of changing.
            ForEach(WorkspaceGrouping.sections(client.workspaces), id: \.id) { section in
                if let group = section.group {
                    Section {
                        if isExpanded(group, section.workspaces) {
                            ForEach(section.workspaces) { row($0) }
                        }
                    } header: {
                        GroupHeader(name: group, count: section.workspaces.count,
                                    waiting: section.workspaces.filter { client.mark($0) == .question }.count,
                                    expanded: isExpanded(group, section.workspaces)) {
                            expanded[group] = !isExpanded(group, section.workspaces)
                        }
                    }
                } else {
                    Section { ForEach(section.workspaces) { row($0) } }
                }
            }
        }
        .overlay {
            if client.workspaces.isEmpty {
                VStack(spacing: 12) {
                    if !client.status.isLive && !isFailure { ProgressView() }
                    Text(emptyText).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .padding()
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // Older Macs do not send system stats or agent limits; show nothing rather than placeholders.
            if client.systemStats != nil || !client.agentLimits.isEmpty || showsDiagnostics {
                VStack(spacing: 8) {
                    ForEach(client.agentLimits) { limits in
                        AgentLimitsBar(limits: limits)
                    }
                    if let stats = client.systemStats { SystemStatsBar(stats: stats) }
                    #if DEBUG
                    if showsDiagnostics { ConnectionDiagnosticsRow() }
                    #endif
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
                .background(.bar)
                .overlay(alignment: .top) { Divider() }
                .opacity(client.status.isLive ? 1 : 0.5)
            }
        }
        // Another Mac: its groups start as that Mac has them.
        .onChange(of: client.target) { _, _ in expanded = [:] }
        // A workspace chosen (iPad's detail, or the Mac's choice at the start) is shown: its group opens. Only when the
        // choice changes, so the user can still close that group afterwards.
        .onChange(of: selection, initial: true) { _, id in openGroup(of: id) }
        .navigationTitle(client.macName.isEmpty ? "cmds" : client.macName)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                ConnectionStatusBadge()
            }
            if client.macHasAssistant {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showingAssistant = true } label: {
                        Image(systemName: "waveform.circle")
                            .accessibilityLabel("Ask the Assistant")
                    }
                    .accessibilityIdentifier("askAssistant")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if case .failed = client.status, let target = client.target {
                        Button("Retry") { client.connect(to: target) }
                    }
                    if client.target?.kind != .mock {
                        Button("Remote Access via SSH…", systemImage: "network") { showingRemoteAccess = true }
                        Button("Unpair This Mac", role: .destructive) { client.unpair() }
                    }
                    Button("Switch Mac…") { client.disconnect() }
                    Divider()
                    if client.macSendsSchedules {
                        Button("Schedules", systemImage: "calendar.badge.clock") { showingSchedules = true }
                            .accessibilityIdentifier("schedulesMenuItem")
                    }
                    if client.macSharesSignIns {
                        Button("Sign-ins", systemImage: "key") { showingSignIns = true }
                            .accessibilityIdentifier("signInsMenuItem")
                    }
                    Button("Settings…", systemImage: "textformat.size") { showingSettings = true }
                        .accessibilityIdentifier("settingsMenuItem")
                    #if DEBUG
                    if client.target?.kind != .mock { TransportModeMenu() }
                    #endif
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .accessibilityLabel("More")
                }
                .accessibilityIdentifier("moreMenu")
            }
        }
        .sheet(isPresented: $showingRemoteAccess) {
            if let target = client.target {
                RemoteAccessView(targetID: target.id, macName: client.macName)
            }
        }
        .sheet(isPresented: $showingSettings) { TerminalSettingsView() }
        .sheet(isPresented: $showingSchedules) { SchedulesView().environment(client) }
        .sheet(isPresented: $showingAssistant) { AssistantView().environment(client) }
        // A Siri or Shortcuts request (#243 P3c): the assistant screen sends it once the Mac is connected.
        .onChange(of: AssistantInbox.shared.pending, initial: true) { _, request in
            if request != nil { showingAssistant = true }
        }
        .sheet(isPresented: $showingSignIns) { SignInsView().environment(client) }
    }

    /// Debug builds connected to a real Mac show the connection diagnostics row.
    private var showsDiagnostics: Bool {
        #if DEBUG
        return client.target?.kind != .mock
        #else
        return false
        #endif
    }

    private var isFailure: Bool {
        if case .failed = client.status { return true }
        return false
    }

    private var emptyText: String {
        switch client.status {
        case .failed(let message): return message
        case .reconnecting(_, let reason): return [client.status.label, reason].compactMap { $0 }.joined(separator: "\n")
        case .connected: return String(localized: "No workspaces")
        default: return client.status.label
        }
    }
}

struct WorkspaceRow: View {
    let workspace: WorkspaceInfo
    let mark: StateMark?
    var agentLimits: [AgentLimits] = []
    var accountLimits: [ServerMessage.State.AccountLimit] = []

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: mark?.symbol ?? "circle")
                .font(.system(size: mark == nil ? 9 : 13, weight: mark == nil ? .regular : .semibold))
                .foregroundStyle(mark?.tint ?? Color.secondary.opacity(0.3))
                .frame(width: 14, height: 14)
                .padding(.top, 3)
                .accessibilityLabel(mark?.text ?? "")
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(DefaultTitle.localized(workspace.title)).font(.headline).lineLimit(1)
                    if workspace.selected {
                        Image(systemName: "desktopcomputer")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Active on Mac")
                    }
                    Spacer()
                    if workspace.panes.count > 1 {
                        Text(verbatim: "\(workspace.panes.count)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                if let branch = workspace.gitBranch {
                    BranchLine(branch: branch, workspace: workspace)
                }
                if let cwd = workspace.workingDirectory {
                    Text(cwd)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                if !workspace.ports.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(workspace.ports, id: \.self) { port in
                            Text(verbatim: ":\(port)")
                                .font(.caption2.monospaced())
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(.blue.opacity(0.15), in: Capsule())
                        }
                    }
                }
                if let agent = workspace.primaryAgent {
                    AgentSummaryLine(usage: agent.usage, limits: agentLimits.limits(for: agent.usage.agent, account: agent.pane.account)?.limits,
                                     account: agent.pane.account,
                                     accountLimit: accountLimits.first { $0.name == agent.pane.account })
                }
                if workspace.cpuPercent != nil || workspace.memoryBytes != nil {
                    WorkspaceUsageLine(cpuPercent: workspace.cpuPercent, memoryBytes: workspace.memoryBytes)
                }
                if let note = workspace.notificationText, !note.isEmpty {
                    let level = workspace.notificationLevel ?? .info
                    Text(level.decorate(note))
                        .font(.caption)
                        .foregroundStyle(Self.color(of: level, mark: mark))
                        .lineLimit(2)
                }
            }
        }
        .padding(.vertical, 2)
    }

    /// As in the Mac's sidebar (#174 G21): success green, a warning by its ⚠︎, error red, else the colour of its mark (#1364).
    static func color(of level: NotificationLevel, mark: StateMark?) -> Color {
        switch level {
        case .success: return .green
        case .warning: return .primary
        case .error: return .red
        case .info: return mark?.tint ?? .secondary
        }
    }
}

/// The branch with what the Mac's sidebar shows after it (#174 G25): changes and commits ahead / behind (`±3 ↑1 ↓2`),
/// the pull request and its checks (`#405 ✓`), and `⚠︎N` files another worktree changed too. A long branch name is
/// cut in its middle so they stay visible.
struct BranchLine: View {
    let branch: String
    let workspace: WorkspaceInfo

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 3) {
                Image(systemName: "arrow.triangle.branch")
                Text(branch).lineLimit(1).truncationMode(.middle)
            }
            .foregroundStyle(.secondary)
            .layoutPriority(0)
            if let summary = workspace.gitSummary, !summary.badge.isEmpty {
                Text(verbatim: summary.badge)
                    .foregroundStyle(Color.secondary)
                    .accessibilityLabel(Self.summaryLabel(summary))
                    .fixedSize()
            }
            if let pr = workspace.pullRequest {
                Text(verbatim: pr.badge)
                    .foregroundStyle(Self.color(of: pr))
                    .fixedSize()
            }
            if let shared = Self.sharedFiles(workspace.gitOverlaps ?? []) {
                Text(verbatim: "⚠︎\(shared)")
                    .foregroundStyle(.red)
                    .accessibilityLabel(String(localized: "\(shared) files also changed in another worktree"))
                    .fixedSize()
            }
        }
        .font(.caption.monospacedDigit())
    }

    /// Files another worktree changed too, as the Mac counts them; nil when none.
    static func sharedFiles(_ overlaps: [GitOverlap]) -> Int? {
        let listed = Set(overlaps.flatMap(\.files)).count
        guard listed > 0 else { return nil }
        return max(listed, overlaps.map(\.count).max() ?? 0)
    }

    static func color(of pr: PullRequestSummary) -> Color {
        switch (pr.state, pr.checks) {
        case (.merged, _): return .purple
        case (.closed, _): return .secondary
        case (_, .failing?): return .red
        case (_, .pending?): return .secondary
        case (_, .passing?): return .green
        default: return .secondary
        }
    }

    static func summaryLabel(_ summary: GitSummary) -> String {
        var parts: [String] = []
        if summary.changes > 0 { parts.append(String(localized: "\(summary.changes) changed files")) }
        if let ahead = summary.ahead, ahead > 0 { parts.append(String(localized: "\(ahead) commits ahead")) }
        if let behind = summary.behind, behind > 0 { parts.append(String(localized: "\(behind) commits behind")) }
        return parts.joined(separator: ", ")
    }
}

/// Pane selector (tabs + split mini-map) and the selected pane's screen + input.
struct WorkspaceDetailView: View {
    @Environment(CompanionClient.self) private var client
    let workspace: WorkspaceInfo
    /// `-mockPane <id>` preselects a pane (screenshots / UI checks).
    @State private var selectedPaneID: String? = UserDefaults.standard.string(forKey: "mockPane")

    private var orderedPanes: [PaneInfo] {
        let order = workspace.layout?.paneIDsInOrder ?? []
        let byID = Dictionary(uniqueKeysWithValues: workspace.panes.map { ($0.id, $0) })
        var result = order.compactMap { byID[$0] }
        result += workspace.panes.filter { !order.contains($0.id) }
        return result
    }

    private var selectedPane: PaneInfo? {
        orderedPanes.first { $0.id == selectedPaneID } ?? orderedPanes.first(where: \.focused) ?? orderedPanes.first
    }

    var body: some View {
        VStack(spacing: 0) {
            if orderedPanes.count > 1 {
                PaneSelectorBar(workspace: workspace, panes: orderedPanes, selectedID: selectedPane?.id) { id in
                    selectedPaneID = id
                }
                Divider()
            }
            if let pane = selectedPane {
                PaneView(pane: pane)
                    .id(pane.id)
            } else {
                ContentUnavailableView("No panes", systemImage: "rectangle.dashed")
            }
        }
        .navigationTitle(workspace.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        client.selectWorkspaceOnMac(workspace.id)
                    } label: { Label("Show Workspace on Mac", systemImage: "desktopcomputer") }
                    if let pane = selectedPane {
                        Button {
                            client.selectWorkspaceOnMac(workspace.id)
                            client.focusPaneOnMac(pane.id)
                        } label: { Label("Focus Pane on Mac", systemImage: "scope") }
                    }
                } label: {
                    Image(systemName: "desktopcomputer")
                }
            }
        }
        .onAppear(perform: syncSubscription)
        .onChange(of: selectedPane?.id) { _, _ in syncSubscription() }
        .onDisappear { client.setViewedPane(nil, workspaceID: nil) }
    }

    private func syncSubscription() {
        guard let pane = selectedPane else { return }
        client.setVisiblePanes(pane.kind == .terminal ? [pane.id] : [])
        client.setViewedPane(pane.id, workspaceID: workspace.id)
    }
}

/// The marks of the Mac's sidebar, in the same words and colours (#1364).
extension StateMark {
    var tint: Color {
        switch ink {
        case .orange: .orange
        case .red: .red
        case .green: .green
        case .blue: .blue
        case .accent: .accentColor
        case .grey: .secondary
        }
    }

    var text: String {
        switch self {
        case .question: String(localized: "Needs Input", comment: "state: an agent waits for the user's answer or permission")
        case .failure: String(localized: "Failed")
        case .finished: String(localized: "Done")
        case .notice: String(localized: "Notice", comment: "state: a bell or a program's notice, not seen yet")
        case .working: String(localized: "Working", comment: "state: the agent is busy")
        case .idle: String(localized: "Idle", comment: "state: the agent waits for the next prompt")
        case .stopped: String(localized: "Stopped", comment: "state: the agent exited")
        }
    }
}
