import Foundation

/// What a Claude Code session is told after cmds resumed it: after cmds restarted (#440) or after an account switch
/// moved it to another account. A resumed Claude Code waits at its prompt, and the scheduled jobs it made in the
/// session (`CronCreate`, a `/loop`'s `ScheduleWakeup`) died with the old process, so without this note the work stops
/// until someone types. Nothing is said when there is nothing to say (an idle session without jobs after a restart).
public enum ResumeNote {
    public enum Reason: Equatable, Sendable {
        case restart
        case accountSwitch(from: String, to: String)
    }

    /// A job the session scheduled that is gone with its process.
    public struct Job: Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            /// `CronCreate`, recurring, session-only.
            case cron(String)
            /// A `/loop` waiting for its next `ScheduleWakeup`.
            case loop
            /// `CronCreate` with `recurring: false`, not fired yet (#980): its cron expression.
            case once(String)
            /// A Bash command run in the background (`run_in_background`) and not finished when the process ended
            /// (#980): its command, on one line and cut to `ClaudeBackgroundCommands.summaryLimit`.
            case background(String)
        }

        public var kind: Kind
        /// Its prompt, in full (the note shortens it to `maxPromptCharacters`).
        public var prompt: String
        /// A cron job's id in the session (`CronDelete` takes it).
        public var id: String?
        /// When it was due (#980): a one-time job's next run, a loop's wake-up, the end of a background wait when the
        /// command says it (`waitEnd`). nil: not known.
        public var dueAt: Date?
        /// cmds made a one-time schedule that types into the pane at `dueAt` in its place (set by the app).
        public var restored = false

        public init(kind: Kind, prompt: String, id: String? = nil, dueAt: Date? = nil) {
            self.kind = kind
            self.prompt = prompt
            self.id = id
            self.dueAt = dueAt
        }

        /// What cmds can do in its place at `dueAt` with a one-time schedule: a one-time job (its prompt) or a
        /// background wait whose end is known (a wake-up line). Loops are told only: the note itself starts a turn,
        /// and the loop schedules its next wake-up then.
        public func restorable(now: Date) -> Bool {
            guard let dueAt, dueAt > now else { return false }
            switch kind {
            case .once, .background: return true
            case .cron, .loop: return false
            }
        }

        /// The line the one-time schedule types: a one-time job's own prompt; for a wait, what it was for.
        public func wakeLine(timeZone: TimeZone = .current) -> String {
            switch kind {
            case .background(let command):
                return "cmds: it is the time your background wait `\(command.replacingOccurrences(of: "`", with: "'"))` was for "
                    + "(\(ResumeNote.clock(dueAt ?? Date(), now: dueAt ?? Date(), timeZone: timeZone))). The wait was stopped when cmds restarted, so cmds woke you "
                    + "instead. Carry on with what you planned for this time."
            default:
                return prompt
            }
        }
    }

    public static let maxPromptCharacters = 200
    public static let maxJobs = 5

    /// The note, one line; nil when there is nothing to say. `stopped`: background commands the switch's quit cut off
    /// (`ClaudeBackgroundCommands.summary`).
    public static func prompt(reason: Reason, cutOff: Bool, jobs: [Job], stopped: [String] = [], now: Date = Date(),
                              timeZone: TimeZone = .current) -> String? {
        var parts: [String] = []
        switch reason {
        case .restart:
            guard cutOff || !jobs.isEmpty else { return nil }
            parts.append(cutOff ? "cmds was restarted while you were working. Continue where you left off."
                                : "cmds was restarted, and this session was resumed.")
        case .accountSwitch(let from, let to):
            parts.append("cmds moved this session to the Claude account “\(to)” because “\(from)” hit its limit. Continue where you left off.")
            if !stopped.isEmpty {
                // A backtick in a command would end the code span early.
                let named = stopped.prefix(maxJobs)
                    .map { "`\(oneLine($0).replacingOccurrences(of: "`", with: "'"))`" }.joined(separator: "; ")
                parts.append("Background commands were still running when the switch quit Claude Code, so they may have been stopped (\(named)\(stopped.count > maxJobs ? "; …" : "")): check whether they still run (processes, ports) before starting them again, and what they finished.")
            }
        }
        let shown = jobs.prefix(maxJobs)
        let crons = shown.compactMap { job -> String? in
            guard case .cron(let schedule) = job.kind else { return nil }
            return "`\(schedule)`: “\(oneLine(job.prompt))”"
        }
        if !crons.isEmpty, case .accountSwitch = reason {
            // A switch may resume the session as Claude Code's copy of it, which may or may not carry the jobs
            // (#858): look first, so none is created twice.
            parts.append("Your scheduled jobs were in the session before the switch ("
                         + crons.joined(separator: "; ") + "). Run CronList first and create with CronCreate only the ones that are missing. "
                         + "Or move them to cmds schedules, which outlive restarts and type each prompt into this pane: "
                         + "`cmds schedule from-session --apply` (then CronDelete the ones it moved, if you created them again).")
        } else if !crons.isEmpty {
            parts.append("Your scheduled jobs ended with the old Claude Code process (they lived only in the session): create them again with CronCreate as before ("
                         + crons.joined(separator: "; ") + "), then check them with CronList. "
                         + "Or move them to cmds schedules, which outlive restarts and type each prompt into this pane: "
                         + "`cmds schedule from-session --apply` (then CronDelete the ones it moved, if you created them again).")
        }
        if let loop = shown.first(where: { $0.kind == .loop }) {
            let due = loop.dueAt.map { " (due \(clock($0, now: now, timeZone: timeZone)))" } ?? ""
            parts.append("Your /loop was waiting for its next wake-up\(due), which is gone: schedule it again with ScheduleWakeup as before.")
        }
        // One-time jobs and background commands (#980).
        var restored: [String] = [], passed: [String] = [], stoppedHere: [String] = []
        for job in shown {
            let what: String
            switch job.kind {
            case .once(let cron): what = "the one-time job `\(cron)` (“\(oneLine(job.prompt))”)"
            case .background(let command): what = "the background command `\(command.replacingOccurrences(of: "`", with: "'"))`"
            case .cron, .loop: continue
            }
            if job.restored, let due = job.dueAt {
                restored.append("\(what) at \(clock(due, now: now, timeZone: timeZone))")
            } else if let due = job.dueAt, due <= now {
                passed.append("\(what), due \(clock(due, now: now, timeZone: timeZone))")
            } else {
                stoppedHere.append(what)
            }
        }
        if !restored.isEmpty {
            parts.append("cmds will wake you in its own schedules, which outlive restarts and Mac sleep, in place of "
                         + restored.joined(separator: "; ") + ": do not start those again (if CronList still shows such a "
                         + "one-time job, delete it with CronDelete so it does not run twice).")
        }
        if !passed.isEmpty {
            parts.append("These were cut off and their time has passed: " + passed.joined(separator: "; ") + ". Do now what they were for.")
        }
        if !stoppedHere.isEmpty {
            parts.append("These ended with the old process: " + stoppedHere.joined(separator: "; ")
                         + ". Check what they finished and start again what is still needed. For a wait until a time, use "
                         + "`cmds schedule add --name NAME --at \"YYYY-MM-DD HH:MM\" --send TEXT --to agent` (it types TEXT into this pane "
                         + "then, across restarts and Mac sleep) rather than `sleep`, which stops while the Mac sleeps.")
        }
        return parts.joined(separator: " ")
    }

    /// "04:00", or "12/19 04:00" when not today (in `timeZone`).
    static func clock(_ date: Date, now: Date = Date(), timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.month, .day, .hour, .minute], from: date)
        let time = String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
        return calendar.isDate(date, inSameDayAs: now) ? time : "\(c.month ?? 0)/\(c.day ?? 0) \(time)"
    }

    static func oneLine(_ text: String) -> String {
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return flat.count > maxPromptCharacters ? String(flat.prefix(maxPromptCharacters)) + "…" : flat
    }

    // MARK: Jobs from the transcript

    /// Recurring session-only `CronCreate` jobs not cancelled (`CronDelete`) nor expired (7 days), and a `/loop` whose
    /// last `ScheduleWakeup` (within a day) did not stop it. Also (#980), for the process that just ended (started after
    /// cmds' last note and the last resume Claude Code recorded, `processStart`): one-time session-only `CronCreate`
    /// jobs not run (due after it ended), and Bash commands it ran in the background, within a day, that did not end
    /// by themselves, were not stopped with `TaskStop`, and were not killed before its quit (`finalQuit`).
    /// `lines`: the transcript's lines that mention them (`jobLines` picks them out of a large file).
    /// `endedAt`: about when the process was stopped (cmds quitting), so the `killed` notifications Claude Code wrote
    /// then are told from kills before it; nil: its last cluster of them, if nothing but notifications came after.
    public static func jobs(transcriptLines lines: [Substring], now: Date, timeZone: TimeZone = .current,
                            endedAt: Date? = nil) -> [Job] {
        var pending: [String: (schedule: String, prompt: String, recurring: Bool)] = [:]  // tool_use id → CronCreate
        var crons: [(id: String, schedule: String, prompt: String, at: Date)] = []
        var onces: [(id: String, schedule: String, prompt: String, due: Date?, at: Date)] = []
        var cancelled = Set<String>()
        var lastWakeup: (prompt: String, stop: Bool, at: Date, delay: TimeInterval?)?
        var bashPending: [String: String] = [:]  // tool_use id → command, run in the background
        var background: [(task: String, command: String, at: Date)] = []
        var ended = Set<String>()
        var notes: [(task: String, status: String, at: Date)] = []  // task notifications
        var noteTimes: [Date] = []  // cmds' own notes
        var lastSeen = Date.distantPast
        var lastActivity = Date.distantPast  // the agent's last tool call seen
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        for line in lines {
            guard let entry = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            let at = (entry["timestamp"] as? String).flatMap { iso.date(from: $0) } ?? now
            if at > lastSeen, at <= now { lastSeen = at }
            // Claude Code 2.1.35x keeps a task notification in a queue entry ({"type":"queue-operation","content":"…"}).
            if entry["type"] as? String == "queue-operation", let text = entry["content"] as? String {
                notes += taskNotifications(in: text).map { ($0.task, $0.status, at) }
            }
            // Only the conversation's own entries: Claude Code also keeps copies of requests ("api-request-blob", no
            // timestamp), which would count a background command twice (#980).
            guard ["user", "assistant"].contains(entry["type"] as? String ?? ""), entry["timestamp"] is String,
                  let message = entry["message"] as? [String: Any] else { continue }
            // A user turn as text: a task notification, or cmds' own note after a restart or a switch (what the process
            // before it left was dealt with then).
            let texts: [String] = (message["content"] as? String).map { [$0] }
                ?? (message["content"] as? [[String: Any]])?.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil } ?? []
            for text in texts where entry["type"] as? String == "user" {
                if notePrefixes.contains(where: { text.hasPrefix($0) }) { noteTimes.append(at) }
                notes += taskNotifications(in: text).map { ($0.task, $0.status, at) }
            }
            guard let items = message["content"] as? [[String: Any]] else { continue }
            for item in items {
                switch item["type"] as? String {
                case "tool_use":
                    if at <= now { lastActivity = max(lastActivity, at) }
                    let input = item["input"] as? [String: Any] ?? [:]
                    switch item["name"] as? String {
                    case "CronCreate":
                        guard let id = item["id"] as? String, let schedule = input["cron"] as? String else { break }
                        let durable = input["durable"] as? Bool == true
                        pending[id] = durable ? nil : (schedule, input["prompt"] as? String ?? "", input["recurring"] as? Bool ?? true)
                    case "CronDelete":
                        if let id = input["id"] as? String { cancelled.insert(id) }
                    case "ScheduleWakeup":
                        lastWakeup = (input["prompt"] as? String ?? "", input["stop"] as? Bool == true, at,
                                      (input["delaySeconds"] as? NSNumber)?.doubleValue)
                    case "Bash":
                        if input["run_in_background"] as? Bool == true, let id = item["id"] as? String,
                           let command = input["command"] as? String { bashPending[id] = command }
                    case "TaskStop", "KillShell", "KillBash":
                        for key in ["task_id", "shell_id", "id"] { if let id = input[key] as? String { ended.insert(id) } }
                    default:
                        break
                    }
                case "tool_result":
                    guard let use = item["tool_use_id"] as? String else { break }
                    let text = (item["content"] as? String)
                        ?? (item["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined(separator: " ") ?? ""
                    if let command = bashPending.removeValue(forKey: use) {
                        // "Command running in background with ID: bgrplktnt. Output is being written to: …"
                        if let range = text.range(of: #"running in background with ID: [A-Za-z0-9_-]+"#, options: .regularExpression) {
                            let task = String(text[range].split(separator: " ").last ?? "")
                            if !background.contains(where: { $0.task == task }) { background.append((task, command, at)) }
                        }
                        break
                    }
                    guard let created = pending.removeValue(forKey: use), text.contains("Session-only") else { break }
                    if !created.recurring {
                        // "Scheduled one-shot task 03a47474 (7 9 18 12 *). Next run: Dec 18 9:07am. Session-only …"
                        guard let range = text.range(of: #"task ([0-9a-f]{4,})"#, options: .regularExpression) else { break }
                        let result = entry["toolUseResult"] as? [String: Any]
                        let due = (result?["nextFireAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
                            ?? oneTimeDate(created.schedule, after: at, timeZone: timeZone)
                        onces.append((String(text[range].dropFirst(5)), created.schedule, created.prompt, due, at))
                        break
                    }
                    // "Scheduled recurring job 89b1ef41 (…). … Session-only (not written to disk, …)"
                    guard let range = text.range(of: #"job ([0-9a-f]{4,})"#, options: .regularExpression) else { break }
                    let id = String(text[range].dropFirst(4))
                    crons.append((id, created.schedule, created.prompt, at))
                default:
                    break
                }
            }
        }
        let week: TimeInterval = 7 * 86400
        // The same schedule and prompt once: a job made again after an earlier restart (the old one died without a
        // CronDelete) must not come back twice.
        var seen = Set<String>()
        var result = crons.filter { !cancelled.contains($0.id) && now.timeIntervalSince($0.at) < week }
            .reversed().filter { seen.insert($0.schedule + "\u{1}" + $0.prompt).inserted }.reversed()
            .map { Job(kind: .cron($0.schedule), prompt: $0.prompt, id: $0.id) }
        if let wake = lastWakeup, !wake.stop, now.timeIntervalSince(wake.at) < 86400 {
            result.append(Job(kind: .loop, prompt: wake.prompt, dueAt: wake.delay.map { wake.at.addingTimeInterval($0) }))
        }
        // The process that just ended: it quit at the last `killed` cluster Claude Code writes when it quits (else at the
        // transcript's last entry), and started after the last note cmds typed and the last `stopped` notification
        // (written when an earlier process was resumed). Notifications after the quit belong to the resume now.
        let kills = notes.filter { $0.status == "killed" }.map(\.at)
        let finalQuit: Date?
        if let endedAt {
            finalQuit = kills.filter { $0 >= endedAt.addingTimeInterval(-quitCluster) }.max()
        } else {
            // Without the quit time: the last cluster, unless the session did more after it.
            finalQuit = kills.max().flatMap { $0 >= lastActivity.addingTimeInterval(-quitCluster) ? $0 : nil }
        }
        let quitAt = finalQuit ?? endedAt ?? lastSeen
        let processStart = (noteTimes + notes.filter { $0.status == "stopped" }.map(\.at)).filter { $0 < quitAt }.max()
            ?? .distantPast
        for note in notes {
            switch note.status {
            case "killed":
                // Killed at the quit: died with the process. Killed earlier (by the person, or with a subagent): ended.
                if let finalQuit, note.at >= finalQuit.addingTimeInterval(-quitCluster) { continue }
                ended.insert(note.task)
            case "stopped":
                // Resumed after an earlier quit: Claude Code told the agent then. One written by the resume now is
                // after the quit and is about the process that just ended.
                if note.at < quitAt { ended.insert(note.task) }
            default:
                ended.insert(note.task)
            }
        }
        // Not run: one that came due while the old process lived ran then and deleted itself; one due after it ended
        // is restored (still ahead) or told (passed while cmds was not running).
        for once in onces where !cancelled.contains(once.id) && once.at > processStart {
            guard let due = once.due, due > quitAt else { continue }
            result.append(Job(kind: .once(once.schedule), prompt: once.prompt, id: once.id, dueAt: due))
        }
        for job in background where !ended.contains(job.task) && job.at > processStart && now.timeIntervalSince(job.at) < 86400 {
            result.append(Job(kind: .background(ClaudeBackgroundCommands.flatten(job.command)), prompt: job.command, id: job.task,
                              dueAt: waitEnd(job.command, startedAt: job.at, timeZone: timeZone)))
        }
        return result
    }

    /// How the notes cmds types into a resumed session begin (`prompt`).
    static let notePrefixes = ["cmds was restarted", "cmds moved this session"]

    /// Claude Code writes `killed` notifications for every running task within moments when it quits.
    static let quitCluster: TimeInterval = 15

    /// The task notifications in `text`: task id and status (`completed`, `failed`; `killed` when the task was stopped,
    /// also by Claude Code quitting; `stopped` when a resumed session reports a task its previous process left).
    static func taskNotifications(in text: String) -> [(task: String, status: String)] {
        guard text.contains("<task-notification>") else { return [] }
        return text.components(separatedBy: "<task-notification>").dropFirst().compactMap { block in
            guard let id = tag("task-id", in: block) else { return nil }
            return (id, tag("status", in: block) ?? "")
        }
    }

    private static func tag(_ name: String, in text: String) -> String? {
        guard let open = text.range(of: "<\(name)>"),
              let close = text.range(of: "</\(name)>", range: open.upperBound..<text.endIndex) else { return nil }
        return String(text[open.upperBound..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// When a background command that only waits ends (#980), for commands without a loop (`while`, `until`, `for`)
    /// and with one `sleep`: `sleep N` (seconds, or with s/m/h) gives `startedAt` + N, when N is a minute or more; a
    /// `sleep` whose target is one literal "YYYY-MM-DD HH:MM[:SS]" given to `date -j -f` gives that time, in the zone
    /// of a literal `TZ=Area/City`, else `timeZone` (nil with `-u`, another `TZ=`, or a stamp with Z or an offset).
    /// Anything else (polling loops, waits for a condition) is nil: cmds cannot tell when it would have ended.
    public static func waitEnd(_ command: String, startedAt: Date, timeZone: TimeZone = .current) -> Date? {
        let sleeps = command.ranges(of: #"(^|[\s;&|(])sleep\s"#)
        guard sleeps.count == 1, command.ranges(of: #"(^|[\s;&|(])(while|until|for)\s"#).isEmpty else { return nil }
        if let match = command.firstMatch(of: #"(^|[\s;&|(])sleep\s+(\d+)([smh]?)(\s|$|;|&|\))"#),
           let value = Double(match[2]) {
            let seconds = value * (match[3] == "m" ? 60 : match[3] == "h" ? 3600 : 1)
            return seconds >= 60 ? startedAt.addingTimeInterval(seconds) : nil
        }
        let stamps = command.allMatches(of: #"date\s+-j\s+-f\s+('[^']*'|"[^"]*")\s+["']?(\d{4})-(\d{2})-(\d{2})[ T](\d{2}):(\d{2})(:(\d{2}))?["'\s]"#)
        guard stamps.count == 1, command.allMatches(of: #"\d{4}-\d{2}-\d{2}[ T]\d{2}:\d{2}"#).count == 1,
              command.ranges(of: #"date\s+(-[a-z]+\s+)*-u\b"#).isEmpty else { return nil }
        let zones = command.allMatches(of: #"TZ=(\S+)"#)
        guard zones.allSatisfy({ $0[1].range(of: #"^[A-Za-z_]+/[A-Za-z_]+$"#, options: .regularExpression) != nil }) else { return nil }
        let zone = zones.first.flatMap { TimeZone(identifier: $0[1]) } ?? timeZone
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let s = Array(stamps[0].dropFirst(1))  // without the format
        let parts = DateComponents(year: Int(s[1]), month: Int(s[2]), day: Int(s[3]), hour: Int(s[4]), minute: Int(s[5]),
                                   second: Int(s[7]) ?? 0)
        return calendar.date(from: parts)
    }

    /// A one-time cron expression "M H D Mo *" (plain numbers) as the first such time after `after`; nil otherwise.
    static func oneTimeDate(_ cron: String, after: Date, timeZone: TimeZone) -> Date? {
        let f = cron.split(separator: " ")
        guard f.count == 5, f[4] == "*", let minute = Int(f[0]), let hour = Int(f[1]), let day = Int(f[2]),
              let month = Int(f[3]) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.nextDate(after: after, matching: DateComponents(month: month, day: day, hour: hour, minute: minute),
                                 matchingPolicy: .strict)
    }

    /// The lines of the transcript at `path` that mention scheduled jobs, read in chunks (transcripts reach 100 MB).
    public static func jobLines(path: String) -> [Substring] {
        guard let handle = FileHandle(forReadingAtPath: path) else { return [] }
        defer { try? handle.close() }
        let needles = ["CronCreate", "CronDelete", "ScheduleWakeup", "Scheduled recurring job", "Scheduled one-shot task",
                       "run_in_background", "running in background with ID", "<task-notification>", "TaskStop", "KillShell",
                       "KillBash"] + notePrefixes
        let needleData = needles.map { Data($0.utf8) }
        var lines: [Substring] = []
        var carry = Data()
        while true {
            let chunk = handle.readData(ofLength: 4 * 1024 * 1024)
            if chunk.isEmpty { break }
            var data = carry + chunk
            guard let lastNewline = data.lastIndex(of: 0x0A) else { carry = data; continue }
            carry = data.subdata(in: data.index(after: lastNewline)..<data.endIndex)
            data = data.subdata(in: data.startIndex..<data.index(after: lastNewline))
            guard needleData.contains(where: { data.range(of: $0) != nil }) else { continue }
            for line in data.split(separator: 0x0A) where needleData.contains(where: { line.range(of: $0) != nil }) {
                lines.append(Substring(String(decoding: line, as: UTF8.self)))
            }
        }
        return lines
    }
}

private extension String {
    /// Capture groups of each match of `pattern` ("" for a group that did not take part).
    func allMatches(of pattern: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let text = self as NSString
        return regex.matches(in: self, range: NSRange(location: 0, length: text.length)).map { match in
            (0..<match.numberOfRanges).map { i in
                let range = match.range(at: i)
                return range.location == NSNotFound ? "" : text.substring(with: range)
            }
        }
    }

    func firstMatch(of pattern: String) -> [String]? { allMatches(of: pattern).first }

    func ranges(of pattern: String) -> [[String]] { allMatches(of: pattern) }
}
