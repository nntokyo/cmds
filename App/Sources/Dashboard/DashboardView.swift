import Charts
import CmdsCore
import SwiftUI

@MainActor
struct DashboardView: View {
    let snapshot: DashboardSnapshot
    let onSelectPane: (String) -> Void
    /// Narrow, in the main window's console (#1118): less room around, smaller tiles.
    var compact = false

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
                agentsSection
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
                    title: "Needs you",
                    value: "\(needsYouAgents.count)",
                    tint: needsYouAgents.isEmpty ? .secondary : .red,
                    highlighted: !needsYouAgents.isEmpty
                )
                SummaryTile(title: "Working", value: "\(workingCount)", tint: workingCount > 0 ? .blue : .secondary)
                SummaryTile(title: "Idle", value: "\(idleCount)", tint: idleCount > 0 ? .green : .secondary)
                nextScheduleTile
                if !compact { macTile }
            }
            // Narrow (the console): the two rings take a row of their own, wider than a tile's column.
            if compact { macTile }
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
                Text(next.at, style: .relative)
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

    private var macTile: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Mac")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                MetricRing(
                    label: String(localized: "CPU"),
                    percent: snapshot.cpuPercent,
                    tint: usageColor(percent: snapshot.cpuPercent)
                )
                MetricRing(
                    label: String(localized: "Mem"),
                    percent: snapshot.memoryPercent,
                    tint: usageColor(percent: snapshot.memoryPercent, pressure: snapshot.memoryPressure)
                )
            }
        }
        .frame(maxWidth: .infinity, minHeight: 68, alignment: .topLeading)
        .padding(12)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator.opacity(0.4), lineWidth: 0.5))
    }

    private var needsYouSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "Needs you", count: needsYouAgents.count, tint: .red)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 10, alignment: .top)], spacing: 10) {
                ForEach(needsYouAgents) { agent in
                    NeedsYouCard(agent: agent) { onSelectPane(agent.id) }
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
                stateBarChart
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 10, alignment: .top)], alignment: .leading, spacing: 10) {
                    // One grid for all, in the snapshot's order (needs you, working, idle, stopped); each card names
                    // its workspace, so many workspaces still fit on one screen.
                    ForEach(snapshot.agents) { agent in
                        AgentCard(agent: agent) { onSelectPane(agent.id) }
                    }
                }
            }
        }
    }

    private var stateBarChart: some View {
        VStack(alignment: .leading, spacing: 8) {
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
                                        UsageLimitRing(limit: limit, tint: usageColor(percent: limit.usedPercent))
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
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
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
                                .foregroundStyle(.red)
                            Text(failure.name)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            Text(failure.reason)
                                .font(.caption)
                                .foregroundStyle(.red)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Text(failure.at, style: .relative)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(.red.opacity(0.1))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(.red.opacity(0.25), lineWidth: 1)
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
                .foregroundStyle(Color.accentColor)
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
                        Text(order.at, style: .relative)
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
    let onSelect: () -> Void

    var body: some View {
        let color = agent.state.color
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: agent.state == .error ? "exclamationmark.triangle.fill" : "questionmark.bubble.fill")
                        .foregroundStyle(color)
                    Text(agent.agent)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(agent.since, style: .relative)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Text(agent.workspaceTitle)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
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
        .accessibilityLabel(String(localized: "\(agent.agent) in \(agent.workspaceTitle), \(agent.state.label)"))
        .accessibilityValue(agent.detail ?? "")
    }
}

@MainActor
private struct AgentCard: View {
    let agent: DashboardSnapshot.Agent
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
                    Text(agent.since, style: .relative)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(agent.workspaceTitle)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    let local = agent.localModel.map {
                        String(localized: "\($0) · local", comment: "dashboard agent card (#1121): a local model in place of the account")
                    }
                    Text([agent.agent, agent.account, local].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let contextPercent = agent.contextPercent {
                    let clamped = min(max(contextPercent, 0), 100)
                    HStack(spacing: 6) {
                        ProgressView(value: clamped, total: 100)
                            .progressViewStyle(.linear)
                            .tint(agent.contextHigh ? .orange : .accentColor)
                        Text("\(Int(clamped.rounded()))%")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(agent.contextHigh ? .orange : .secondary)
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

@MainActor
private struct UsageLimitRing: View {
    let limit: UsageLimit
    let tint: Color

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
            if let resetsAt = limit.resetsAt, resetsAt > Date() {
                Text(resetsAt, style: .relative)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private func usageColor(percent: Double?, pressure: Int? = nil) -> Color {
    if pressure == 4 { return .red }
    if let percent, percent >= 95 { return .red }
    if pressure == 2 { return .orange }
    if let percent, percent >= 80 { return .orange }
    return percent == nil ? .secondary : .green
}

extension MemberState {
    static let dashboardOrder: [MemberState] = [
        .asks, .error, .working, .background, .switching, .idle, .stopped,
    ]

    var color: Color {
        switch self {
        case .asks: .orange
        case .error: .red
        case .working: .blue
        case .background: .teal
        case .switching: .purple
        case .idle: .green
        case .stopped: .gray
        }
    }

    var label: String {
        switch self {
        case .asks: String(localized: "Asks")
        case .error: String(localized: "Error")
        case .working: String(localized: "Working")
        case .background: String(localized: "Subagent")
        case .switching: String(localized: "Switching")
        case .idle: String(localized: "Idle")
        case .stopped: String(localized: "Stopped")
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
        case .delivered: .green
        case .unconfirmed: .orange
        case .cancelled: .secondary
        default: .secondary
        }
    }
}
