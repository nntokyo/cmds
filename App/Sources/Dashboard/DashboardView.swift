import Charts
import CmdsCore
import SwiftUI

@MainActor
struct DashboardView: View {
    let snapshot: DashboardSnapshot
    /// Every workspace with its panes and agents (#1152); nil before it is read (the agents show without them then).
    var workspaces: ConsoleWorkspaces?
    /// The Mac's load, which its tile follows by itself (#1156).
    let load: DashboardLoad
    var actions: ConsoleWorkspaces.Actions?
    let onSelectPane: (String) -> Void
    /// Narrow, in the main window's console (#1118): less room around, smaller tiles.
    var compact = false

    private var askingCount: Int { snapshot.agents.count { $0.state == .asks } }
    private var failedCount: Int { snapshot.agents.count { $0.state == .error } }
    private var needsYouAgents: [DashboardSnapshot.Agent] {
        snapshot.agents.filter(\.needsYou)
    }

    private var workingCount: Int {
        snapshot.agents.filter { [.working, .background, .switching].contains($0.state) }.count
    }

    private var idleCount: Int {
        snapshot.agents.filter { $0.state == .idle }.count
    }

    private var stateCounts: [StateCount] {
        MemberState.dashboardOrder.compactMap { state in
            let count = snapshot.agents.filter { $0.state == state }.count
            return count > 0 ? StateCount(state: state, count: count) : nil
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: compact ? 14 : 20) {
                summarySection
                if !needsYouAgents.isEmpty {
                    needsYouSection
                }
                if let workspaces, let actions {
                    workspacesSection(workspaces, actions: actions)
                } else {
                    agentsSection
                }
                usageLimitsSection
                localModelsSection
                schedulesSection
                if !snapshot.orders.isEmpty {
                    ordersSection
                }
            }
            .padding(compact ? 12 : 20)
        }
        .background(.background)
    }

    private var summarySection: some View {
        VStack(spacing: 10) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: compact ? 118 : 140), spacing: 10)], spacing: 10) {
                SummaryTile(title: "Agents", value: "\(snapshot.agents.count)", tint: .primary)
                SummaryTile(
                    title: "Needs Input",
                    value: "\(askingCount)",
                    tint: askingCount > 0 ? Color.needsYou : .secondary,
                    highlighted: askingCount > 0
                )
                if failedCount > 0 { SummaryTile(title: "Failed", value: "\(failedCount)", tint: Color.failed, highlighted: true) }
                SummaryTile(title: "Working", value: "\(workingCount)", tint: workingCount > 0 ? Color.horizon : .secondary)
                SummaryTile(title: "Idle", value: "\(idleCount)", tint: .secondary)
                nextScheduleTile
                if !compact { macTile }
            }
            // Narrow (the console): the two rings take a row of their own, wider than a tile's column.
            if compact { macTile }
            // The states the tiles do not count (asks and errors apart, subagents, switching, stopped), in one bar.
            if !snapshot.agents.isEmpty { stateBarChart }
        }
    }

    private var nextScheduleTile: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Next schedule")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let next = snapshot.nextSchedule {
                Text(next.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                DashboardTime.untilText(next.at, now: snapshot.at)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            } else {
                Text("—")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 68, alignment: .topLeading)
        .padding(12)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator.opacity(0.4), lineWidth: 0.5))
        .accessibilityElement(children: .combine)
    }

    private var macTile: some View { MacTile(load: load) }

    private var needsYouSection: some View {
        // The agents' names in their workspaces ("Claude 2"), as their workspace cards name them.
        let names = Dictionary((workspaces?.workspaces ?? []).flatMap(\.agents).map { ($0.id, $0.name) },
                               uniquingKeysWith: { first, _ in first })
        return VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "To look at", count: needsYouAgents.count, tint: askingCount > 0 ? Color.needsYou : .failed)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 10, alignment: .top)], spacing: 10) {
                ForEach(needsYouAgents) { agent in
                    NeedsYouCard(agent: agent, name: names[agent.id], now: snapshot.at) { onSelectPane(agent.id) }
                }
            }
        }
    }

    private var agentsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: "Agents", count: snapshot.agents.count)
            if snapshot.agents.isEmpty {
                EmptySectionText("No active agents")
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 10, alignment: .top)], alignment: .leading, spacing: 10) {
                    // One grid for all, in the snapshot's order (needs you, working, idle, stopped); each card names
                    // its workspace, so many workspaces still fit on one screen.
                    ForEach(snapshot.agents) { agent in
                        AgentCard(agent: agent, now: snapshot.at) { onSelectPane(agent.id) }
                    }
                }
            }
        }
    }

    /// Every workspace in the sidebar's order, under its group (#1152): its card names it (a click goes to it), says
    /// where it works and its panes, and holds its agents (the ones that need you first) or what runs in its
    /// terminals; the workspaces closed lately follow, to open again. The cards of all groups share one set of columns,
    /// each card in the shortest column (`WorkspaceColumns`), so short cards leave no holes beside long ones.
    private func workspacesSection(_ workspaces: ConsoleWorkspaces, actions: ConsoleWorkspaces.Actions) -> some View {
        let agents = Dictionary(snapshot.agents.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // Titles only when the sidebar has groups: the workspaces outside them get one too, so they do not read as
        // part of the group above.
        let titled = workspaces.sections.contains { $0.group != nil }
        return VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: "Workspaces", count: workspaces.workspaces.count)
            if workspaces.workspaces.isEmpty {
                EmptySectionText("No workspaces")
            }
            // Wide (the window): two or three columns; the console: one, two when it is widened.
            WorkspaceColumns(minColumnWidth: compact ? 270 : 300) {
                ForEach(workspaces.sections) { section in
                    if titled {
                        GroupTitle(name: section.group, count: section.workspaces.count)
                            .layoutValue(key: WorkspaceColumns.IsTitle.self, value: true)
                    }
                    ForEach(section.workspaces) { workspace in
                        DashboardWorkspaceCard(workspace: workspace,
                                               agents: workspace.agents.map { agents[$0.id] ?? .init(workspace: workspace, agent: $0) },
                                               groups: workspaces.groups, actions: actions, now: snapshot.at,
                                               compact: compact, onSelectPane: onSelectPane)
                    }
                }
            }
            if !workspaces.closed.isEmpty {
                ClosedList(closed: workspaces.closed, actions: actions)
                    .padding(.top, 4)
            }
        }
    }

    private var stateBarChart: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Agents by state")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            Chart(stateCounts) { item in
                BarMark(
                    x: .value("Count", item.count),
                    y: .value("Agents", "Agents")
                )
                .foregroundStyle(by: .value("State", item.label))
            }
            .chartForegroundStyleScale([
                MemberState.asks.label: MemberState.asks.color,
                MemberState.error.label: MemberState.error.color,
                MemberState.working.label: MemberState.working.color,
                MemberState.background.label: MemberState.background.color,
                MemberState.switching.label: MemberState.switching.color,
                MemberState.idle.label: MemberState.idle.color,
                MemberState.stopped.label: MemberState.stopped.color,
            ])
            .chartXScale(domain: 0...max(snapshot.agents.count, 1))
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .chartLegend(.hidden)
            .frame(height: 16)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))

            // In rows as many as fit (the console is narrow): never cut inside a label.
            LazyVGrid(columns: [GridItem(.adaptive(minimum: compact ? 84 : 96), spacing: 14, alignment: .leading)],
                      alignment: .leading, spacing: 6) {
                ForEach(stateCounts) { item in
                    HStack(spacing: 5) {
                        Circle()
                            .fill(item.state.color)
                            .frame(width: 8, height: 8)
                        Text("\(item.label) \(item.count)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
        }
        .padding(12)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var usageLimitsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "Usage limits")
            if snapshot.accounts.isEmpty {
                EmptySectionText("No usage limits reported")
            } else {
                VStack(spacing: 8) {
                    ForEach(snapshot.accounts) { account in
                        HStack(alignment: .center, spacing: 16) {
                            Text(account.id)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                                .frame(minWidth: 110, alignment: .leading)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(alignment: .top, spacing: 18) {
                                    ForEach(account.limits, id: \.id) { limit in
                                        UsageLimitRing(limit: limit, tint: usageColor(percent: limit.usedPercent),
                                                       now: snapshot.at)
                                    }
                                }
                            }
                        }
                        .padding(12)
                        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            }
        }
    }

    /// The local model server (#1121): shown when it answers, or when it stopped answering or was chosen in Settings.
    @ViewBuilder private var localModelsSection: some View {
        if let local = snapshot.localModels {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle(title: "Local models", count: local.loaded.count)
                Text(String(localized: "Ollama \(local.version) on \(local.place)", comment: "dashboard › Local models (#1121): the server's version and where it runs"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if local.loaded.isEmpty {
                    EmptySectionText("No model in memory")
                } else {
                    VStack(spacing: 8) {
                        ForEach(local.loaded) { model in
                            LoadedModelRow(model: model, endpoint: local.endpoint, now: snapshot.at)
                        }
                    }
                }
                if !local.installed.isEmpty {
                    InstalledModels(models: local.installed, loaded: Set(local.loaded.map(\.name)))
                }
            }
        } else if let problem = snapshot.localModelsProblem {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle(title: "Local models")
                Label {
                    Text(verbatim: problem)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.caution)
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
        }
    }

    private var schedulesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "Schedules")
            if snapshot.upcoming.isEmpty {
                EmptySectionText("No upcoming schedules")
            } else {
                scheduleTimeline
            }
            if !snapshot.failures.isEmpty {
                VStack(spacing: 6) {
                    ForEach(snapshot.failures) { failure in
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.circle.fill")
                                .foregroundStyle(Color.failed)
                            Text(failure.name)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            Text(failure.reason)
                                .font(.caption)
                                .foregroundStyle(Color.failed)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            DashboardTime.sinceText(failure.at, now: snapshot.at)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.failed.opacity(0.1))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.failed.opacity(0.25), lineWidth: 1)
                        )
                    }
                }
            }
        }
    }

    private var scheduleTimeline: some View {
        let start = min(snapshot.at, snapshot.upcoming.map(\.at).min() ?? snapshot.at)
        let end = snapshot.at.addingTimeInterval(DashboardSnapshot.hoursAhead * 3600)
        let rowCount = Set(snapshot.upcoming.map(\.name)).count

        return Chart {
            RuleMark(x: .value("Now", snapshot.at))
                .foregroundStyle(.secondary.opacity(0.7))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            ForEach(snapshot.upcoming) { item in
                PointMark(
                    x: .value("Time", item.at),
                    y: .value("Schedule", item.name)
                )
                .foregroundStyle(Color.horizon)
                .symbolSize(70)
            }
        }
        .chartXScale(domain: start...end)
        .chartXAxis {
            AxisMarks(values: .stride(by: .hour, count: 2)) {
                AxisGridLine()
                AxisTick()
                AxisValueLabel(format: .dateTime.hour())
            }
        }
        .frame(height: max(96, CGFloat(rowCount) * 28 + 34))
        .padding(12)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var ordersSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "Team orders", count: snapshot.orders.count)
            VStack(spacing: 0) {
                ForEach(Array(snapshot.orders.enumerated()), id: \.element.id) { index, order in
                    HStack(spacing: 8) {
                        Image(systemName: order.outcome.iconName)
                            .foregroundStyle(order.outcome.iconColor)
                            .frame(width: 16)
                        Text("\(order.from) → \(order.to)")
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        Text(order.summary)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 8)
                        DashboardTime.sinceText(order.at, now: snapshot.at)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    if index < snapshot.orders.count - 1 {
                        Divider().padding(.leading, 36)
                    }
                }
            }
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }
}

