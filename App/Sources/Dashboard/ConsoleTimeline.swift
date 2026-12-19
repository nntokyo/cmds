import AppKit
import CmdsCore
import SwiftUI

/// How far back the console's Timeline tab looks (#1118).
enum ConsoleTimelineSpan: Int, CaseIterable, Identifiable {
    case hour = 1, sixHours = 6, day = 24

    static let defaultsKey = "ConsoleTimelineSpan"

    var id: Int { rawValue }
    var seconds: TimeInterval { Double(rawValue) * 3600 }

    var label: String {
        switch self {
        case .hour: String(localized: "1 h", comment: "console timeline (#1118): the last hour")
        case .sixHours: String(localized: "6 h", comment: "console timeline (#1118): the last 6 hours")
        case .day: String(localized: "24 h", comment: "console timeline (#1118): the last 24 hours")
        }
    }
}

@MainActor
final class ConsoleTimelineModel: ObservableObject {
    /// One workspace's lanes, under its name and colour.
    struct Group: Identifiable, Equatable {
        /// The workspace's id; "closed:" and the name it had for turns of panes no longer open.
        var id: String
        var title: String
        /// Its colour (`ConsoleWorkspaceColors`); nil: neutral (closed, or past eight workspaces).
        var slot: Int?
        var lanes: [AgentTimeline.Lane]

        var busy: TimeInterval { lanes.reduce(0) { $0 + $1.busy } }
    }

    @Published var timeline: AgentTimeline?
    /// The lanes by workspace, the most recently active first.
    @Published var groups: [Group] = []
    /// Each lane's title by pane id (`ConsoleTimelineFormat.titles`).
    @Published var titles: [String: String] = [:]
    @Published var span: ConsoleTimelineSpan
    /// The turn whose details show (a bar clicked).
    @Published var selected: UUID?
    /// The panes of the timeline still open, with whether the chat can show their conversation.
    @Published var open: [String: Bool] = [:]

    init() {
        let saved = AppSettings.shared.defaults.integer(forKey: ConsoleTimelineSpan.defaultsKey)
        span = ConsoleTimelineSpan(rawValue: saved) ?? .sixHours
    }

    /// The timeline read again for the span, at `now` (the console's 3-second reads; a click on the span).
    func read(_ controller: AppController, now: Date = Date()) {
        let next = AgentTimeline(logged: controller.agentTurns.turns, open: controller.agentTurnTracker.openTurns(at: now),
                                 from: now.addingTimeInterval(-span.seconds), to: now)
        var open: [String: Bool] = [:]
        var workspaceOf: [String: String] = [:]
        for lane in next.lanes {
            if let pane = controller.pane(id: lane.id) {
                open[lane.id] = pane.chatSource != nil
                workspaceOf[lane.id] = pane.workspaceID
            }
        }
        let colors = ConsoleWorkspaceColors.shared
        colors.keep(Set(controller.workspaces.map(\.id)))
        // A closed pane's turns go under the open workspace of the name they were taken in (most likely theirs).
        let byTitle = Dictionary(controller.workspaces.map { ($0.displayTitle, $0.id) }, uniquingKeysWith: { first, _ in first })
        let groups = next.grouped { lane -> String in
            workspaceOf[lane.id] ?? lane.workspace.flatMap { byTitle[$0] } ?? "closed:" + (lane.workspace ?? "")
        }.map { key, lanes -> Group in
            if let workspace = controller.workspace(id: key) {
                // Handed out in this order the first time: the most recently active workspace takes the first colour.
                return Group(id: key, title: workspace.displayTitle, slot: colors.slot(for: key), lanes: lanes)
            }
            return Group(id: key, title: lanes.first?.workspace ?? "", slot: nil, lanes: lanes)
        }
        let titles = ConsoleTimelineFormat.titles(groups)
        timeline = next
        if self.groups != groups { self.groups = groups }
        if self.titles != titles { self.titles = titles }
        if self.open != open { self.open = open }
        // A selection whose turn left the span goes.
        if let selected, !next.lanes.contains(where: { $0.bars.contains { $0.id == selected } }) { self.selected = nil }
    }
}

