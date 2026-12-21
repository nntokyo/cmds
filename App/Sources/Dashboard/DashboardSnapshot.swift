import AppKit
import SwiftUI
import CmdsCore

/// What the dashboard window (#1036) shows at one moment: every agent pane with its state, the accounts' limits, the
/// schedules due in the next hours and the ones that failed, the latest team orders, and the Mac's load. Read from what
/// cmds already keeps (the team board, the schedule runner, the order book, the system sampler); nothing is read from
/// pane screens beyond what the team board reads.
struct DashboardSnapshot: Equatable {
    struct Agent: Identifiable, Equatable {
        var id: String           // pane id
        var tag: String?
        var workspace: String
        var workspaceTitle: String
        var group: String?
        var agent: String        // "Claude Code", "Codex", …
        var account: String?
        /// An agent on a local model (#1121): the model, shown with "local" instead of an account.
        var localModel: String?
        var state: MemberState
        var since: Date
        var contextPercent: Double?
        var contextHigh: Bool
        var costUSD: Double?
        var queued: Int
        /// The question's heading, the error's label, or the last line shown.
        var detail: String?

        /// Waits for the person: a question or permission prompt, or an error.
        var needsYou: Bool { state == .asks || state == .error }
    }

    struct Account: Identifiable, Equatable {
        var id: String           // account name, or the agent's name without one
        var limits: [UsageLimit]
    }

    struct Upcoming: Identifiable, Equatable {
        var id: String           // schedule id
        var name: String
        var at: Date
    }

    struct Failure: Identifiable, Equatable {
        var id: String           // run id
        var name: String
        var at: Date
        var reason: String
    }

    struct Order: Identifiable, Equatable {
        var id: String
        var from: String
        var to: String
        var summary: String
        var at: Date
        var outcome: TeamOrder.Outcome
    }

    var at: Date
    var agents: [Agent]
    var accounts: [Account]
    var upcoming: [Upcoming]
    /// The next run of any schedule, also beyond the timeline's hours.
    var nextSchedule: Upcoming?
    var failures: [Failure]
    var orders: [Order]
    var cpuPercent: Double?
    var memoryPercent: Double?
    var memoryPressure: Int?
    /// The local model server's last answer (#1121), and why it did not answer when that is worth saying
    /// (`LocalModelsMonitor`).
    var localModels: LocalModelsMonitor.Status?
    var localModelsProblem: String?

    /// Hours ahead the schedule timeline covers.
    static let hoursAhead: Double = 12
    /// Hours back the failed runs come from.
    static let hoursBack: Double = 24
    static let orderCount = 8

    /// Agents in the order the dashboard lists them: the ones that need the person first, then working, then the rest;
    /// longest waiting first within each.
    static func ordered(_ agents: [Agent]) -> [Agent] {
        func rank(_ state: MemberState) -> Int {
            switch state {
            case .asks, .error: 0
            case .working, .background, .switching: 1
            case .idle: 2
            case .stopped: 3
            }
        }
        return agents.sorted { a, b in
            rank(a.state) != rank(b.state) ? rank(a.state) < rank(b.state) : a.since < b.since
        }
    }
}

/// The dashboard's times in whole minutes (#1156), in the console Timeline tab's abbreviated style ("5m", "1h 5m",
/// "2d 3h"; "5分", "1時間5分" in Japanese). `now` is the read's time (`DashboardSnapshot.at`, new each wall-clock
/// minute), so a time changes once a minute and the dashboard is not laid out again in between. The minutes come from
/// `AgentFormat.wholeMinutes`: down for how long since (never below 0), up for how long until.
@MainActor
enum DashboardTime {
    /// "5m", "< 1m": how long since `date`.
    static func since(_ date: Date, now: Date) -> String {
        text(minutes: AgentFormat.wholeMinutes(since: date, now: now))
    }

    /// "5m", "< 1m": how long until `date` (under a minute only when less than a minute is left).
    static func until(_ date: Date, now: Date) -> String {
        text(minutes: AgentFormat.wholeMinutes(until: date, now: now))
    }

