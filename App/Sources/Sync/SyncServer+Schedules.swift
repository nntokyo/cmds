import CmdsCore
import Foundation

/// The schedules on the phone, read only (docs/internals/sync-protocol.md "Schedules", #45 phase 3): phones that list
/// `SyncFeature.schedules` get a `schedules` summary right after `welcome` and `state`, and again when the runner reports
/// a change, at most once per `SyncSchedules.interval`. What it carries is decided by `SyncSchedules` (CmdsCore): no
/// prompts, commands, texts, folders or session ids. Phones with `SyncFeature.scheduleActions` may run a schedule now or
/// turn it on or off (`actOnSchedule`, #497); nothing else about a schedule can be changed from the phone.
extension SyncServer {
    func observeSchedules() {
        schedulesCancellable = AppController.shared.scheduleRunner.changes.sink { [weak self] _ in
            self?.schedulesDidChange()
        }
    }

    private var schedulePhones: [Client] {
        clients.values.filter { $0.authenticated && $0.wantsSchedules }
    }

    private func currentSchedules() -> ServerMessage {
        let runner = AppController.shared.scheduleRunner
        return .schedules(SyncSchedules.message(list: runner.list(), runs: runner.runs(scheduleID: nil,
                                                                                       limit: SyncSchedules.maxRuns)))
    }

    /// The summary for a phone that just connected (it may be ahead of the last broadcast).
    func sendSchedules(to client: Client) {
        send(currentSchedules(), to: client)
    }

    /// `scheduleAction`: Run Now, or turning a schedule on or off, as Window › Schedules does (same checks), answered
    /// with `scheduleActionResult` and then the schedules as they are now.
    func actOnSchedule(_ request: ClientMessage.ScheduleAction, from client: Client) {
        let runner = AppController.shared.scheduleRunner
        func answer(_ ok: Bool, _ message: String? = nil) {
            send(.scheduleActionResult(.init(id: request.id, action: request.action, ok: ok, message: message)),
                 to: client)
            if ok, client.wantsSchedules { sendSchedules(to: client) }
        }
        guard let command = request.command else {
            return answer(false, "unknown schedule action: \(request.action)")
        }
        guard let entry = runner.list().schedules.first(where: { $0.schedule.id == request.id }) else {
            return answer(false, "schedule not found: \(request.id)")
        }
        do {
            switch command {
            case .runNow:
                guard entry.activeRun == nil else { return answer(false, "the schedule is already running") }
                let run = try runner.runNow(id: request.id)
                scheduleLog.info("schedule \(request.id, privacy: .public) run now from \(client.deviceName, privacy: .public): \(run.id, privacy: .public)")
            case .enable, .disable:
                let on = command == .enable
                guard entry.schedule.enabled != on else { return answer(true) }
                var draft = entry.schedule.draft
                draft.enabled = on
                let problems = runner.problems(draft, excluding: request.id,
                                               full: ScheduleValidation.needsFullCheck(old: entry.schedule.draft, new: draft))
                guard problems.isEmpty else {
                    return answer(false, problems.map(ScheduleText.problem).joined(separator: " "))
                }
                try runner.update(id: request.id) { $0.enabled = on }
                scheduleLog.info("schedule \(request.id, privacy: .public) turned \(on ? "on" : "off", privacy: .public) from \(client.deviceName, privacy: .public)")
            }
            answer(true)
        } catch let error as RPCError {
            answer(false, error.message)
        } catch {
            answer(false, "\(error)")
        }
    }

    /// A change: one broadcast once `SyncSchedules.interval` has passed since the previous one.
    private func schedulesDidChange() {
        guard !schedulePhones.isEmpty else {
            lastSchedulesData = nil
            return
        }
        guard !schedulesScheduled else { return }
        schedulesScheduled = true
        let delay = SyncSchedules.delay(lastSentAt: lastSchedulesSentAt)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated { self?.broadcastSchedules() }
        }
    }

    private func broadcastSchedules() {
        schedulesScheduled = false
        let phones = schedulePhones
        guard !phones.isEmpty else { return }
        lastSchedulesSentAt = Date()
        guard let data = try? codec.encode(currentSchedules()), data != lastSchedulesData else { return }
        lastSchedulesData = data
        for client in phones { client.connection.send(data) }
    }
}
