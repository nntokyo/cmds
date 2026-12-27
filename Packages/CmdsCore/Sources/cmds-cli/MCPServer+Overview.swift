import CmdsCore
import Foundation

// What MCP list_workspaces, list_schedules, move_workspace and rename_workspace say (#1384): pure functions over the
// app's answers. Titles, folders, branches, accounts, hosts and names are chosen elsewhere: always on one line and quoted
// when they are not one plain word (`word`, `quoted`), after what cmds itself knows, so none can pass for another field.
extension MCPServer {
    // MARK: list_workspaces

    /// A heading per group, then one line per workspace: id, state, terminal panes, then after `|` title, folder and branch:
    ///
    ///     collapsed {Shop}
    ///     w1 (yours) working p1 claude/work !, p2|API ~/src/api main
    ///
    /// `{}` heads workspaces without a group that follow a group. The state is the workspace's (`agent.overview`); `!`
    /// marks a pane whose ring is lit. `tags` adds the panes' tags, off by default to keep the list short.
    static func workspacesText(_ workspaces: [WorkspaceInfo], overview: AgentOverviewInfo?, own: String?, tags: Bool = false) -> String {
        guard !workspaces.isEmpty else { return "No workspaces." }
        let states = Dictionary((overview?.workspaces ?? []).map { ($0.id, $0.state) }, uniquingKeysWith: { first, _ in first })
        var lines: [String] = []
        var heading: String?
        for workspace in workspaces {
            if workspace.group != heading {
                heading = workspace.group
                lines.append((workspace.groupCollapsed == true ? "collapsed " : "") + "{\(line(workspace.group ?? "", 60))}")
            }
            var parts = [workspace.id]
            if workspace.id == own { parts.append("(yours)") }
            if workspace.selected { parts.append("(shown)") }
            if let state = states[workspace.id] { parts.append(AgentOverviewInfo.stateWords(state)) }
            let terminals = workspace.panes.filter { $0.kind == .terminal }
            if !terminals.isEmpty { parts.append(terminals.map { paneText($0, tag: tags) }.joined(separator: ", ")) }
            var outside = [word(workspace.title, 80)]
            if let folder = workspace.workingDirectory {
                outside.append(word(workspace.remoteHost.map { "\($0):\(folder)" } ?? Format.abbreviate(folder)))
            }
            if let branch = workspace.gitBranch { outside.append(word(branch)) }
            lines.append(parts.joined(separator: " ") + "|" + outside.joined(separator: " "))
        }
        return lines.joined(separator: "\n")
    }

    /// `p1 claude/work !`, `p7 ssh box`; `p1 claude/work t1a2b3c4d !` with its tag.
    private static func paneText(_ pane: PaneInfo, tag: Bool) -> String {
        var text = pane.id
        if let host = pane.remote?.host { text += " ssh \(word(host))" }
        if let agent = pane.agent?.agent {
            text += " \(agent == .other ? "agent" : agent.rawValue)"
            if let model = pane.localModel { text += "/local:\(word(model))" } else if let account = pane.account { text += "/\(word(account))" }
        }
        if tag, let tag = pane.tag { text += " \(tag)" }
        if pane.attention { text += " !" }
        return text
    }

    private static func line(_ text: String, _ limit: Int = 1000) -> String { AgentOverviewInfo.oneLine(text, limit) }

    /// `"text"` on one line; a quote in it becomes `'`, so the text cannot end early.
    private static func quoted(_ text: String, _ limit: Int = 1000) -> String {
        "\"" + line(text, limit).replacingOccurrences(of: "\"", with: "'") + "\""
    }

    /// Bare when it is one plain word (a path, branch, host or account mostly is), else `quoted`.
    private static func word(_ text: String, _ limit: Int = 1000) -> String {
        let plain = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-~@:/+#=%"))
        return !text.isEmpty && text.count <= limit && text.unicodeScalars.allSatisfy(plain.contains) ? text : quoted(text, limit)
    }

