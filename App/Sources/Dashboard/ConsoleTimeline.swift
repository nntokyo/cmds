import AppKit
import CmdsCore
import SwiftUI

/// How far back the console's Timeline tab looks (#1118).
enum ConsoleTimelineSpan: Int, CaseIterable, Identifiable {
    case hour = 1, sixHours = 6, day = 24

    static let defaultsKey = "ConsoleTimelineSpan"

    var id: Int { rawValue }
    var seconds: TimeInterval { Double(rawValue) * 3600 }
    /// The span's end is now rounded up to this: about a point of the track or less (a 300-point track takes 12 s a
    /// point for an hour, 72 s for 6 hours), so a read a few seconds after the last one draws nothing new.
    var step: TimeInterval { self == .hour ? 5 : 60 }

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
        /// The workspace's id; "closed:" and the name it had (or "closed" with none) for turns of panes no longer open.
        var id: String
        /// As shown.
        var title: String
        /// As the turns keep it (`AgentTurn.workspace`).
        var raw: String?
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
    /// Each bar's times by turn id (`ConsoleTimelineFormat.span`), its tooltip and VoiceOver label.
    @Published var labels: [UUID: String] = [:]
    @Published var span: ConsoleTimelineSpan
    /// The turn whose details show (a bar clicked). Unselected in any way but Esc (`clearByEscape`): `onCleared`.
    @Published var selected: UUID? {
        didSet {
            if selected == nil, oldValue != nil, !clearingByEscape { onCleared?() }
        }
    }
    /// The selection was cleared other than by Esc (its bar clicked again, the card's close button, the turn gone):
    /// the keys go back to the pane when the tab holds them.
    var onCleared: (() -> Void)?
    private var clearingByEscape = false
    /// The panes of the timeline still open, with whether the chat can show their conversation.
    @Published var open: [String: Bool] = [:]

    init() {
        let saved = AppSettings.shared.defaults.integer(forKey: ConsoleTimelineSpan.defaultsKey)
        span = ConsoleTimelineSpan(rawValue: saved) ?? .sixHours
    }

    /// Esc: the details closed, the keys kept (a held Esc must not reach the pane, where it would stop the agent).
    func clearByEscape() {
        clearingByEscape = true
        selected = nil
        clearingByEscape = false
    }