    /// "5 minutes", "less than a minute": how long since `date`, for VoiceOver (as `since` shows it).
    static func spoken(since date: Date, now: Date) -> String {
        spoken(minutes: AgentFormat.wholeMinutes(since: date, now: now))
    }

    /// "5 minutes", "less than a minute": how long until `date`, for VoiceOver (as `until` shows it).
    static func spoken(until date: Date, now: Date) -> String {
        spoken(minutes: AgentFormat.wholeMinutes(until: date, now: now))
    }

    /// `since` as text, read out in full by VoiceOver ("5m" would be read as "5 meters").
    static func sinceText(_ date: Date, now: Date) -> Text {
        Text(verbatim: since(date, now: now)).accessibilityLabel(spoken(since: date, now: now))
    }

    /// `until` as text, read out in full by VoiceOver.
    static func untilText(_ date: Date, now: Date) -> Text {
        Text(verbatim: until(date, now: now)).accessibilityLabel(spoken(until: date, now: now))
    }

    private static func spoken(minutes: Int) -> String {
        guard minutes >= 1 else {
            return String(localized: "less than a minute", comment: "dashboard (#1156): VoiceOver for how long an agent has been in its state, when under a minute")
        }
        return spokenFormatter.string(from: TimeInterval(minutes) * 60) ?? ""
    }

    private static func text(minutes: Int) -> String {
        guard minutes >= 1 else {
            return String(localized: "< 1m", comment: "dashboard and console (#1156): a time under a minute (since an agent's state began, a command finished, a run failed or an order was sent; until a schedule or a limit's reset)")
        }
        return shortFormatter.string(from: TimeInterval(minutes) * 60) ?? ""
    }

    private static let shortFormatter = formatter(.abbreviated, maximumUnitCount: 2)
    private static let spokenFormatter = formatter(.full, maximumUnitCount: 1)

    private static func formatter(_ style: DateComponentsFormatter.UnitsStyle,
                                  maximumUnitCount: Int) -> DateComponentsFormatter {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = style
        formatter.maximumUnitCount = maximumUnitCount
        formatter.allowedUnits = [.day, .hour, .minute]
        return formatter
    }
}

/// A percentage the view can draw: nil for NaN or infinity (`Int(_:)` traps on them).
private func finite(_ value: Double?) -> Double? { value.flatMap { $0.isFinite ? $0 : nil } }

