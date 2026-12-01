import CmdsCore
import SwiftUI

/// The Mac's schedules and their recent runs (⋯ › Schedules, #45 phase 3). Shown only for Macs that send them
/// (`SyncFeature.schedules`); schedules are made and changed on the Mac (Window › Schedules, `cmds schedule`). Macs with
/// `SyncFeature.scheduleActions` also take Run Now and the on/off switch from here (#497).
struct SchedulesView: View {
    @Environment(CompanionClient.self) private var client
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Schedules")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let list = client.schedules {
            if list.schedules.isEmpty && list.runs.isEmpty {
                ContentUnavailableView {
                    Label("No Schedules", systemImage: "calendar.badge.clock")
                } description: {
                    Text("Make schedules on the Mac in Window › Schedules… or with cmds schedule add.")
                }
            } else {
                // A minute timer keeps "today 15:00" / "Thu 09:00" right while the list stays open.
                TimelineView(.everyMinute) { context in
                    ScheduleList(list: list, now: context.date)
                }
                .alert(failureTitle, isPresented: failureShown, presenting: client.scheduleActionFailure) { _ in
                    Button("OK") {}
                } message: { failure in
                    if let detail = failure.detail { Text(verbatim: detail) }
                }
            }
        } else {
            ContentUnavailableView {
                Label(client.status.isLive ? String(localized: "Loading Schedules…") : client.status.label,
                      systemImage: "calendar.badge.clock")
            }
        }
    }
}

extension SchedulesView {
    private var failureShown: Binding<Bool> {
        Binding(get: { client.scheduleActionFailure != nil }, set: { if !$0 { client.scheduleActionFailure = nil } })
    }

    private var failureTitle: String {
        guard let failure = client.scheduleActionFailure else { return "" }
        let name = failure.scheduleName ?? String(localized: "the schedule")
        switch failure.command {
        case .runNow: return String(localized: "Could not run “\(name)”")
        case .enable: return String(localized: "Could not turn on “\(name)”")
        case .disable: return String(localized: "Could not turn off “\(name)”")
        }
    }
}

private struct ScheduleList: View {
    @Environment(CompanionClient.self) private var client
    let list: ServerMessage.Schedules
    let now: Date
    /// The schedule waiting for the Run Now confirmation.
    @State private var confirmingRun: SyncScheduleSummary?

    /// Run Now and the switches reach this Mac (#497); not for schedules made by a newer cmds (they never run here).
    private var actionable: Bool { client.macActsOnSchedules && list.readOnly != true && client.status.isLive }

    var body: some View {
        List {
            Section {
                ForEach(list.schedules, id: \.id) { schedule in
                    ScheduleRow(schedule: schedule, now: now, actionable: actionable,
                                pending: client.pendingScheduleActions.contains(schedule.id)) { on in
                        client.act(onSchedule: schedule.id, on ? .enable : .disable)
                    }
                    .swipeActions(edge: .trailing) {
                        if actionable && schedule.activeRun == nil {
                            Button { confirmingRun = schedule } label: { Label("Run Now", systemImage: "play.fill") }
                                .tint(.accentColor)
                                .accessibilityIdentifier("scheduleRunNow")
                        }
                    }
                    .contextMenu {
                        if actionable {
                            Button { confirmingRun = schedule } label: { Label("Run Now", systemImage: "play") }
                                .disabled(schedule.activeRun != nil)
                            Button {
                                client.act(onSchedule: schedule.id, schedule.enabled ? .disable : .enable)
                            } label: {
                                schedule.enabled ? Label("Turn Off", systemImage: "pause.circle")
                                    : Label("Turn On", systemImage: "play.circle")
                            }
                        }
                    }
                }
            } footer: {
                if list.readOnly == true {
                    Text("These schedules were made by a newer cmds and do not run on this Mac.")
                } else if client.macActsOnSchedules {
                    Text("Swipe a schedule to run it now. Make or change schedules on the Mac in Window › Schedules….")
                } else {
                    Text("Read only. Change schedules on the Mac in Window › Schedules….")
                }
            }
            if !list.runs.isEmpty {
                Section("Recent Runs") {
                    ForEach(list.runs, id: \.id) { run in
                        ScheduleRunRow(run: run, now: now)
                    }
                }
            }
        }
        .accessibilityIdentifier("schedulesList")
        .confirmationDialog(confirmingRun.map { String(localized: "Run “\($0.name)” now?") } ?? "",
                            isPresented: Binding(get: { confirmingRun != nil }, set: { if !$0 { confirmingRun = nil } }),
                            titleVisibility: .visible, presenting: confirmingRun) { schedule in
            Button("Run Now") { client.act(onSchedule: schedule.id, .runNow) }
                .accessibilityIdentifier("scheduleRunNowConfirm")
        } message: { _ in
            Text("The Mac runs it now, as at its set time. Its next run stays.")
        }
    }
}