/// The console's Timeline tab: the agents' turns over the last hour, 6 hours or day, by workspace (each in its own
/// colour) and pane, the most recently active first; a click on a turn shows its details.
@MainActor
struct ConsoleTimelineView: View {
    @ObservedObject var model: ConsoleTimelineModel
    /// The span changed (saved and read again).
    let onSpan: (ConsoleTimelineSpan) -> Void
    let showPane: (String) -> Void
    let talk: (String) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Picker(String(localized: "Time span", comment: "console timeline (#1118): VoiceOver name of the 1 h / 6 h / 24 h choice"),
                       selection: Binding(get: { model.span }, set: { onSpan($0) })) {
                    ForEach(ConsoleTimelineSpan.allCases) { span in
                        Text(verbatim: span.label).tag(span)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                if let timeline = model.timeline {
                    if timeline.lanes.isEmpty {
                        Text(String(localized: "No Claude Code turns in this time", comment: "console timeline (#1118): nothing to show for the span"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.top, 24)
                    } else {
                        Summary(timeline: timeline)
                        VStack(alignment: .leading, spacing: 14) {
                            Axis(timeline: timeline)
                            ForEach(model.groups) { group in
                                GroupSection(group: group, grid: Self.grid(timeline), model: model)
                            }
                        }
                        if let found = selection {
                            TurnDetails(bar: found.bar, workspace: found.group.title, pane: model.titles[found.bar.turn.paneID] ?? "",
                                        color: ConsoleWorkspaceColors.color(found.group.slot),
                                        open: model.open[found.bar.turn.paneID], showPane: showPane, talk: talk) {
                                model.selected = nil
                            }
                        }
                    }
                }
            }
            .padding(12)
        }
    }

    /// The selected turn and its workspace.
    private var selection: (group: ConsoleTimelineModel.Group, bar: AgentTimeline.Bar)? {
        guard let selected = model.selected else { return nil }
        for group in model.groups {
            for lane in group.lanes {
                if let bar = lane.bars.first(where: { $0.id == selected }) { return (group, bar) }
            }
        }
        return nil
    }

    /// Hairlines at the quarters of the span (the axis labels its ends and middle).
    static func grid(_ timeline: AgentTimeline) -> [Double] {
        timeline.ticks(5).map(\.position).filter { $0 > 0 && $0 < 1 }
    }
}

/// Turns, time in turns and the known cost over the span, as three figures.
@MainActor
private struct Summary: View {
    let timeline: AgentTimeline

    var body: some View {
        HStack(spacing: 8) {
            StatTile(label: String(localized: "Turns", comment: "console timeline (#1118): how many turns the span shows"),
                     value: timeline.turns.formatted())
            StatTile(label: String(localized: "Time working", comment: "console timeline (#1118): time in turns over the span (1 h 5 min)"),
                     value: ConsoleTimelineFormat.duration(timeline.busy))
            if let cost = timeline.cost {
                StatTile(label: String(localized: "Cost"), value: ConsoleTimelineFormat.cost(cost))
            }
        }
        // One height for all, also when a long figure is drawn smaller to fit.
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// A figure with its name above it.
@MainActor
private struct StatTile: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(verbatim: value)
                .font(.title3.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.background.secondary))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
        .accessibilityElement(children: .combine)
    }
}

/// The span's start, middle and end above the lanes' tracks; the end is now.
@MainActor
private struct Axis: View {
    let timeline: AgentTimeline

    var body: some View {
        let ticks = timeline.ticks(3)
        HStack {
            ForEach(Array(ticks.enumerated()), id: \.offset) { index, tick in
                if index > 0 { Spacer(minLength: 4) }
                Text(verbatim: index == ticks.count - 1
                    ? String(localized: "now", comment: "console timeline (#1118): the right end of the time axis")
                    : tick.date.formatted(date: .omitted, time: .shortened))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "From \(timeline.from.formatted(date: .omitted, time: .shortened)) to now", comment: "console timeline (#1118): VoiceOver for the time axis"))
    }
}

/// A workspace: its colour and name with its time in turns, then a lane for each of its panes.
@MainActor
private struct GroupSection: View {
    let group: ConsoleTimelineModel.Group
    let grid: [Double]
    @ObservedObject var model: ConsoleTimelineModel

    var body: some View {
        let color = ConsoleWorkspaceColors.color(group.slot)
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Swatch(color: color)
                Text(verbatim: group.title)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Text(verbatim: ConsoleTimelineFormat.duration(group.busy))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            ForEach(group.lanes) { lane in
                LaneRow(lane: lane, title: model.titles[lane.id] ?? "", color: color, showsBusy: group.lanes.count > 1,
                        grid: grid, model: model)
            }
        }
    }
}

/// A workspace's colour beside its name.
private struct Swatch: View {
    let color: Color

    var body: some View {
        RoundedRectangle(cornerRadius: 3, style: .continuous)
            .fill(color)
            .frame(width: 10, height: 10)
            .accessibilityHidden(true)
    }
}

