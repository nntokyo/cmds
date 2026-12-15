import AppKit
import CmdsCore
import UserNotifications
import os

private let proposalLog = Logger(subsystem: "tokyo.n-n.cmds", category: "schedule")

/// Schedules agents propose (#551, MCP `propose_schedule`, `schedule.propose`) and runs they ask for
/// (`request_schedule_run`, `schedule.request_run`). Nothing is added or run by the agent: a proposal opens in the
/// schedule editor, filled in, and only the user's Save adds it; a run request is a notification whose Run Now runs it.
/// Kept in memory only (a relaunch forgets them). Limits per agent pane keep a looping agent from flooding the user.
@MainActor
final class ScheduleProposals {
    static let shared = ScheduleProposals()

    static let maxPending = 5
    /// Pending proposals of one agent pane at most.
    static let maxPendingPerPane = 2
    /// One proposal, and one run request, per agent pane in this time.
    static let interval: TimeInterval = 60
    static let lifetime: TimeInterval = 24 * 3600
    /// A run request's Run Now works this long.
    static let runRequestLifetime: TimeInterval = 3600
    /// Spaces or tabs in a row refused in one-line texts of a proposal (a command, shell text, a title): they could push
    /// the rest of the line out of the editor's field.
    static let maxBlankRun = 4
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
        /// Proposed while the limit of schedules on was reached: saved off unless the user makes room (#782).
        var atLimit = false
    }

    /// A run an agent asked for: Run Now works while the schedule is as it was then, for `runRequestLifetime`.
    struct RunRequest {
        let id: String
        let scheduleID: String
        let action: ScheduleAction
        let createdAt: Date
    }

    private(set) var pending: [Proposal] = []
    private var runRequests: [RunRequest] = []
    /// When each agent pane last proposed, and last asked for a run.
    private var lastProposal: [String: Date] = [:]
    private var lastRunRequest: [String: Date] = [:]

    /// Checks `draft` as `schedule.add` would (a problem is the agent's error), stores a pane given by id as its tag
    /// (as `schedule.add` does, so the editor shows that pane) and keeps it until the user saves or cancels it in the
    /// editor. Notifies the user.
    func propose(_ draft: ScheduleDraft, pane: String?, controller: AppController) throws -> Proposal {
        let runner = controller.scheduleRunner
        try runner.requireWritable()
        expire()
        let key = pane ?? ""
        if let last = lastProposal[key], Date().timeIntervalSince(last) < Self.interval {
            throw RPCError.invalidParams("one proposal a minute: wait, and tell the user what you proposed")
        }
        guard pending.filter({ $0.pane == pane }).count < Self.maxPendingPerPane else {
            throw RPCError.invalidParams("you have \(Self.maxPendingPerPane) proposals waiting for the user; wait until they review them")
        }
        let stored = try runner.storingPaneTags(draft)
        guard !pending.contains(where: { $0.draft == stored }) else {
            throw RPCError.invalidParams("the same schedule is already waiting for the user")
        }
        if let blank = Self.blankRunProblem(stored) { throw RPCError.invalidParams(blank) }
        let problems = runner.problems(stored, excluding: nil, full: true)
        // The limit of schedules on alone is the user's to sort out: the proposal reaches them, saved off unless they
        // make room (#782).
        let atLimit = !problems.isEmpty && problems.allSatisfy { $0 == .tooManySchedules }
        if !problems.isEmpty, !atLimit {
            throw RPCError.invalidParams(problems.map(\.english).joined(separator: "; "))
        }
        let workspace = pane.flatMap { controller.pane(id: $0) }.flatMap { controller.workspace(id: $0.workspaceID) }
        let proposal = Proposal(id: "proposal-" + UUID().uuidString, draft: stored, pane: pane,
                                workspace: workspace.map { Self.label($0.displayTitle) } ?? String(localized: "another app", comment: "who proposed a schedule when no workspace is known"),
                                createdAt: Date(), atLimit: atLimit)
        lastProposal[key] = Date()
        pending.append(proposal)
        while pending.count > Self.maxPending { finish(pending[0].id) }
        proposalLog.info("schedule proposal \(proposal.id, privacy: .public) from an agent (\(draft.trigger.type, privacy: .public), \(draft.action.type, privacy: .public))")
        post(identifier: proposal.id, category: Self.proposalCategory,
             title: String(localized: "An agent proposes a schedule", comment: "notification title (#551)"),
             body: String(localized: "“\(Self.label(draft.name))” from \(proposal.workspace): \(ScheduleText.action(stored.action)). Review it before it is added.",
                          comment: "notification body: a schedule an agent proposed (#551)")
                + (atLimit ? "\n" + String(localized: "50 schedules are already on: it is saved off unless you turn one off first.",
                                          comment: "notification body addition: a proposal at the limit of schedules on (#782)") : ""),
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

    /// Saved, cancelled, pushed out or expired: no longer pending, and its notification goes.
    func finish(_ id: String) {
        pending.removeAll { $0.id == id }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.notificationID(id)])
    }

    /// A run of schedule `id` an agent asks for: a notification with Run Now; nothing runs until the user clicks it.
    func requestRun(id: String, pane: String?, controller: AppController) throws {
        let runner = controller.scheduleRunner
        try runner.requireWritable()
        guard let schedule = runner.schedule(id: id) else { throw RPCError.notFound("schedule not found: \(id)") }
        expire()
        let key = pane ?? ""
        if let last = lastRunRequest[key], Date().timeIntervalSince(last) < Self.interval {
            throw RPCError.invalidParams("one run request a minute: wait for the user")
        }
        guard !runRequests.contains(where: { $0.scheduleID == id }) else {
            throw RPCError.invalidParams("the user was already asked to run \(id)")
        }
        lastRunRequest[key] = Date()
        let request = RunRequest(id: "run-" + UUID().uuidString, scheduleID: id, action: schedule.action, createdAt: Date())
        runRequests.append(request)
        let workspace = pane.flatMap { controller.pane(id: $0) }.flatMap { controller.workspace(id: $0.workspaceID) }
        let from = workspace.map { Self.label($0.displayTitle) } ?? String(localized: "another app", comment: "who proposed a schedule when no workspace is known")
        var body = String(localized: "Requested by an agent in \(from): \(ScheduleText.action(schedule.action))",
                          comment: "notification body: an agent asks to run a schedule now (#551)")
        if !schedule.enabled {
            body += " " + String(localized: "(The schedule is turned off; Run Now runs it once.)", comment: "notification body addition (#551)")
        }
        proposalLog.info("run of schedule \(id, privacy: .public) requested by an agent")
        post(identifier: request.id, category: Self.runRequestCategory,
             title: String(localized: "An agent asks to run “\(Self.label(schedule.name))” now", comment: "notification title (#551)"),
             body: body, userInfo: [Self.runRequestKey: request.id])
    }

    /// The run request's Run Now: runs the schedule if the request is recent and the schedule still does what the
    /// notification said; otherwise (and when the run cannot start) the user is told.
    func runRequested(id requestID: String, controller: AppController) {
        expire()
        guard let index = runRequests.firstIndex(where: { $0.id == requestID }) else {
            return notifyFailure(String(localized: "The request has expired. Run the schedule from the Schedules window if you still want to.", comment: "notification (#551)"))
        }
        let request = runRequests.remove(at: index)
        guard let schedule = controller.scheduleRunner.schedule(id: request.scheduleID), schedule.action == request.action else {
            return notifyFailure(String(localized: "The schedule changed or was removed after the agent asked; nothing was run.", comment: "notification (#551)"))
        }
        do {
            let run = try controller.scheduleRunner.runNow(id: schedule.id)
            proposalLog.info("schedule \(schedule.id, privacy: .public) run \(run.id, privacy: .public) from an agent's request, confirmed by the user")
        } catch {
            proposalLog.error("requested run of \(schedule.id, privacy: .public): \(String(describing: error), privacy: .public)")
            notifyFailure(ScheduleText.error(error))
        }
    }

    // MARK: Checks and text

    /// A one-line text of `draft` with `maxBlankRun` spaces or tabs in a row (the agent's error), else nil.
    static func blankRunProblem(_ draft: ScheduleDraft) -> String? {
        var lines: [(String, String)] = [("name", draft.name)]
        switch draft.action {
        case .startWorkspace(let start):
            lines.append(("command", start.command ?? ""))
            lines.append(("title", start.title ?? ""))
        case .sendText(let send):
            if send.to == .shell { lines.append(("text", send.text)) }
        case .continueSession: break
        }
        let run = String(repeating: " ", count: maxBlankRun)
        for (what, text) in lines where text.replacingOccurrences(of: "\t", with: " ").contains(run) {
            return "the \(what) has \(maxBlankRun) or more spaces in a row; write it without them"
        }
        return nil
    }

    /// What the proposal will type or start, in full (the editor's fields are one line high): each text with its
    /// lines and characters, and settings the editor does not show.
    static func details(_ draft: ScheduleDraft) -> String {
        func block(_ title: String, _ text: String) -> String {
            let lines = text.components(separatedBy: .newlines).count
            return String(localized: "\(title) (\(lines) lines, \(text.count) characters):", comment: "schedule editor: proposal details heading (#551)")
                + "\n" + text
        }
        var parts: [String] = []
        switch draft.action {
        case .startWorkspace(let start):
            parts.append(block(String(localized: "Folder", comment: "proposal details (#551)"), start.cwd))
            if let command = start.command { parts.append(block(String(localized: "Command", comment: "proposal details (#551)"), command)) }
            if let prompt = start.prompt { parts.append(block(String(localized: "First prompt", comment: "proposal details (#551)"), prompt)) }
            if let account = start.account { parts.append(String(localized: "Account: \(account)", comment: "proposal details (#551)")) }
        case .continueSession(let session):
            parts.append(String(localized: "Session: \(session.sessionID)", comment: "proposal details (#551)"))
            if let account = session.account { parts.append(String(localized: "Account: \(account)", comment: "proposal details (#551)")) }
            parts.append(block(String(localized: "Prompt", comment: "proposal details (#551)"), session.prompt))
        case .sendText(let send):
            parts.append(block(String(localized: "Text", comment: "proposal details (#551)"), send.text))
        }
        if !draft.enabled { parts.append(String(localized: "Saved turned off.", comment: "proposal details (#551)")) }
        return parts.joined(separator: "\n\n")
    }

    /// A name from an agent or a folder, for notifications and speech: one line, no control or format characters
    /// (bidi overrides, zero-width), at most 40 characters.
    nonisolated static func label(_ text: String, limit: Int = 40) -> String {
        let cleaned = String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: return " "
            default: return scalar
            }
        })).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return cleaned.count > limit ? String(cleaned.prefix(limit - 1)) + "…" : cleaned
    }

    private func expire() {
        let now = Date()
        for proposal in pending where now.timeIntervalSince(proposal.createdAt) > Self.lifetime { finish(proposal.id) }
        let old = runRequests.filter { now.timeIntervalSince($0.createdAt) > Self.runRequestLifetime }
        runRequests.removeAll { now.timeIntervalSince($0.createdAt) > Self.runRequestLifetime }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: old.map { Self.notificationID($0.id) })
        lastProposal = lastProposal.filter { now.timeIntervalSince($0.value) < Self.interval }
        lastRunRequest = lastRunRequest.filter { now.timeIntervalSince($0.value) < Self.interval }
    }

    private static func notificationID(_ id: String) -> String { "cmds.schedule.agent.\(id)" }

    private func notifyFailure(_ text: String) {
        post(identifier: "failed-" + UUID().uuidString, category: ScheduleRunner.notificationCategory,
             title: String(localized: "The requested run did not start", comment: "notification title (#551)"), body: text,
             userInfo: [:])
    }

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

    #if DEBUG
    /// Tests: the pending run requests (`debug.schedule_proposal`), and forgetting the per-pane limits.
    var debugRunRequests: [JSONValue] {
        runRequests.map { ["id": .string($0.id), "schedule": .string($0.scheduleID)] }
    }
    func debugResetLimits() {
        lastProposal = [:]
        lastRunRequest = [:]
    }
    #endif
}