@MainActor
extension DashboardSnapshot {
    /// The dashboard now. `keepsBoardTimer` false: the caller reads again every few seconds itself, so the team
    /// board's own timer is not started for it (it would sample every pane a second time). `members`: the board read
    /// already (shells too: only its agents are used); nil reads it here.
    static func read(_ controller: AppController, now: Date = Date(), keepsBoardTimer: Bool = true,
                     readsLocalModels: Bool = true, members: [TeamMember]? = nil) -> DashboardSnapshot {
        let members = members ?? controller.teamBoard.info(all: false, group: nil, caller: nil, forAgent: false,
                                                           keepsTimer: keepsBoardTimer).members
        // One card per pane (the board lists each pane once; kept unique for the view's identity).
        var seen = Set<String>()
        let agents = members.filter { $0.kind.isAgent && seen.insert($0.pane).inserted }.map { member in
            Agent(id: member.pane, tag: member.tag, workspace: member.workspace, workspaceTitle: member.workspaceTitle,
                  group: member.group, agent: member.agent ?? member.program ?? member.kind.rawValue, account: member.account,
                  localModel: member.localModel, state: member.state, since: member.since, contextPercent: finite(member.contextPercent),
                  contextHigh: member.contextHigh == true, costUSD: member.costUSD, queued: member.queued,
                  detail: member.question?.heading ?? member.error?.label ?? member.last)
        }
        // One row per account: each window once, the fullest any of its panes reported (panes of one account report
        // the same windows; one may be a little behind).
        var accounts: [String: [String: UsageLimit]] = [:]
        for member in members where member.kind.isAgent {
            guard let limits = member.limits, !limits.isEmpty else { continue }
            let name = [member.account, member.agent, member.kind.rawValue].compactMap { $0?.isEmpty == false ? $0 : nil }.first
                ?? member.kind.rawValue
            // A figure that is not a number (a bad report) is left out: the view turns percentages into integers.
            for limit in limits where limit.usedPercent.isFinite && (accounts[name]?[limit.id]?.usedPercent ?? -1) < limit.usedPercent {
                accounts[name, default: [:]][limit.id] = limit
            }
        }
        func windowOrder(_ id: String) -> Int { [UsageLimit.fiveHour: 0, UsageLimit.sevenDay: 1][id] ?? 2 }
        let runner = controller.scheduleRunner
        let horizon = now.addingTimeInterval(hoursAhead * 3600)
        // Due now or later (a run due a moment ago is starting: shown as now).
        let ahead = runner.schedules.compactMap { schedule -> Upcoming? in
            guard schedule.enabled, let at = schedule.nextFireAt, at >= now.addingTimeInterval(-60) else { return nil }
            return Upcoming(id: schedule.id, name: schedule.name, at: max(at, now))
        }.sorted { $0.at < $1.at }
        let upcoming = ahead.filter { $0.at <= horizon }
        let since = now.addingTimeInterval(-hoursBack * 3600)
        let failures = runner.history.filter { [.failed, .skipped, .missed].contains($0.state) && $0.startedAt >= since }
            .sorted { $0.startedAt > $1.startedAt }
            .prefix(8)
            .map { Failure(id: $0.id, name: $0.scheduleName, at: $0.startedAt, reason: $0.reason?.rawValue ?? $0.state.rawValue) }
        let orders = controller.teamBoard.orders.orders.suffix(orderCount).reversed().map { order in
            Order(id: order.id, from: order.fromTag ?? order.from ?? "you", to: order.toTag, summary: order.summary,
                  at: order.queuedAt, outcome: order.outcome)
        }
        let stats = controller.systemStats
        let memory = finite(stats.flatMap { $0.memoryTotalBytes > 0 ? Double($0.memoryUsedBytes) / Double($0.memoryTotalBytes) * 100 : nil })
        // The model server is asked in the background; its last answer shows (a new one at the next read). Not while
        // the console shows another tab than the overview.
        let localModels = LocalModelsMonitor.shared
        if readsLocalModels { localModels.touch(now: now) }
        return DashboardSnapshot(at: now, agents: ordered(agents),
                                 accounts: accounts.map { name, limits in
                                     Account(id: name, limits: limits.values.sorted {
                                         (windowOrder($0.id), $0.id) < (windowOrder($1.id), $1.id)
                                     })
                                 }.sorted { $0.id < $1.id },
                                 upcoming: upcoming, nextSchedule: ahead.first, failures: Array(failures), orders: Array(orders),
                                 // Whole percents, as shown: a tenth more is not a change to draw.
                                 cpuPercent: finite(stats?.cpuPercent)?.rounded(), memoryPercent: memory?.rounded(),
                                 memoryPressure: stats?.memoryPressure, localModels: localModels.status,
                                 localModelsProblem: localModels.problem)
    }

    /// The Mac's load as the dashboard shows it: it changes at almost every read, so its tile follows it by itself
    /// (`DashboardLoad`, #1156) and the rest is not drawn again for it.
    struct Load: Equatable {
        var cpuPercent: Double?
        var memoryPercent: Double?
        var memoryPressure: Int?
    }

    var load: Load {
        get { Load(cpuPercent: cpuPercent, memoryPercent: memoryPercent, memoryPressure: memoryPressure) }
        set {
            cpuPercent = newValue.cpuPercent
            memoryPercent = newValue.memoryPercent
            memoryPressure = newValue.memoryPressure
        }
    }

    /// The same to draw as `other`: equal but for the Mac's load and the time it was read, within the same minute of
    /// the clock. A new minute is a new snapshot, so the times it shows (`DashboardTime`, the schedule timeline's now)
    /// are at most one read old (#1156).
    func showsTheSame(as other: DashboardSnapshot) -> Bool {
        var same = self
        same.at = other.at
        same.load = other.load
        return same == other && Self.minute(of: at) == Self.minute(of: other.at)
    }

    private static func minute(of date: Date) -> Double { (date.timeIntervalSinceReferenceDate / 60).rounded(.down) }
}