/// A pane's turns: its name (when it differs from its workspace's), whether it works now and its time in turns above,
/// its turns as bars on a track across the span, with hairlines at the quarters behind them.
@MainActor
private struct LaneRow: View {
    let lane: AgentTimeline.Lane
    /// Its pane's name (`ConsoleTimelineFormat.titles`); empty: the workspace's own.
    let title: String
    let color: Color
    /// Its own time shown (a workspace with more than one lane; else the workspace's is the same).
    let showsBusy: Bool
    let grid: [Double]
    @ObservedObject var model: ConsoleTimelineModel

    static let trackHeight: CGFloat = 20
    static let barHeight: CGFloat = 12

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if !title.isEmpty || lane.working || showsBusy {
                HStack(spacing: 6) {
                    if !title.isEmpty {
                        Text(verbatim: title)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    if lane.working { WorkingTag() }
                    Spacer(minLength: 4)
                    if showsBusy {
                        Text(verbatim: ConsoleTimelineFormat.duration(lane.busy))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            GeometryReader { geometry in
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.primary.opacity(0.035))
                    ForEach(grid, id: \.self) { position in
                        Rectangle()
                            .fill(ConsoleWorkspaceColors.grid)
                            .frame(width: 1, height: Self.trackHeight)
                            .offset(x: (CGFloat(position) * geometry.size.width - 0.5).rounded())
                    }
                    ForEach(lane.bars) { bar in
                        BarMark(bar: bar, color: color, width: geometry.size.width, selected: model.selected == bar.id) {
                            model.selected = model.selected == bar.id ? nil : bar.id
                        }
                    }
                }
            }
            .frame(height: Self.trackHeight)
        }
        .accessibilityElement(children: .contain)
    }
}

/// "Working", with the working state's dot: said in words, not by colour alone.
private struct WorkingTag: View {
    var body: some View {
        HStack(spacing: 3) {
            Circle()
                .fill(MemberState.working.color)
                .frame(width: 6, height: 6)
            Text(String(localized: "Working"))
                .font(.caption2.weight(.semibold))
        }
        .accessibilityElement(children: .combine)
    }
}

/// One turn on its lane's track, in its workspace's colour; one under way also hatched. At least 4 points wide; 1 point
/// kept clear at each end, so turns next to each other stay apart. A click selects it (again: unselects); the selected
/// one has a ring around it.
@MainActor
private struct BarMark: View {
    let bar: AgentTimeline.Bar
    let color: Color
    let width: CGFloat
    let selected: Bool
    let toggle: () -> Void

    var body: some View {
        let x = CGFloat(bar.start) * width
        let raw = CGFloat(bar.end - bar.start) * width
        let barWidth = max(raw - 2, 4)
        let hit = max(barWidth + 6, 12)
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        Button(action: toggle) {
            shape
                .fill(color)
                .overlay {
                    if bar.working {
                        Hatch()
                            .stroke(Color.black.opacity(0.3), lineWidth: 1.5)
                            .clipShape(shape)
                    }
                }
                .frame(width: barWidth, height: LaneRow.barHeight)
                .padding(3)
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.primary, lineWidth: 2)
                    }
                }
                .frame(width: hit, height: LaneRow.trackHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Centred on the turn: a short one gets a wider target than its mark.
        .position(x: min(max(x + 1 + barWidth / 2, hit / 2), max(width - hit / 2, hit / 2)), y: LaneRow.trackHeight / 2)
        .help(ConsoleTimelineFormat.span(bar))
        .accessibilityLabel(ConsoleTimelineFormat.span(bar))
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

/// Lines at 45° across a turn under way.
private struct Hatch: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        var x = rect.minX - rect.height
        while x < rect.maxX {
            path.move(to: CGPoint(x: x, y: rect.maxY))
            path.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
            x += 5
        }
        return path
    }
}

/// The selected turn: where, which model and account, when, how long and what it cost; its pane when still open.
@MainActor
private struct TurnDetails: View {
    let bar: AgentTimeline.Bar
    /// Its workspace's name, and its pane's (empty: the same).
    let workspace: String
    let pane: String
    let color: Color
    /// nil: its pane is closed; true: the chat can show it.
    let open: Bool?
    let showPane: (String) -> Void
    let talk: (String) -> Void
    let close: () -> Void