    /// The timeline read again for the span, at `now` (the console's 3-second reads; a click on the span). What it
    /// shows is published only when it changed: the span's end moves by `ConsoleTimelineSpan.step`, so most reads
    /// draw nothing.
    func read(_ controller: AppController, now: Date = Date()) {
        let step = span.step
        // The span ends at now rounded up (where a turn under way is drawn to); a turn under way counts its time to
        // now rounded down, never more than it took (to the second in its first minute, while it shows seconds).
        let end = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / step).rounded(.up) * step)
        let counted = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / step).rounded(.down) * step)
        var panes: [AgentTimeline.OpenPane] = []
        // A turn is under way while its pane's agent works or asks (Esc ends a turn without a `Stop`).
        var working: Set<String> = []
        var workspaceOf: [String: String] = [:]
        for workspace in controller.workspaces {
            for pane in workspace.panes.values where pane.terminal != nil {
                // The sessions it knows: a closed pane's turns of one of them go to its lane.
                let sessions = [pane.agentUsage?.sessionID, pane.agentSession?.sessionID, pane.resumeOffer?.sessionID]
                    .compactMap { $0 } + pane.sessionLineage
                panes.append(AgentTimeline.OpenPane(id: pane.id, workspace: workspace.title, pane: pane.title,
                                                    agent: pane.agentUsage?.agent ?? pane.agentSession?.agent,
                                                    sessions: Set(sessions)))
                if pane.agentActivity == .busy || pane.agentActivity == .needsInput { working.insert(pane.id) }
                workspaceOf[pane.id] = workspace.id
            }
        }
        // A closed pane's turns go under the open workspace of the name they were taken in (most likely theirs); not
        // when two open workspaces have that name.
        var byTitle: [String: String] = [:]
        var shared: Set<String> = []
        for workspace in controller.workspaces {
            if byTitle[workspace.title] == nil {
                byTitle[workspace.title] = workspace.id
            } else {
                shared.insert(workspace.title)
            }
        }
        for title in shared { byTitle[title] = nil }
        let underWay = controller.agentTurnTracker.openTurns(at: now, working: working).map { item in
            guard item.working, now.timeIntervalSince(item.turn.startedAt) >= 60 else { return item }
            var turn = item.turn
            turn.endedAt = max(counted, turn.startedAt)
            return (turn: turn, working: true)
        }
        // A pane's turns from before cmds started again or its workspace was reopened go to its lane.
        let logged = AgentTimeline.reassigned(controller.agentTurns.turns, to: panes, sharedWorkspaces: shared)
        let next = AgentTimeline(logged: logged, open: underWay, from: end.addingTimeInterval(-span.seconds), to: end)
        var open: [String: Bool] = [:]
        var labels: [UUID: String] = [:]
        for lane in next.lanes {
            if workspaceOf[lane.id] != nil, let pane = controller.pane(id: lane.id) {
                open[lane.id] = pane.chatSource != nil
            }
            for bar in lane.bars { labels[bar.id] = ConsoleTimelineFormat.span(bar) }
        }
        let colors = ConsoleWorkspaceColors.shared
        colors.keep(Set(controller.workspaces.map(\.id)))
        let groups = next.grouped { lane -> String in
            workspaceOf[lane.id] ?? lane.workspace.flatMap { byTitle[$0] }
                ?? lane.workspace.flatMap { $0.isEmpty ? nil : "closed:" + $0 } ?? "closed"
        }.map { key, lanes -> Group in
            let raw = lanes.first?.workspace
            if let workspace = controller.workspace(id: key) {
                // Handed out in this order the first time: the most recently active workspace takes the first colour.
                return Group(id: key, title: workspace.displayTitle, raw: workspace.title, slot: colors.slot(for: key),
                             lanes: lanes)
            }
            let title = raw.flatMap { $0.isEmpty ? nil : DefaultTitle.localized($0) }
                ?? String(localized: "Closed workspace",
                          comment: "console timeline (#1118): turns whose workspace is not known")
            return Group(id: key, title: title, raw: raw, slot: nil, lanes: lanes)
        }
        let titles = ConsoleTimelineFormat.titles(groups)
        if timeline != next { timeline = next }
        if self.groups != groups { self.groups = groups }
        if self.titles != titles { self.titles = titles }
        if self.labels != labels { self.labels = labels }
        if self.open != open { self.open = open }
        // A selection whose turn left the span goes.
        if let selected, labels[selected] == nil { self.selected = nil }
    }
}