private struct StateCount: Identifiable {
    let state: MemberState
    let count: Int
    var id: String { state.rawValue }
    var label: String { state.label }
}

/// A model in the server's memory: its name, the memory it takes (on the GPU), when the server lets it go, and Unload.
@MainActor
private struct LoadedModelRow: View {
    let model: OllamaLoadedModel
    let endpoint: OllamaEndpoint
    let now: Date
    @State private var unloading = false

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "cpu")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: model.name)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: details)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 6)
            if !LocalModelsMonitor.shared.isCloud(model.name) { unloadButton }
        }
        .padding(10)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    private var unloadButton: some View {
        Button(String(localized: "Unload", comment: "dashboard › Local models (#1121): frees the memory a model takes")) {
            unloading = true
            Task {
                do { try await LocalModelsMonitor.shared.unload(model.name, on: endpoint) } catch { NSSound.beep() }
                unloading = false
            }
        }
        .controlSize(.small)
        .disabled(unloading)
        .help(String(localized: "Free the memory this model takes; Ollama loads it again when it is used", comment: "dashboard › Local models (#1121): Unload's tooltip"))
        .accessibilityLabel(String(localized: "Unload \(model.name)", comment: "dashboard › Local models (#1121): VoiceOver of Unload"))
    }

    /// "5.2 GB in memory · 100% GPU · unloads in 4 min".
    private var details: String {
        var parts: [String] = []
        if model.size > 0 {
            parts.append(String(localized: "\(LocalModelsMonitor.gigabytes(model.size)) in memory", comment: "dashboard › Local models (#1121): the memory a loaded model takes"))
        }
        if model.size > 0, model.sizeVRAM > 0 {
            let share = Int((Double(model.sizeVRAM) / Double(model.size) * 100).rounded())
            parts.append(String(localized: "\(share)% GPU", comment: "dashboard › Local models (#1121): the share of a loaded model on the GPU"))
        }
        if let expires = model.expires, expires > now {
            let formatter = RelativeDateTimeFormatter()
            formatter.unitsStyle = .short
            parts.append(String(localized: "unloads \(formatter.localizedString(for: expires, relativeTo: now))", comment: "dashboard › Local models (#1121): when Ollama frees a loaded model (in 4 min)"))
        }
        return parts.joined(separator: " · ")
    }
}