    var body: some View {
        let turn = bar.turn
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 6) {
                Swatch(color: color)
                    .padding(.top, 3)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: workspace)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if !pane.isEmpty {
                        Text(verbatim: pane)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: 4)
                Button(action: close) { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help(String(localized: "Close the turn's details", comment: "console timeline (#1118): closes the details card"))
                    .accessibilityLabel(String(localized: "Close the turn's details", comment: "console timeline (#1118): closes the details card"))
            }
            Text(verbatim: ConsoleTimelineFormat.span(bar))
                .font(.caption)
            let facts = [turn.model, turn.account.map { String(localized: "account \($0)", comment: "console timeline (#1118): the Claude account a turn ran under") },
                         turn.costUSD.map(ConsoleTimelineFormat.cost)].compactMap { $0 }
            if !facts.isEmpty {
                Text(verbatim: facts.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if open != nil {
                HStack(spacing: 8) {
                    if open == true {
                        Button(String(localized: "Talk in Chat", comment: "console workspaces (#1118): an agent's context menu")) { talk(turn.paneID) }
                    }
                    Button(String(localized: "Show Pane")) { showPane(turn.paneID) }
                }
                .controlSize(.small)
            } else {
                Text(String(localized: "Its pane is closed.", comment: "console timeline (#1118): a turn of a pane that is no longer open"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.background.secondary))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
        .accessibilityElement(children: .contain)
    }
}

enum ConsoleTimelineFormat {
    /// Each lane's title by pane id: its pane's name, numbered when two of a workspace share one ("zsh (2)", in the
    /// order the panes opened: pane ids are "p" and a number given in order, as the chat numbers two agents of one
    /// kind); empty when it is the workspace's own name (a pane titled by the folder the workspace is named after).
    static func titles(_ groups: [ConsoleTimelineModel.Group]) -> [String: String] {
        var titles: [String: String] = [:]
        for group in groups {
            let names = Dictionary(uniqueKeysWithValues: group.lanes.map { ($0.id, $0.pane) })
            let same = Dictionary(grouping: names.keys, by: { names[$0] ?? "" }).mapValues { ids in
                ids.sorted { ($0.count, $0) < ($1.count, $1) }
            }
            for (id, name) in names {
                let ids = same[name] ?? []
                if ids.count > 1, let number = ids.firstIndex(of: id) {
                    titles[id] = "\(name) (\(number + 1))"
                } else {
                    titles[id] = name == group.title ? "" : name
                }
            }
        }
        return titles
    }

    /// "1 h 5 min", "12 min", "40 sec".
    static func duration(_ seconds: TimeInterval) -> String {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.allowedUnits = seconds >= 3600 ? [.hour, .minute] : seconds >= 60 ? [.minute] : [.second]
        formatter.maximumUnitCount = 2
        return formatter.string(from: max(0, seconds.rounded())) ?? ""
    }

    static func cost(_ usd: Double) -> String {
        usd.formatted(.currency(code: "USD").precision(.fractionLength(usd < 1 ? 3 : 2)))
    }

    /// "10:12–10:20 (8 min)", "10:12– (working, 3 min)".
    static func span(_ bar: AgentTimeline.Bar) -> String {
        let start = bar.turn.startedAt.formatted(date: .omitted, time: .shortened)
        let length = duration(bar.turn.duration)
        if bar.working {
            return String(localized: "\(start)– (working, \(length))", comment: "console timeline (#1118): a turn under way: its start and time so far")
        }
        let end = bar.turn.endedAt.formatted(date: .omitted, time: .shortened)
        return String(localized: "\(start)–\(end) (\(length))", comment: "console timeline (#1118): a turn: its start, end and length")
    }
}

#if DEBUG
extension ConsoleTimelineModel {
    /// What `debug.console` gives of the Timeline tab (tests only).
    var debugJSON: JSONValue {
        guard let timeline else { return .null }
        var object: [String: JSONValue] = [
            "span": .string("\(span)"), "turns": .number(Double(timeline.turns)), "busy": .number(timeline.busy),
            "selected": selected.map { .string($0.uuidString) } ?? .null,
            "lanes": .array(timeline.lanes.map { lane in
                .object(["pane": .string(lane.id), "workspace": lane.workspace.map(JSONValue.string) ?? .null,
                         "title": .string(titles[lane.id] ?? ""), "working": .bool(lane.working), "busy": .number(lane.busy),
                         "open": open[lane.id].map(JSONValue.bool) ?? .null,
                         "bars": .array(lane.bars.map { bar in
                             .object(["id": .string(bar.id.uuidString), "start": .number(bar.start), "end": .number(bar.end),
                                      "working": .bool(bar.working), "label": .string(ConsoleTimelineFormat.span(bar))])
                         })])
            }),
        ]
        object["cost"] = timeline.cost.map(JSONValue.number) ?? .null
        object["groups"] = .array(groups.map { group in
            .object(["id": .string(group.id), "title": .string(group.title),
                     "slot": group.slot.map { .number(Double($0)) } ?? .null, "lanes": .array(group.lanes.map { .string($0.id) })])
        })
        return .object(object)
    }
}
#endif