/// The console's Timeline tab: the agents' turns over the last hour, 6 hours or day, by workspace (each in its own
/// colour) and pane, the most recently active first; a click on a turn shows its details (Esc closes them).
@MainActor
struct ConsoleTimelineView: View {
    @ObservedObject var model: ConsoleTimelineModel
    /// The span changed (saved and read again).
    let onSpan: (ConsoleTimelineSpan) -> Void
    let showPane: (String) -> Void
    let talk: (String) -> Void
    /// A turn was selected: the keys go to the tab, so Esc closes its details.
    let onSelect: () -> Void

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
                        // Under the figures, where it shows without scrolling to it.
                        if let found = selection {
                            TurnDetails(bar: found.bar, label: model.labels[found.bar.id] ?? "",
                                        workspace: found.group.title, pane: model.titles[found.bar.turn.paneID] ?? "",
                                        color: ConsoleWorkspaceColors.color(found.group.slot),
                                        open: model.open[found.bar.turn.paneID], showPane: showPane, talk: talk) {
                                model.selected = nil
                            }
                        }
                        VStack(alignment: .leading, spacing: 14) {
                            Axis(timeline: timeline)
                            ForEach(model.groups) { group in
                                GroupSection(group: group, grid: Self.grid(timeline), model: model, select: select)
                            }
                        }
                    }
                }
            }
            .padding(12)
        }
    }

    /// A click on a turn: selects it (again: unselects).
    private func select(_ id: UUID) {
        model.selected = model.selected == id ? nil : id
        if model.selected != nil { onSelect() }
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
    let select: (UUID) -> Void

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
                LaneRow(lane: lane, title: model.titles[lane.id] ?? "", workspace: group.title, color: color,
                        showsBusy: group.lanes.count > 1, grid: grid, model: model, select: select)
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
/// its turns as bars on a track across the span, with hairlines at the quarters behind them. A click anywhere on the
/// track picks the turn nearest the pointer, so turns closer together than a click's width (6 h, 24 h) can each be
/// picked; VoiceOver reaches each turn on its own.
@MainActor
private struct LaneRow: View {
    let lane: AgentTimeline.Lane
    /// Its pane's name (`ConsoleTimelineFormat.titles`); empty: the workspace's own.
    let title: String
    /// Its workspace's name (VoiceOver's name for the lane when the pane has none of its own).
    let workspace: String
    let color: Color
    /// Its own time shown (a workspace with more than one lane; else the workspace's is the same).
    let showsBusy: Bool
    let grid: [Double]
    @ObservedObject var model: ConsoleTimelineModel
    let select: (UUID) -> Void

    static let trackHeight: CGFloat = 20
    static let barHeight: CGFloat = 12
    /// The selected bar's ring, around it.
    static let ring: CGFloat = 3
    /// How far beside a turn a click still picks it.
    static let reach: CGFloat = 6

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
                let width = geometry.size.width
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.primary.opacity(0.035))
                        .accessibilityHidden(true)
                    ForEach(grid, id: \.self) { position in
                        Rectangle()
                            .fill(ConsoleWorkspaceColors.grid)
                            .frame(width: 1, height: Self.trackHeight)
                            .offset(x: (CGFloat(position) * width - 0.5).rounded())
                            .accessibilityHidden(true)
                    }
                    ForEach(lane.bars) { bar in
                        BarMark(bar: bar, label: model.labels[bar.id] ?? "", color: color, width: width,
                                selected: model.selected == bar.id) { select(bar.id) }
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { location in
                    if let bar = Self.nearest(lane.bars, to: location.x, width: width) { select(bar.id) }
                }
            }
            .frame(height: Self.trackHeight)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title.isEmpty ? workspace : title)
    }

    /// Where a turn is drawn on a track `width` wide: its centre and width. At least 4 points wide; 1 point kept clear
    /// at each end, so turns next to each other stay apart; kept inside the track with its ring.
    static func place(_ bar: AgentTimeline.Bar, width: CGFloat) -> (center: CGFloat, width: CGFloat) {
        let barWidth = max(CGFloat(bar.end - bar.start) * width - 2, 4)
        let half = barWidth / 2 + ring
        let center = CGFloat(bar.start) * width + 1 + barWidth / 2
        return (min(max(center, half), max(width - half, half)), barWidth)
    }

    /// The turn a click at `x` picks: the one it is on or nearest to (within `reach`); of turns drawn over each other,
    /// the one whose middle is nearest.
    static func nearest(_ bars: [AgentTimeline.Bar], to x: CGFloat, width: CGFloat) -> AgentTimeline.Bar? {
        var best: (bar: AgentTimeline.Bar, distance: CGFloat, offset: CGFloat)?
        for bar in bars {
            let place = Self.place(bar, width: width)
            let offset = abs(x - place.center)
            let distance = max(0, offset - place.width / 2)
            guard distance <= reach else { continue }
            if let found = best, (found.distance, found.offset) <= (distance, offset) { continue }
            best = (bar, distance, offset)
        }
        return best?.bar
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

/// One turn on its lane's track, in its workspace's colour (`LaneRow.place`); one under way also hatched; the selected
/// one has a ring around it. Its lane takes the clicks; to VoiceOver it is a button of its own.
@MainActor
private struct BarMark: View {
    let bar: AgentTimeline.Bar
    /// Its times (`ConsoleTimelineFormat.span`).
    let label: String
    let color: Color
    let width: CGFloat
    let selected: Bool
    let toggle: () -> Void

    var body: some View {
        let place = LaneRow.place(bar, width: width)
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        shape
            .fill(color)
            .overlay {
                if bar.working {
                    Hatch()
                        .stroke(Color.black.opacity(0.3), lineWidth: 1.5)
                        .clipShape(shape)
                }
            }
            .frame(width: place.width, height: LaneRow.barHeight)
            .padding(LaneRow.ring)
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color.primary, lineWidth: 2)
                }
            }
            // On the turn itself, not on the whole track `position` fills.
            .help(label)
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : [.isButton])
            .accessibilityAction { toggle() }
            .position(x: place.center, y: LaneRow.trackHeight / 2)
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