/// The installed models, folded: how many, then each with its size and kind.
@MainActor
private struct InstalledModels: View {
    let models: [OllamaModel]
    let loaded: Set<String>
    @State private var expanded = LocalModelsMonitor.listsExpanded

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(models) { model in
                    HStack(spacing: 6) {
                        Text(verbatim: model.name)
                            .font(.caption.weight(loaded.contains(model.name) ? .semibold : .regular))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if model.isCloud {
                            // Its prompts go to Ollama's cloud service: cmds asks it only when told to.
                            Text(String(localized: "cloud", comment: "dashboard › Local models (#1121): a model that runs on Ollama's cloud service"))
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 4)
                                .background(Color.secondary.opacity(0.15), in: Capsule())
                        }
                        Spacer(minLength: 6)
                        Text(verbatim: facts(model))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.top, 4)
        } label: {
            Text(String(localized: "\(models.count) installed", comment: "dashboard › Local models (#1121): how many models the server has"))
                .font(.subheadline)
        }
    }

    /// "7.6B · Q4_K_M · 4.7 GB" (a cloud model's size is that of its stub: left out, as `cmds llm list` does).
    private func facts(_ model: OllamaModel) -> String {
        var parts: [String] = []
        if let size = model.parameterSize, !size.isEmpty { parts.append(size) }
        if let quantization = model.quantization, !quantization.isEmpty { parts.append(quantization) }
        if model.size > 0, !model.isCloud { parts.append(LocalModelsMonitor.gigabytes(model.size)) }
        return parts.joined(separator: " · ")
    }
}

@MainActor
private struct SectionTitle: View {
    let title: LocalizedStringKey
    var count: Int? = nil
    var tint: Color = .primary

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.headline)
                .foregroundStyle(tint)
            if let count {
                Text("\(count)")
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.background.secondary, in: Capsule())
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

