import AppKit
import CmdsCore
import UserNotifications
import os

private let proposalLog = Logger(subsystem: "tokyo.n-n.cmds", category: "schedule")

/// Schedules agents propose (#551, MCP `propose_schedule`, `schedule.propose`) and runs they ask for
/// (`request_schedule_run`, `schedule.request_run`). Nothing is added or run by the agent: a proposal opens in the
/// schedule editor, filled in, and only the user's Save adds it; a run request is a notification whose Run Now runs it.
/// Kept in memory only (a relaunch forgets them), at most `maxPending`, for `lifetime`.
@MainActor
final class ScheduleProposals {
    static let shared = ScheduleProposals()

    static let maxPending = 5
    static let lifetime: TimeInterval = 24 * 3600
    static let proposalCategory = "cmds.schedule.proposal"
    static let runRequestCategory = "cmds.schedule.runRequest"
    static let reviewAction = "cmds.schedule.review"
    static let runRequestAction = "cmds.schedule.runRequested"
    nonisolated static let proposalKey = "scheduleProposal"
    nonisolated static let runRequestKey = "scheduleRunRequest"

    struct Proposal {
        let id: String
        let draft: ScheduleDraft
        /// The pane of the agent that proposed it (the schedule's origin once saved).
        let pane: String?
        /// Its workspace's title then, for the editor's note and the notification.
        let workspace: String
        let createdAt: Date
    }

    private(set) var pending: [Proposal] = []
    private var counter = 0

    /// Checks `draft` as `schedule.add` would (a problem is the agent's error) and keeps it until the user saves or
    /// cancels it in the editor. Notifies the user.
    func propose(_ draft: ScheduleDraft, pane: String?, controller: AppController) throws -> Proposal {
        let runner = controller.scheduleRunner
        try runner.requireWritable()
        let problems = runner.problems(draft, excluding: nil, full: true)
        if !problems.isEmpty {
            throw RPCError.invalidParams(problems.map(\.english).joined(separator: "; "))
        }
        expire()
        counter += 1
        let workspace = pane.flatMap { controller.pane(id: $0) }.flatMap { controller.workspace(id: $0.workspaceID) }
        let proposal = Proposal(id: "proposal-\(counter)", draft: draft, pane: pane,
                                workspace: workspace?.displayTitle ?? String(localized: "another app", comment: "who proposed a schedule when no workspace is known"),
                                createdAt: Date())
        pending.append(proposal)
        if pending.count > Self.maxPending { pending.removeFirst(pending.count - Self.maxPending) }
        proposalLog.info("schedule proposal \(proposal.id, privacy: .public) from an agent (\(draft.trigger.type, privacy: .public), \(draft.action.type, privacy: .public))")
        post(identifier: proposal.id, category: Self.proposalCategory,
             title: String(localized: "An agent proposes a schedule", comment: "notification title (#551)"),
             body: String(localized: "“\(draft.name)” from \(proposal.workspace): \(ScheduleText.action(draft.action)). Review it before it is added.",
                          comment: "notification body: a schedule an agent proposed (#551)"),
             userInfo: [Self.proposalKey: proposal.id])
        return proposal
    }

    /// The proposal with `id`, still pending (the notification's Review).
    func proposal(id: String) -> Proposal? {
        expire()
        return pending.first { $0.id == id }
    }

    /// The editor's Save: `draft` (the proposal as the user left it) added, its origin the agent's pane.
    @discardableResult
    func accept(_ proposal: Proposal, draft: ScheduleDraft, runner: ScheduleRunner) throws -> Schedule {
        let schedule = try runner.add(draft, origin: .api(pane: proposal.pane))
        proposalLog.info("schedule proposal \(proposal.id, privacy: .public) saved by the user as \(schedule.id, privacy: .public)")
        finish(proposal.id)
        return schedule
    }

    /// Saved or cancelled in the editor: no longer pending.
    func finish(_ id: String) {
        pending.removeAll { $0.id == id }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.notificationID(id)])
    }

    /// A run of schedule `id` an agent asks for: a notification with Run Now; nothing runs until the user clicks it.
    func requestRun(id: String, pane: String?, controller: AppController) throws {
        let runner = controller.scheduleRunner
        try runner.requireWritable()
        guard let schedule = runner.schedule(id: id) else { throw RPCError.notFound("schedule not found: \(id)") }
        let workspace = pane.flatMap { controller.pane(id: $0) }.flatMap { controller.workspace(id: $0.workspaceID) }
        proposalLog.info("run of schedule \(id, privacy: .public) requested by an agent")
        post(identifier: "run-\(id)", category: Self.runRequestCategory,
             title: String(localized: "An agent asks to run “\(schedule.name)” now", comment: "notification title (#551)"),
             body: String(localized: "From \(workspace?.displayTitle ?? String(localized: "another app", comment: "who proposed a schedule when no workspace is known")): \(ScheduleText.action(schedule.action))",
                          comment: "notification body: an agent asks to run a schedule now (#551)"),
             userInfo: [Self.runRequestKey: id])
    }

    /// The run request's Run Now.
    func runRequested(id: String, controller: AppController) {
        do {
            let run = try controller.scheduleRunner.runNow(id: id)
            proposalLog.info("schedule \(id, privacy: .public) run \(run.id, privacy: .public) from an agent's request, confirmed by the user")
        } catch {
            proposalLog.error("requested run of \(id, privacy: .public): \(String(describing: error), privacy: .public)")
        }
    }

    private func expire() {
        let now = Date()
        pending.removeAll { now.timeIntervalSince($0.createdAt) > Self.lifetime }
    }

    private static func notificationID(_ id: String) -> String { "cmds.schedule.agent.\(id)" }

    private func post(identifier: String, category: String, title: String, body: String, userInfo: [String: Any]) {
        #if DEBUG
        if debugCapturesNotifications {
            debugNotifications.append(["title": .string(title), "body": .string(body), "category": .string(category),
                                       "id": .string(identifier)])
            return
        }
        #endif
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.categoryIdentifier = category
        content.userInfo = userInfo.merging(["schedules": true]) { first, _ in first }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: Self.notificationID(identifier), content: content,
                                                                     trigger: nil))
    }
}