/// The selected turn: where, which model and account, when, how long and what it cost; its pane when still open. Esc
/// closes it while the tab holds the keys (`ConsoleViewController`).
@MainActor
private struct TurnDetails: View {
    let bar: AgentTimeline.Bar
    /// Its times (`ConsoleTimelineFormat.span`).
    let label: String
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
            Text(verbatim: label)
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
    /// Each lane's title by pane id: its pane's name, numbered over the workspace's lanes in the span when two share
    /// one ("zsh (2)", in the order the panes opened: pane ids are "p" and a number given in order); empty when it is
    /// the workspace's own name (a pane titled by the folder the workspace is named after).
    static func titles(_ groups: [ConsoleTimelineModel.Group]) -> [String: String] {
        var titles: [String: String] = [:]
        for group in groups {
            // An agent on a local model (#1136): named by its agent and model while its pane's title is still the
            // typed `ollama launch` line (an agent's own title, its topic, is kept).
            var local: Set<String> = []
            let names = Dictionary(uniqueKeysWithValues: group.lanes.map { lane -> (String, String) in
                guard let name = LocalModelLaunch.name(ofTypedLine: lane.pane) else { return (lane.id, lane.pane) }
                local.insert(lane.id)
                return (lane.id, name)
            })
            func shown(_ id: String, _ name: String) -> String {
                local.contains(id) ? String(localized: "\(name) · local",
                                            comment: "dashboard agent card (#1121): a local model in place of the account") : name
            }
            let same = Dictionary(grouping: names.keys, by: { names[$0] ?? "" }).mapValues { ids in
                ids.sorted { ($0.count, $0) < ($1.count, $1) }
            }
            for (id, name) in names {
                let ids = same[name] ?? []
                if ids.count > 1, let number = ids.firstIndex(of: id) {
                    titles[id] = "\(shown(id, name)) (\(number + 1))"
                } else {
                    titles[id] = name == group.title || name == group.raw ? "" : shown(id, name)
                }
            }
        }
        return titles
    }

    /// "1h 5m", "12m", "40s" (in English).
    static func duration(_ seconds: TimeInterval) -> String {
        let formatter = seconds >= 3600 ? hoursFormatter : seconds >= 60 ? minutesFormatter : secondsFormatter
        return formatter.string(from: max(0, seconds.rounded())) ?? ""
    }

    /// Made once for each set of units (every bar and figure is formatted on each read).
    private static let hoursFormatter = formatter([.hour, .minute])
    private static let minutesFormatter = formatter([.minute])
    private static let secondsFormatter = formatter([.second])

    private static func formatter(_ units: NSCalendar.Unit) -> DateComponentsFormatter {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.allowedUnits = units
        formatter.maximumUnitCount = 2
        return formatter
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
                                      "working": .bool(bar.working), "label": .string(labels[bar.id] ?? "")])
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