@MainActor
private struct EmptySectionText: View {
    let text: LocalizedStringKey

    init(_ text: LocalizedStringKey) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

@MainActor
private struct SummaryTile: View {
    let title: LocalizedStringKey
    let value: String
    let tint: Color
    var highlighted: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title2.weight(.semibold).monospacedDigit())
                .foregroundStyle(tint)
        }
        .frame(maxWidth: .infinity, minHeight: 68, alignment: .topLeading)
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.background.secondary)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(highlighted ? tint.opacity(0.12) : .clear)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(highlighted ? tint.opacity(0.45) : Color(nsColor: .separatorColor), lineWidth: highlighted ? 1 : 0.5)
        )
        .accessibilityElement(children: .combine)
    }
}

/// The Mac's CPU and memory: drawn again by itself when they change (#1156), not with the whole dashboard.
@MainActor
private struct MacTile: View {
    @ObservedObject var load: DashboardLoad

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Mac")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                MetricRing(
                    label: String(localized: "CPU"),
                    percent: load.value.cpuPercent,
                    tint: usageColor(percent: load.value.cpuPercent)
                )
                MetricRing(
                    label: String(localized: "Mem"),
                    percent: load.value.memoryPercent,
                    tint: usageColor(percent: load.value.memoryPercent, pressure: load.value.memoryPressure)
                )
            }
        }
        .frame(maxWidth: .infinity, minHeight: 68, alignment: .topLeading)
        .padding(12)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator.opacity(0.4), lineWidth: 0.5))
    }
}

@MainActor
private struct MetricRing: View {
    let label: String
    let percent: Double?
    let tint: Color