    /// The groups' names in sidebar order.
    static func groupNames(_ workspaces: [WorkspaceInfo]) -> [String] {
        workspaces.compactMap(\.group).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    static func unknownGroup(_ name: String, known: [String]) -> ToolError {
        ToolError(message: "no group named \(word(name, 60)); "
            + (known.isEmpty ? "there are no groups" : "groups: " + known.map { word($0, 60) }.joined(separator: ", ")))
    }

    // MARK: list_schedules

    /// The schedules of a pane, of a group, or (both given) of both.
    struct ScheduleFilter {
        var pane: PaneInfo?
        var group: String?
        let workspaces: [WorkspaceInfo]

        /// `pane` is an id or a tag. Throws what exists when there is no such pane or group; a group only a schedule
        /// names (it will make it) exists too.
        init(pane: String?, group: String?, workspaces: [WorkspaceInfo], schedules: [ScheduleListEntry]) throws {
            self.workspaces = workspaces
            if let group {
                let started = schedules.compactMap { Self.startedGroup($0.schedule.action) }
                let known = started.reduce(into: MCPServer.groupNames(workspaces)) { if !$0.contains($1) { $0.append($1) } }
                guard known.contains(group) else { throw MCPServer.unknownGroup(group, known: known) }
                self.group = group
            }
            if let pane {
                let terminals = workspaces.flatMap(\.panes).filter { $0.kind == .terminal }
                guard let found = terminals.first(where: { $0.id == pane }) ?? terminals.first(where: { $0.tag == pane }) else {
                    throw ToolError(message: "no terminal pane \(MCPServer.line(pane, 60)); terminal panes: "
                        + terminals.map(\.id).joined(separator: ", "))
                }
                self.pane = found
            }
        }

        /// ` for pane p1 in the group Shop`.
        var words: String {
            (pane.map { " for pane \($0.id)" } ?? "") + (group.map { " in the group \(MCPServer.word($0, 60))" } ?? "")
        }

        func matches(_ entry: ScheduleListEntry) -> Bool {
            if let pane, !targets(entry, pane) { return false }
            guard let group else { return true }
            if Self.startedGroup(entry.schedule.action) == group { return true }
            let members = workspaces.filter { $0.group == group }
            // By title also when that workspace has no terminal to type into now.
            if case .sendText(let send) = entry.schedule.action, case .workspace(let title) = send.target,
               members.contains(where: { ScheduleTarget.sameTitle($0.title, title) }) { return true }
            return members.flatMap(\.panes).contains { targets(entry, $0) }
        }

        private func targets(_ entry: ScheduleListEntry, _ pane: PaneInfo) -> Bool {
            guard pane.kind == .terminal else { return false }
            switch entry.schedule.action {
            case .startWorkspace: return false
            case .continueSession(let action):
                // The pane it was made for, and the one that runs the session now.
                if let tag = action.paneTag, tag == pane.tag { return true }
                return !action.ownPaneOnly && pane.agent?.sessionID == action.sessionID
            case .sendText(let action):
                // Also one of several a title may mean: such a schedule does not run, which matters for each of them.
                if entry.targetPane == pane.id { return true }
                guard pane.remote == nil else { return false }
                switch action.target {
                case .tag(let tag): return tag == pane.tag
                case .pane(let id): return id == pane.id
                case .workspace(let title):
                    return workspaces.contains { workspace in
                        ScheduleTarget.sameTitle(workspace.title, title) && workspace.panes.contains { $0.id == pane.id }
                    }
                }
            }
        }

        private static func startedGroup(_ action: ScheduleAction) -> String? {
            if case .startWorkspace(let start) = action { return start.group }
            return nil
        }
    }

    /// The schedules that are on or running now (`all`: every one), one line each, then how many off ones were left out
    /// (with those that need a look), and how many the filter left out that are on and have a problem: one whose pane is
    /// gone belongs to no pane or group.
    static func schedulesText(_ list: ScheduleList, all: Bool, filter: ScheduleFilter? = nil, now: Date = Date(),
                              timeZone: TimeZone = .current) -> String {
        var lines = list.readOnly ? ["read only: the schedule files were written by a newer cmds or could not be read"] : []
        guard !list.schedules.isEmpty else {
            return (lines + ["No schedules. To suggest one, use propose_schedule."]).joined(separator: "\n")
        }
        let matching = list.schedules.filter { filter?.matches($0) ?? true }
        let shown = matching.filter { all || $0.schedule.enabled || $0.activeRun != nil }
        lines += shown.map { scheduleLine($0, now: now, timeZone: timeZone) }
        let words = filter?.words ?? ""
        let off = matching.count - shown.count
        if off > 0 {
            let hidden = matching.filter { !$0.schedule.enabled && $0.activeRun == nil }
            let problems = hidden.filter { $0.problem != nil }.count
            let notes = (problems > 0 ? ["\(problems) with a problem"] : [])
                + [ScheduleRunState.failed, .skipped, .missed].compactMap { state in
                    let count = hidden.filter { $0.problem == nil && $0.lastRun?.state == state }.count
                    return count > 0 ? "\(count) \(state.rawValue)" : nil
                }
            lines.append((shown.isEmpty ? "No schedules are on\(words). \(off)" : "\(off) more") + (off == 1 ? " is off" : " are off")
                + (notes.isEmpty ? "" : " (\(notes.joined(separator: ", ")))") + "; all: true lists \(off == 1 ? "it" : "them").")
        } else if matching.isEmpty {
            lines.append("No schedules\(words).")
        }
        if let filter {
            let missed = list.schedules.filter { $0.schedule.enabled && $0.problem != nil && !filter.matches($0) }.count
            if missed > 0 {
                lines.append("\(missed) more that " + (missed == 1 ? "is on has a problem" : "are on have a problem")
                    + "; call without group and pane to see \(missed == 1 ? "it" : "them").")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// As `Format.schedules`' line, without the padding, "on", and the next time of a single run (it is the trigger's):
    /// first what cmds knows, then the name and the action.
    ///
    ///     s1a2b3c4d weekdays 09:00  next 2026-12-28 09:00  last succeeded 2 h ago  "Tests" → send to the agent in pane t1a2b3c4d: "go on"
    private static func scheduleLine(_ entry: ScheduleListEntry, now: Date, timeZone: TimeZone) -> String {
        var schedule = entry.schedule
        if case .limitReset(let account, let delay, let repeats) = schedule.trigger {
            schedule.trigger = .limitReset(account: word(account), delay: delay, repeats: repeats)
        }
        var parts = ["\(schedule.id)\(schedule.enabled ? "" : " (off)") \(Format.scheduleWhen(schedule, timeZone: timeZone))"]
        if let run = entry.activeRun {
            parts.append("[running: \(run.state.rawValue) \(run.id)]")
        } else if let next = entry.nextFireAt, schedule.enabled, schedule.trigger != .once(at: next) {
            parts.append("next \(Format.scheduleTime(next, timeZone: timeZone))")
        }
        if let last = entry.lastRun { parts.append("last \(last.state.rawValue) \(AgentResume.relative(last.lastActivityAt, now: now))") }
        if let problem = entry.problem { parts.append("! \(quoted(problem))") }
        parts.append("\(quoted(schedule.name, 24)) → \(actionText(schedule.action))")
        return parts.joined(separator: "  ")
    }

    /// `Format.scheduleAction` with the target before the text, and every free text quoted.
    private static func actionText(_ action: ScheduleAction) -> String {
        switch action {
        case .startWorkspace(let start):
            return "start \(word(Format.abbreviate(start.cwd)))" + (start.account.map { " (\(word($0)))" } ?? "")
                + (start.command.map { ": \(quoted($0, 80))" + (start.prompt != nil ? " + prompt" : "") } ?? "")
        case .continueSession(let session):
            return "continue \(session.agent == .codex ? "Codex " : "")session \(word(String(session.sessionID.prefix(8))))"
                + (session.account.map { " (\(word($0)))" } ?? "") + ": \(quoted(session.prompt, 24))"
        case .sendText(let send):
            let target: String
            switch send.target {
            case .tag(let pane), .pane(let pane): target = "pane \(word(pane))"
            case .workspace(let title): target = "workspace \(quoted(title, 80))"
            }
            return "send to the \(send.to.rawValue) in \(target): \(quoted(send.text, 24))"
        }
    }

    // MARK: rename_workspace

    /// The first schedule that is on (or running) and types into the workspace with this title, compared as its run does.
    static func scheduleNaming(_ title: String, in list: ScheduleList) -> ScheduleListEntry? {
        list.schedules.first { entry in
            guard entry.schedule.enabled || entry.activeRun != nil, case .sendText(let send) = entry.schedule.action,
                  case .workspace(let target) = send.target else { return false }
            return ScheduleTarget.sameTitle(target, title)
        }
    }

    /// The title the app gives a workspace without a name of its own (`Workspace.title` in the app).
    static func automaticTitle(_ workspace: WorkspaceInfo) -> String {
        guard let folder = workspace.workingDirectory else { return "Workspace" }
        return folder == NSHomeDirectory() ? "~" : (folder as NSString).lastPathComponent
    }

    /// Why renaming `old` to `new` would make a schedule miss its pane or find another one.
    /// Also when two workspaces have the old title: the schedule, skipped until then, would start to type into the other.
    static func renameProblem(from old: String, to new: String, schedules: ScheduleList) -> String? {
        if ScheduleTarget.sameTitle(old, new) { return nil }
        for title in [old, new] {
            guard let entry = scheduleNaming(title, in: schedules), case .sendText(let send) = entry.schedule.action,
                  case .workspace(let target) = send.target else { continue }
            return "not renamed: schedule \(entry.schedule.id) types into the workspace titled \(quoted(target, 80)); "
                + "the user can rename it in cmds or change the schedule"
        }
        return nil
    }

    // MARK: move_workspace

    /// Why `id` must not go to `index`: it would join a collapsed group. Its row would disappear, and in the tiled view
    /// the app would then select another workspace. Moving by one step never joins a group (`WorkspaceGrouping.step`).
    static func moveProblem(_ id: String, to index: Int, in list: [WorkspaceInfo]) -> String? {
        let groupOf = Dictionary(list.compactMap { workspace in workspace.group.map { (workspace.id, $0) } }) { first, _ in first }
        guard let joined = WorkspaceGrouping.move(id, to: index, order: list.map(\.id), groupOf: groupOf).groupOf[id],
              joined != groupOf[id], list.contains(where: { $0.group == joined && $0.groupCollapsed == true }) else { return nil }
        return "position \(index + 1) is inside the collapsed group \(word(joined, 60)), which would hide \(id): choose another position"
    }

    /// Where `id` is in `after` (the app's answer), and what became of its group.
    static func movedText(_ id: String, before: WorkspaceInfo, after: [WorkspaceInfo]) -> String {
        guard let index = after.firstIndex(where: { $0.id == id }) else { return "Moved \(id)." }
        let old = before.group.map { word($0, 60) }
        var text = "\(id) is now \(index + 1) of \(after.count)"
        if let group = after[index].group {
            text += ", in the group \(word(group, 60))"
            if let old, before.group != group { text += " (it was in \(old))" }
        } else if let old {
            text += ", no longer in the group \(old)"
        }
        return text + "."
    }
}
