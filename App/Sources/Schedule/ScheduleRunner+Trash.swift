import Foundation
import CmdsCore

/// Recently Deleted (`schedules-deleted.json`, #449): every schedule removed, and every element of `schedules.json`
/// dropped while it was read, is kept as it was for `ScheduleTrash.retention`, so a schedule's folder and prompt are
/// never lost with it. `schedule.deleted` lists them; `schedule.restore` puts one back.
extension ScheduleRunner {
    func loadTrash() {
        switch StoredFile.load(ScheduleTrash.self, from: trashURL) {
        case .missing:
            break
        case .loaded(let file):
            trash = file
            trash.trim(now: now())
            // A newer cmds' file is kept as it is.
            if file.version > ScheduleTrash.currentVersion { trashLocked = true }
        case .unreadable(let error, let movedTo):
            if case .failure = movedTo { trashLocked = true }
            scheduleLog.error("\(ScheduleTrash.fileName, privacy: .public) could not be read: \(String(describing: error), privacy: .public)")
        }
    }

    func saveTrash() {
        guard !trashLocked else { return }
        do {
            try ScheduleStore.save(trash, to: trashURL)
        } catch {
            scheduleLog.error("could not save deleted schedules: \(String(describing: error), privacy: .public)")
        }
    }

    @discardableResult
    func keepRemoved(_ schedule: Schedule, by origin: ScheduleOrigin) -> Date {
        let at = now()
        guard let json = try? JSONValue.from(schedule) else { return at }
        trash.add(DeletedSchedule(schedule: json, deletedAt: at, reason: .removed, removedBy: origin), now: at)
        saveTrash()
        return at
    }

    /// Schedules finished `Schedule.finishedKeep` or longer ago (#780) leave the list for Recently Deleted, where they
    /// can be restored for `ScheduleTrash.retention`. Never one with a run at work. True when any moved.
    @discardableResult
    func clearFinished(now: Date) -> Bool {
        // Only where they can be kept: never dropped when Recently Deleted cannot be written.
        guard !trashLocked else { return false }
        let busy = Set(active.map(\.record.scheduleID))
        let finished = schedules.filter { !busy.contains($0.id) && $0.finishedLongAgo(now: now) }
        guard !finished.isEmpty else { return false }
        let before = trash
        for schedule in finished {
            guard let json = try? JSONValue.from(schedule) else { continue }
            trash.add(DeletedSchedule(schedule: json, deletedAt: now, reason: .finished), now: now)
        }
        // Only those Recently Deleted kept (a full one may have no room): the others stay in the list.
        let kept = Set(trash.deleted.filter { $0.reason == .finished && $0.deletedAt == now }.compactMap(\.id))
        let ids = Set(finished.map(\.id)).intersection(kept)
        guard !ids.isEmpty else {
            trash = before
            return false
        }
        // Kept first: a schedule leaves the list only once Recently Deleted holds it on disk.
        do {
            try ScheduleStore.save(trash, to: trashURL)
        } catch {
            trash = before
            scheduleLog.error("could not keep finished schedules, left in the list: \(String(describing: error), privacy: .public)")
            return false
        }
        ids.forEach(dropKeptPrompt(of:))
        dropCleared(ids)
        scheduleLog.info("moved \(ids.count) finished schedules to Recently Deleted")
        return !ids.isEmpty
    }

    func keepDropped(_ dropped: [(json: JSONValue, problem: String)]) {
        for element in dropped {
            trash.add(DeletedSchedule(schedule: element.json, deletedAt: now(), reason: .dropped, problem: element.problem),
                      now: now())
        }
        scheduleLog.error("kept \(dropped.count) dropped schedules in \(ScheduleTrash.fileName, privacy: .public)")
        saveTrash()
    }

    func deletedList() -> DeletedScheduleList {
        trash.trim(now: now())
        return DeletedScheduleList(deleted: trash.deleted)
    }

    /// Puts the newest deleted schedule `id` back, under a new id if a schedule has taken it. Checked as an edit is: a
    /// time that has passed does not stop it, and a one-time schedule whose time passed comes back with no next run.
    /// `removedAt` (the window's Undo, #1056): only the entry that removal made, and only under its own id; one that
    /// is back already (restored another way) is not put back twice.
    @discardableResult
    func restore(id: String, removedAt: Date? = nil) throws -> Schedule {
        try requireWritable()
        let found: Int? = if let removedAt {
            trash.deleted.firstIndex { $0.id == id && $0.reason == .removed && $0.deletedAt == removedAt }
        } else {
            trash.index(of: id)
        }
        guard let index = found else { throw RPCError.notFound("no deleted schedule \(id)") }
        if removedAt != nil, schedules.contains(where: { $0.id == id }) {
            throw RPCError.invalidParams("schedule \(id) is back already")
        }
        let entry = trash.deleted[index]
        guard var schedule = entry.decoded else {
            throw RPCError.invalidParams("deleted schedule \(id) cannot be restored as it is (\(entry.problem ?? "it cannot be read")); "
                                         + "`cmds schedule deleted --json` shows what it was")
        }
        let problems = problems(schedule.draft, excluding: nil, full: false)
        guard problems.isEmpty else {
            throw RPCError.invalidParams("deleted schedule \(id) cannot be restored: " + problems.map(\.english).joined(separator: "; "))
        }
        let taken = Set(schedules.map(\.id))
        if taken.contains(schedule.id) {
            schedule.id = ScheduleIDs.make(prefix: ScheduleIDs.schedulePrefix, taken: taken)
        }
        schedule.nextFireAt = schedule.enabled ? nextFire(schedule, after: now()) : nil
        // Restored by someone: kept another `Schedule.finishedKeep` from now, not cleared again at once (#780).
        schedule.keptSince = now()
        appendRestored(schedule)
        trash.deleted.remove(at: index)
        scheduleLog.info("restored schedule \(id, privacy: .public) as \(schedule.id, privacy: .public)")
        saveTrash()
        save()
        emit(.schedules(id: schedule.id))
        checkDue()
        return self.schedule(id: schedule.id) ?? schedule
    }
}

extension ScheduleOrigin {
    /// For the log: `window`, `api` or `api p12`.
    var logDescription: String {
        switch self {
        case .app: return "window"
        case .api(let pane): return pane.map { "api \($0)" } ?? "api"
        }
    }
}