    var body: some View {
        let clamped = min(max(percent ?? 0, 0), 100)
        VStack(spacing: 2) {
            Gauge(value: clamped, in: 0...100) {
                Text(label)
            } currentValueLabel: {
                Text(percent.map { "\(Int(min(max($0, 0), 100).rounded()))%" } ?? "—")
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
            }
            .gaugeStyle(.accessoryCircularCapacity)
            .tint(tint)
            .controlSize(.small)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

@MainActor
private struct NeedsYouCard: View {
    let agent: DashboardSnapshot.Agent
    /// Its name in its workspace ("Claude 2", #1152), as the workspace's card has it; nil before the workspaces are
    /// read.
    var name: String?
    /// The dashboard's read time (#1156).
    let now: Date
    let onSelect: () -> Void

    /// "api · Claude 2".
    private var title: String { "\(agent.workspaceTitle) · \(name ?? agent.agent)" }

    var body: some View {
        let color = agent.state.color
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: agent.state == .error ? "exclamationmark.triangle.fill" : "questionmark.bubble.fill")
                        .foregroundStyle(color)
                    Text(verbatim: title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .layoutPriority(1)
                    Spacer(minLength: 4)
                    DashboardTime.sinceText(agent.since, now: now)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if let who = agent.who {
                    Text(verbatim: who)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let detail = agent.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(.background.secondary)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(color.opacity(0.14))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(color.opacity(0.5), lineWidth: 1.2)
            )
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(String(localized: "\(name ?? agent.agent) in \(agent.workspaceTitle), \(agent.state.label)"))
        .accessibilityValue(agent.detail ?? "")
    }
}

/// An agent before the workspaces are read (the dashboard's first moment): a card of its own.
@MainActor
private struct AgentCard: View {
    let agent: DashboardSnapshot.Agent
    /// The dashboard's read time (#1156).
    let now: Date
    let onSelect: () -> Void

    var body: some View {
        let color = agent.state.color
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(color)
                        .frame(width: 8, height: 8)
                    Text(agent.state.label)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(color)
                    Spacer(minLength: 4)
                    DashboardTime.sinceText(agent.since, now: now)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(agent.workspaceTitle)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text([agent.agent, agent.who].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let contextPercent = agent.contextPercent {
                    let clamped = min(max(contextPercent, 0), 100)
                    HStack(spacing: 6) {
                        ProgressView(value: clamped, total: 100)
                            .progressViewStyle(.linear)
                            .tint(agent.contextHigh ? Color.caution : Color.horizon)
                        Text("\(Int(clamped.rounded()))%")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(agent.contextHigh ? Color.caution : .secondary)
                    }
                }
                if agent.costUSD != nil || agent.queued > 0 {
                    HStack(spacing: 8) {
                        if let cost = agent.costUSD {
                            Text(String(format: "$%.2f", cost))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        if agent.queued > 0 {
                            Text(String(localized: "\(agent.queued) queued"))
                                .font(.caption2.weight(.medium).monospacedDigit())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(color.opacity(0.18), in: Capsule())
                        }
                    }
                }
                if let detail = agent.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(.background.secondary)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(color.opacity(0.08))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(color.opacity(0.25), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(String(localized: "\(agent.agent) in \(agent.workspaceTitle), \(agent.state.label)"))
        .accessibilityValue(agent.detail ?? "")
    }
}

/// A workspace in the dashboard's Workspaces section (#1152): its name (a click goes to it; the one shown is marked),
/// its folder and branch or SSH host, its panes, its … menu, then its agents as rows (the ones that need you first,
/// with Stop while one works) or, without agents, what runs in its terminals. One VoiceOver container named after it.
@MainActor
private struct DashboardWorkspaceCard: View {
    let workspace: ConsoleWorkspaces.Workspace
    /// Its agents in `workspace.agents`' order, with what the dashboard reads of them.
    let agents: [DashboardSnapshot.Agent]
    let groups: [String]
    let actions: ConsoleWorkspaces.Actions
    /// The dashboard's read time, for how long each agent has been in its state (#1156).
    let now: Date
    /// In the console: a shorter mark for the agents that need you, and the pane counts under the name when there are
    /// several kinds.
    var compact = false
    let onSelectPane: (String) -> Void

    private var needsYou: Int { agents.count { $0.state == .asks } }
    private var failed: Int { agents.count { $0.state == .error } }
    /// Orange for a question, red for a failure (#1364).
    private var callTint: Color? { needsYou > 0 ? Color.needsYou : failed > 0 ? Color.failed : nil }

    /// Narrow, with panes of more than one kind: their counts go under the name, which keeps the header's width.
    private var countsBelow: Bool {
        compact && [workspace.terminals, workspace.browsers, workspace.previews, workspace.files, workspace.mails].filter { $0 > 0 }.count > 1
    }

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

    /// The card as a VoiceOver container: its name, then how many agents and how many need you when it has agents
    /// (what runs in its terminals is read from the line that says so).
    private var containerLabel: String {
        guard !agents.isEmpty else { return workspace.title }
        var label = String(localized: "\(workspace.title), \(agents.count) agents", comment: "dashboard workspaces (#1152): VoiceOver for a workspace's card: its name and how many agents it has")
        if needsYou > 0 {
            label = String(localized: "\(label), \(needsYou) need input", comment: "dashboard workspaces (#1152): VoiceOver for a workspace's card with agents that ask")
        }
        if failed > 0 {
            label = String(localized: "\(label), \(failed) failed", comment: "dashboard workspaces (#1364): VoiceOver for a workspace's card with agents that failed")
        }
        return label
    }

    var body: some View {
        let tint: Color = callTint ?? (workspace.selected ? Color.horizon : Color(nsColor: .separatorColor))
        VStack(alignment: .leading, spacing: 6) {
            header
            // The folder unless the title is its name already (a workspace named after its folder, `~`).
            let place = workspace.place == workspace.title ? nil : workspace.place
            let location = [place, workspace.branch].compactMap { $0?.isEmpty == false ? $0 : nil }
            if !location.isEmpty || countsBelow {
                HStack(spacing: 8) {
                    if !location.isEmpty {
                        Text(location.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    if countsBelow {
                        Spacer(minLength: 0)
                        PaneCounts(workspace: workspace)
                            .fixedSize()
                    }
                }
            }
            startState
            ForEach(Array(zip(workspace.agents, agents)), id: \.0.id) { line, agent in
                WorkspaceAgentRow(agent: agent, line: line, workspaceTitle: workspace.title, actions: actions,
                                  now: now) {
                    onSelectPane(agent.id)
                }
            }
            if workspace.agents.isEmpty {
                ShellLine(workspace: workspace, now: now)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.background.secondary)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(callTint?.opacity(0.06) ?? .clear)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(tint.opacity(callTint != nil || workspace.selected ? 0.6 : 1),
                              lineWidth: callTint != nil || workspace.selected ? 1.2 : 0.5)
        )
        .contextMenu {
            WorkspaceMenu(workspace: workspace, groups: groups, actions: actions)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(containerLabel)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Button { actions.go(workspace.id) } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(workspace.selected ? Color.horizon : Color.clear)
                        .overlay(Circle().strokeBorder(Color.secondary.opacity(workspace.selected ? 0 : 0.6), lineWidth: 1))
                        .frame(width: 8, height: 8)
                    Text(workspace.title)
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if workspace.attention {
                        let mark = workspace.mark.flatMap { $0.calls ? $0 : nil }
                        Image(systemName: mark?.symbol ?? "bell.fill")
                            .font(.caption2)
                            .foregroundStyle(mark.map { Color(nsColor: $0.color) } ?? .secondary)
                            .accessibilityHidden(true)  // said in the button's label
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .layoutPriority(1)
            .help(String(localized: "Go to this workspace", comment: "console workspaces (#1118): tooltip of a workspace's name"))
            .accessibilityLabel(accessibilityTitle)
            .modifier(WorkspaceAccessibilityActions(workspace: workspace, actions: actions))
            if !countsBelow {
                PaneCounts(workspace: workspace)
                    .fixedSize()
            }
            if needsYou > 0 {
                NeedsYouBadge(count: needsYou, compact: compact)
            }
            if failed > 0 {
                Label { Text(verbatim: "\(failed)") } icon: { Image(systemName: StateMark.failure.symbol) }
                    .labelStyle(.titleAndIcon)
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Color(nsColor: StateMark.failure.color))
                    .fixedSize()
                    .help(StateMark.failure.text)
                    .accessibilityHidden(true)  // said in the card's label
            }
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
    }

    /// A Start waiting for a terminal's prompt, or one dropped lately.
    @ViewBuilder private var startState: some View {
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
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.caution)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }
}

/// The workspace's commands as VoiceOver actions on its name (#1152): what its … menu does most, without the menu.
private struct WorkspaceAccessibilityActions: ViewModifier {
    let workspace: ConsoleWorkspaces.Workspace
    let actions: ConsoleWorkspaces.Actions

    func body(content: Content) -> some View {
        content.accessibilityActions {
            Button(String(localized: "Go to Workspace", comment: "console workspaces (#1118): menu item")) { actions.go(workspace.id) }
            Button(String(localized: "Rename…")) { actions.rename(workspace.id) }
            // As the menu offers it: on this Mac, one Start at a time.
            if workspace.canStart, workspace.starting == nil {
                let claude = ConsoleWorkspaces.startable[0]
                Button(String(localized: "Start \(claude.name)", comment: "console workspaces (#1118): menu item; types the agent's command at a terminal's prompt in the workspace")) {
                    actions.start(workspace.id, claude.command)
                }
            }
            Button(String(localized: "Close Workspace")) { actions.close(workspace.id) }
        }
    }
}

/// How many of a workspace's agents ask: in words in the window ("2 need input"), a count with a mark in the
/// console.
@MainActor
private struct NeedsYouBadge: View {
    let count: Int
    let compact: Bool

    var body: some View {
        Group {
            if compact {
                HStack(spacing: 2) {
                    Image(systemName: "exclamationmark.bubble.fill")
                    Text(verbatim: "\(count)")
                }
            } else {
                Text(String(localized: "\(count) need input", comment: "sidebar group header, accessibility"))
            }
        }
        .font(.caption2.weight(.semibold).monospacedDigit())
        .foregroundStyle(Color.onNeedsYou)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Color.needsYou, in: Capsule())
        .lineLimit(1)
        .fixedSize()
        .help(String(localized: "\(count) need input", comment: "sidebar group header, accessibility"))
        .accessibilityHidden(true)  // said in the card's label
    }
}

/// An agent in its workspace's card (#1152), in two short lines: its state, its name there ("Claude 2"), its account
/// or local model, its cost and for how long; then the question or last line, and a thin bar of its context. A click
/// goes to it (the console: talks to it in the chat); Stop while it works.
@MainActor
private struct WorkspaceAgentRow: View {
    let agent: DashboardSnapshot.Agent
    let line: ConsoleWorkspaces.Agent
    let workspaceTitle: String
    let actions: ConsoleWorkspaces.Actions
    /// The dashboard's read time (#1156): the shown and the spoken time agree.
    let now: Date
    let onSelect: () -> Void

    /// "Claude 2 in api, Asks, 5 minutes, account work".
    private var accessibilityLabel: String {
        let label = String(localized: "\(line.name) in \(workspaceTitle), \(agent.state.label), \(DashboardTime.spoken(since: agent.since, now: now))", comment: "dashboard workspaces (#1152): VoiceOver for an agent in its workspace's card: its name there, the workspace, its state and for how long (5 minutes)")
        guard let who = agent.who else { return label }
        return String(localized: "\(label), \(who)", comment: "dashboard workspaces (#1152): VoiceOver for an agent, then its account or local model")
    }

    var body: some View {
        let color = agent.state.color
        HStack(alignment: .top, spacing: 4) {
            Button(action: onSelect) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(color)
                            .frame(width: 7, height: 7)
                        Text(verbatim: line.name)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .layoutPriority(2)
                        Text(agent.state.label)
                            .font(.caption)
                            .foregroundStyle(color)
                            .lineLimit(1)
                            .layoutPriority(1)
                        if let who = agent.who {
                            Text(verbatim: who)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        Spacer(minLength: 4)
                        if agent.queued > 0 {
                            Text(String(localized: "\(agent.queued) queued"))
                                .font(.caption2.weight(.medium).monospacedDigit())
                                .padding(.horizontal, 5)
                                .background(color.opacity(0.18), in: Capsule())
                                .fixedSize()
                        }
                        if let cost = agent.costUSD {
                            Text(verbatim: String(format: "$%.2f", cost))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .fixedSize()
                        }
                        DashboardTime.sinceText(agent.since, now: now)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    if let detail = agent.detail, !detail.isEmpty {
                        Text(verbatim: detail)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .padding(.leading, 12)
                    }
                    if let percent = agent.contextPercent {
                        ContextBar(percent: percent, high: agent.contextHigh)
                            .padding(.leading, 12)
                    }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(color.opacity(0.09)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(actions.talk == nil ? "" : String(localized: "Talk to this agent in the chat", comment: "console workspaces (#1118): tooltip of an agent"))
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityValue(agent.detail ?? "")
            .modifier(AgentAccessibilityActions(paneID: agent.id, canStop: line.canStop, actions: actions))
            if line.canStop {
                Button { actions.stop(agent.id) } label: {
                    Image(systemName: "stop.circle")
                }
                .buttonStyle(.borderless)
                .padding(.top, 3)
                .help(String(localized: "Stop the agent's turn (Esc in the CLI)", comment: "chat view (#593): Stop button"))
                .accessibilityLabel(String(localized: "Stop \(line.name)", comment: "console workspaces (#1118): VoiceOver of an agent's Stop button"))
            }
        }
        .contextMenu {
            if let talk = actions.talk {
                Button(String(localized: "Talk in Chat", comment: "console workspaces (#1118): an agent's context menu")) { talk(agent.id) }
            }
            Button(String(localized: "Show Pane")) { actions.showPane(agent.id) }
            if line.canStop {
                Divider()
                Button(String(localized: "Stop", comment: "chat view (#593): stop the agent's turn")) { actions.stop(agent.id) }
            }
        }
    }
}

/// An agent row's other commands for VoiceOver: Talk in Chat (the console), Show Pane, Stop while it works.
private struct AgentAccessibilityActions: ViewModifier {
    let paneID: String
    let canStop: Bool
    let actions: ConsoleWorkspaces.Actions

    func body(content: Content) -> some View {
        content.accessibilityActions {
            if let talk = actions.talk {
                Button(String(localized: "Talk in Chat", comment: "console workspaces (#1118): an agent's context menu")) { talk(paneID) }
            }
            Button(String(localized: "Show Pane")) { actions.showPane(paneID) }
            if canStop {
                Button(String(localized: "Stop", comment: "chat view (#593): stop the agent's turn")) { actions.stop(paneID) }
            }
        }
    }
}

/// How full an agent's context is: a thin bar and the percentage (yellow when it runs high).
@MainActor
private struct ContextBar: View {
    let percent: Double
    let high: Bool

    var body: some View {
        let clamped = min(max(percent, 0), 100)
        let tint: Color = high ? Color.caution : Color.horizon
        HStack(spacing: 6) {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.2))
                    Capsule().fill(tint).frame(width: proxy.size.width * clamped / 100)
                }
            }
            .frame(height: 3)
            Text(verbatim: "\(Int(clamped.rounded()))%")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(high ? Color.caution : .secondary)
                .fixedSize()
        }
        .accessibilityHidden(true)
    }
}

/// The Workspaces section's layout (#1152): columns at least `minColumnWidth` wide, as many as fit. Each run of cards
/// under a title (`IsTitle`, a group's) is a block: its title spans the block's columns and each card goes in the
/// block's shortest column (the leftmost of equals, so the sidebar's order reads left to right, top down). A block
/// takes the columns side by side where the section ends up shortest (on a tie: higher up, then wider, then further
/// left), so a group of short cards fills the room beside a long card of the group before it, and a group of one card
/// sits beside the one before, not alone on a row with empty columns.
struct WorkspaceColumns: Layout {
    /// Marks a title: it starts a block and spans the block's columns.
    struct IsTitle: LayoutValueKey {
        static let defaultValue = false
    }

    var minColumnWidth: CGFloat
    var spacing: CGFloat = 10
    /// Room above a title that does not start the section, so it reads as the start of the next block.
    var titleGap: CGFloat = 8
    var titleSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        // NSHostingView measures its minimum and maximum size with infinite proposals: one column's width then.
        var width = proposal.replacingUnspecifiedDimensions(by: CGSize(width: minColumnWidth, height: 0)).width
        if !width.isFinite { width = minColumnWidth }
        return CGSize(width: width, height: arrange(width: width, subviews: subviews).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = arrange(width: bounds.width, subviews: subviews).frames
        for (subview, frame) in zip(subviews, frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), anchor: .topLeading,
                          proposal: ProposedViewSize(frame.size))
        }
    }

    /// A block laid out at `top` in `span` columns: the title's height, and each card's column (from the block's
    /// first) and top, and where each of its columns ends.
    private func layBlock(top: CGFloat, span: Int, titleHeight: CGFloat?, cardHeights: [CGFloat])
        -> (cards: [(column: Int, y: CGFloat)], ends: [CGFloat]) {
        var y = top
        if let titleHeight {
            if y > 0 { y += titleGap }
            y += titleHeight + titleSpacing
        }
        var ends = [CGFloat](repeating: y, count: span)
        var cards: [(column: Int, y: CGFloat)] = []
        for height in cardHeights {
            // The shortest column; `min` keeps the first of equals.
            let column = ends.indices.min { ends[$0] < ends[$1] } ?? 0
            cards.append((column, ends[column]))
            ends[column] += height + spacing
        }
        if cardHeights.isEmpty { ends = ends.map { $0 + spacing } }
        return (cards, ends)
    }

    private func arrange(width proposed: CGFloat, subviews: Subviews) -> (frames: [CGRect], height: CGFloat) {
        let width = proposed.isFinite ? max(0, proposed) : minColumnWidth
        let count = max(1, Int((width + spacing) / (minColumnWidth + spacing)))
        let columnWidth = max(0, (width - CGFloat(count - 1) * spacing) / CGFloat(count))
        func blockWidth(_ span: Int) -> CGFloat { CGFloat(span) * columnWidth + CGFloat(span - 1) * spacing }
        // Where the next item can go in each column.
        var bottoms = [CGFloat](repeating: 0, count: count)
        var frames = [CGRect](repeating: .zero, count: subviews.count)
        var index = 0
        while index < subviews.count {
            var title: Int?
            if subviews[index][IsTitle.self] {
                title = index
                index += 1
            }
            var cards: [Int] = []
            while index < subviews.count, !subviews[index][IsTitle.self] {
                cards.append(index)
                index += 1
            }
            let heights = cards.map { subviews[$0].sizeThatFits(ProposedViewSize(width: columnWidth, height: nil)).height }
            var titleHeights: [Int: CGFloat] = [:]
            // The best place: (section's height after it, its top, -span, first column).
            var best: (score: (CGFloat, CGFloat, Int, Int), span: Int, first: Int, top: CGFloat)?
            for span in 1...max(1, min(count, cards.count)) {
                let titleHeight = title.map { title in
                    titleHeights[span] ?? subviews[title].sizeThatFits(ProposedViewSize(width: blockWidth(span), height: nil)).height
                }
                titleHeights[span] = titleHeight
                for first in 0...(count - span) {
                    let top = bottoms[first..<(first + span)].max() ?? 0
                    var after = bottoms
                    let ends = layBlock(top: top, span: span, titleHeight: titleHeight, cardHeights: heights).ends
                    for column in 0..<span { after[first + column] = ends[column] }
                    let score = ((after.max() ?? 0).rounded(), top.rounded(), -span, first)
                    if best.map({ score < $0.score }) ?? true { best = (score, span, first, top) }
                }
            }
            guard let best else { continue }
            let x = CGFloat(best.first) * (columnWidth + spacing)
            let titleHeight = titleHeights[best.span]
            let block = layBlock(top: best.top, span: best.span, titleHeight: titleHeight, cardHeights: heights)
            if let title, let height = titleHeight {
                frames[title] = CGRect(x: x, y: best.top + (best.top > 0 ? titleGap : 0), width: blockWidth(best.span),
                                       height: height)
            }
            for (offset, card) in cards.enumerated() {
                let place = block.cards[offset]
                frames[card] = CGRect(x: x + CGFloat(place.column) * (columnWidth + spacing), y: place.y,
                                      width: columnWidth, height: heights[offset])
            }
            for column in 0..<best.span { bottoms[best.first + column] = block.ends[column] }
        }
        let height = max(0, (bottoms.max() ?? 0) - spacing)
        return (frames, height)
    }
}

private extension DashboardSnapshot.Agent {
    /// An agent of the workspaces' read that the dashboard's own read did not list (read a moment apart): what that
    /// read knows of it.
    init(workspace: ConsoleWorkspaces.Workspace, agent: ConsoleWorkspaces.Agent) {
        self.init(id: agent.id, tag: nil, workspace: workspace.id, workspaceTitle: workspace.title, group: workspace.group,
                  agent: agent.name, account: nil, localModel: nil, state: agent.state, since: agent.since,
                  contextPercent: nil, contextHigh: false, costUSD: nil, queued: 0, detail: agent.detail)
    }

    /// Its account, or the local model it runs on ("qwen3 · local", #1121); nil without either.
    var who: String? {
        if let model = localModel, !model.isEmpty {
            return String(localized: "\(model) · local", comment: "dashboard agent card (#1121): a local model in place of the account")
        }
        return account?.isEmpty == false ? account : nil
    }
}

@MainActor
private struct UsageLimitRing: View {
    let limit: UsageLimit
    let tint: Color
    /// The dashboard's read time (#1156).
    let now: Date

    private var shortLabel: String {
        switch limit.id {
        case "five_hour": String(localized: "5h")
        case "seven_day": String(localized: "7d")
        default: limit.id
        }
    }

    var body: some View {
        let clamped = min(max(limit.usedPercent, 0), 100)
        VStack(spacing: 3) {
            Gauge(value: clamped, in: 0...100) {
                Text(shortLabel)
            } currentValueLabel: {
                Text("\(Int(clamped.rounded()))%")
                    .font(.caption2.weight(.semibold).monospacedDigit())
            }
            .gaugeStyle(.accessoryCircularCapacity)
            .tint(tint)
            Text(shortLabel)
                .font(.caption.weight(.medium))
            // Shown while the reset is ahead (the clock now, not the read's), counted down from the read.
            if let resetsAt = limit.resetsAt, resetsAt > Date() {
                DashboardTime.untilText(resetsAt, now: now)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private func usageColor(percent: Double?, pressure: Int? = nil) -> Color {
    if pressure == 4 { return Color.failed }
    if let percent, percent >= 95 { return Color.failed }
    if pressure == 2 { return Color.caution }
    if let percent, percent >= 80 { return Color.caution }
    return percent == nil ? .secondary : Color.horizon
}

extension MemberState {
    static let dashboardOrder: [MemberState] = [
        .asks, .error, .working, .background, .switching, .idle, .stopped,
    ]

    var color: Color {
        switch self {
        case .asks: Color.needsYou
        case .error: Color.failed
        // Work the user need not look at: the same signal, fainter, so that the bar still shows the parts.
        case .working: Color.horizon
        case .background: Color.horizon.opacity(0.6)
        case .switching: Color.horizon.opacity(0.35)
        case .idle: .secondary
        case .stopped: .gray
        }
    }

    var label: String {
        switch self {
        case .asks: StateMark.question.text
        case .error: StateMark.failure.text
        case .working: StateMark.working.text
        case .background: String(localized: "Subagent")
        case .switching: String(localized: "Switching")
        case .idle: StateMark.idle.text
        case .stopped: StateMark.stopped.text
        }
    }
}

private extension TeamOrder.Outcome {
    var iconName: String {
        switch self {
        case .waiting: "clock"
        case .delivered: "checkmark.circle.fill"
        case .unconfirmed: "questionmark.circle.fill"
        case .cancelled: "xmark.circle.fill"
        default: "circle.dotted"
        }
    }

    var iconColor: Color {
        switch self {
        case .waiting: .secondary
        case .delivered: Color.done
        case .unconfirmed: Color.caution
        case .cancelled: .secondary
        default: .secondary
        }
    }
}