private struct ScheduleRow: View {
    let schedule: SyncScheduleSummary
    let now: Date
    /// Shows the on/off switch (`SyncFeature.scheduleActions`) instead of the Off badge.
    var actionable = false
    /// An action on this schedule is on its way to the Mac.
    var pending = false
    var setEnabled: (Bool) -> Void = { _ in }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            details
            if actionable {
                Group {
                    if pending {
                        ProgressView().frame(minWidth: 51)
                    } else {
                        Toggle(isOn: Binding(get: { schedule.enabled }, set: setEnabled)) {
                            Text(schedule.enabled ? "Turn Off \(schedule.name)" : "Turn On \(schedule.name)")
                        }
                        .labelsHidden()
                        .accessibilityIdentifier("scheduleToggle-\(schedule.id)")
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(schedule.name).font(.headline).lineLimit(1)
                Spacer()
                if !schedule.enabled && !actionable {
                    Text("Off")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                        .foregroundStyle(.secondary)
                }
            }
            if let trigger = schedule.trigger {
                Label(ScheduleStrings.trigger(trigger, now: now), systemImage: "clock")
                    .font(.subheadline)
            }
            if let action = SchedulesViewText.action(schedule.action) {
                Label(action, systemImage: "terminal")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if let next = schedule.nextFireAt {
                Text("Next: \(ScheduleStrings.time(next, now: now))")
                    .font(.subheadline.monospacedDigit())
            } else if schedule.enabled {
                Text("No next run").font(.subheadline).foregroundStyle(.secondary)
            }
            if let active = schedule.activeRun {
                RunOutcomeLine(run: active, now: now, prefix: String(localized: "Now:"))
            } else if let last = schedule.lastRun {
                RunOutcomeLine(run: last, now: now, prefix: String(localized: "Last:"))
            }
        }
        .padding(.vertical, 2)
        .opacity(schedule.enabled ? 1 : 0.6)
        .accessibilityElement(children: .combine)
    }
}

private struct ScheduleRunRow: View {
    let run: ScheduleRun
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                RunStateLabel(state: run.state)
                Text(run.scheduleName).lineLimit(1)
                Spacer()
                Text(ScheduleStrings.time(run.lastActivityAt, now: now))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if let detail = SchedulesViewText.runDetail(run) {
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// `Last: ✓ Succeeded · Thu 09:00` and the reason below it.
private struct RunOutcomeLine: View {
    let run: ScheduleRun
    let now: Date
    let prefix: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(verbatim: prefix).foregroundStyle(.secondary)
                RunStateLabel(state: run.state)
                Text(verbatim: "· \(ScheduleStrings.time(run.lastActivityAt, now: now))").foregroundStyle(.secondary)
            }
            // A plain success needs no reason; an unconfirmed one (the agent was not seen working) does.
            if let reason = run.reason, run.state != .succeeded || reason == .unconfirmed {
                Text(ScheduleStrings.reason(reason)).foregroundStyle(.secondary)
            }
        }
        .font(.subheadline)
    }
}

private struct RunStateLabel: View {
    let state: ScheduleRunState

    var body: some View {
        Label {
            Text(ScheduleStrings.state(state))
        } icon: {
            Image(systemName: symbol).foregroundStyle(color)
        }
        .labelStyle(.titleAndIcon)
    }

    private var symbol: String {
        switch state {
        case .succeeded: return "checkmark.circle.fill"
        case .failed: return "xmark.octagon.fill"
        case .skipped: return "forward.end.circle.fill"
        case .missed: return "moon.zzz.fill"
        case .cancelled: return "minus.circle.fill"
        case .waitingForAccount, .waitingForPane, .typing, .waitingForAgent, .confirming: return "hourglass"
        }
    }

    private var color: Color {
        switch state {
        case .succeeded: return .green
        case .failed: return .red
        case .skipped, .missed: return .orange
        case .cancelled: return .secondary
        case .waitingForAccount, .waitingForPane, .typing, .waitingForAgent, .confirming: return .blue
        }
    }
}

/// The phone's own schedule texts (the shared ones are `ScheduleStrings`).
private enum SchedulesViewText {
    /// `Catch-up · The pane was running another program.`; nil when there is nothing to add.
    static func runDetail(_ run: ScheduleRun) -> String? {
        var parts: [String] = []
        if run.cause != .scheduled { parts.append(ScheduleStrings.cause(run.cause)) }
        if let reason = run.reason { parts.append(ScheduleStrings.reason(reason)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// What a schedule does, from the summary the Mac sends (no prompts, commands or folders reach the phone); nil
    /// for an action of a newer Mac.
    static func action(_ action: SyncScheduleAction) -> String? {
        switch action.type {
        case "startWorkspace":
            return String(localized: "Opens a new workspace")
        case "continueSession":
            return action.agent == .codex ? String(localized: "Continues a Codex session")
                : String(localized: "Continues a Claude Code session")
        case "sendText":
            return action.to == .agent ? String(localized: "Sends a prompt to the agent in a pane")
                : String(localized: "Types a command in a pane")
        default:
            return nil
        }
    }
}
