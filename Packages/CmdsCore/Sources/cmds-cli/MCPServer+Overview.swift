import CmdsCore
import Foundation

// What MCP list_workspaces, list_schedules, move_workspace and rename_workspace say (#1384): pure functions over the
// app's answers. Titles, folders and accounts come from other panes: always on one line, so none can fake another line.
extension MCPServer {
    // MARK: list_workspaces

    /// A heading per group, then one line per workspace with its terminal panes:
    ///
    ///     {Shop} collapsed
    ///     w1 API ~/src/api main working p1 claude/work t1a2b3c4d, p2 (yours)
    ///
    /// `{}` heads workspaces without a group that follow a group. The state is the workspace's (`agent.overview`); `!`
    /// marks the panes whose ring is lit where there are several to choose from.
    static func workspacesText(_ workspaces: [WorkspaceInfo], overview: AgentOverviewInfo?, own: String?) -> String {
        guard !workspaces.isEmpty else { return "No workspaces." }
        let states = Dictionary((overview?.workspaces ?? []).map { ($0.id, $0.state) }, uniquingKeysWith: { first, _ in first })
        var lines: [String] = []
        var heading: String?
        for workspace in workspaces {
            if workspace.group != heading {
                heading = workspace.group
                lines.append("{\(line(workspace.group ?? "", 60))}" + (workspace.groupCollapsed == true ? " collapsed" : ""))
            }
            var text = "\(workspace.id) \(line(workspace.title, 80))"
            if let host = workspace.remoteHost { text += " ssh \(line(host))" }
            if let folder = workspace.workingDirectory { text += " \(line(workspace.remoteHost == nil ? Format.abbreviate(folder) : folder))" }
            if let branch = workspace.gitBranch { text += " \(line(branch))" }
            let terminals = workspace.panes.filter { $0.kind == .terminal }
            let details = [states[workspace.id].map(AgentOverviewInfo.stateWords),
                           terminals.isEmpty ? nil : terminals.map {
                               paneText($0, workspaceHost: workspace.remoteHost, marksAttention: terminals.count > 1)
                           }.joined(separator: ", ")].compactMap { $0 }
            if !details.isEmpty { text += " " + details.joined(separator: " ") }
            if workspace.selected { text += " (shown)" }
            if workspace.id == own { text += " (yours)" }
            lines.append(text)
        }
        return lines.joined(separator: "\n")
    }

    /// `p1 claude/work t1a2b3c4d`; a pane without an agent: its id (and its SSH host when the workspace's line lacks it).
    private static func paneText(_ pane: PaneInfo, workspaceHost: String?, marksAttention: Bool) -> String {
        var text = pane.id
        if let host = pane.remote?.host, host != workspaceHost { text += " ssh \(line(host))" }
        if let agent = pane.agent?.agent {
            text += " \(agent == .other ? "agent" : agent.rawValue)"
            if let model = pane.localModel { text += "/local:\(line(model))" } else if let account = pane.account { text += "/\(line(account))" }
            if let tag = pane.tag { text += " \(tag)" }
        }
        if marksAttention, pane.attention { text += " !" }
        return text
    }

    private static func line(_ text: String, _ limit: Int = 1000) -> String { AgentOverviewInfo.oneLine(text, limit) }

    /// The groups' names in sidebar order.
    static func groupNames(_ workspaces: [WorkspaceInfo]) -> [String] {
        workspaces.compactMap(\.group).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    static func unknownGroup(_ name: String, known: [String]) -> ToolError {
        ToolError(message: "no group named \(line(name, 60)); "
            + (known.isEmpty ? "there are no groups" : "groups: " + known.map { line($0, 60) }.joined(separator: ", ")))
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
            (pane.map { " for pane \($0.id)" } ?? "") + (group.map { " in the group \(MCPServer.line($0, 60))" } ?? "")
        }

        func matches(_ entry: ScheduleListEntry) -> Bool {
            if let pane, !targets(entry, pane) { return false }
            guard let group else { return true }
            if Self.startedGroup(entry.schedule.action) == group { return true }
            let members = workspaces.filter { $0.group == group }
            // By title also when the title names no single pane now: the schedule is still about that workspace.
            if case .sendText(let send) = entry.schedule.action, case .workspace(let title) = send.target,
               members.contains(where: { Self.normalized($0.title) == Self.normalized(title) }) { return true }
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
                if let target = entry.targetPane { return target == pane.id }
                let candidates = workspaces.flatMap { workspace in
                    workspace.panes.map {
                        ScheduleTarget.Candidate(paneID: $0.id, workspaceID: workspace.id, workspaceTitle: workspace.title, tag: $0.tag,
                                                 isLocalTerminal: $0.kind == .terminal && $0.remote == nil)
                    }
                }
                return ScheduleTarget.resolve(action.target, in: candidates) == .pane(pane.id)
            }
        }

        private static func startedGroup(_ action: ScheduleAction) -> String? {
            if case .startWorkspace(let start) = action { return start.group }
            return nil
        }

        /// As `ScheduleTarget` compares titles.
        private static func normalized(_ title: String) -> String { title.trimmingCharacters(in: .whitespaces).lowercased() }
    }

    /// The schedules that are on or running now (`all`: every one), one line each, then how many off ones were left out.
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
            let problems = matching.filter { !$0.schedule.enabled && $0.activeRun == nil && $0.problem != nil }.count
            lines.append((shown.isEmpty ? "No schedules are on\(words). \(off)" : "\(off) more") + (off == 1 ? " is off" : " are off")
                + (problems > 0 ? " (\(problems) with a problem)" : "") + "; all: true lists \(off == 1 ? "it" : "them").")
        } else if matching.isEmpty {
            lines.append("No schedules\(words).")
        }
        return lines.joined(separator: "\n")
    }

    /// `Format.schedules`' line without the padding, "on", and the next time of a single run (it is the trigger's).
    private static func scheduleLine(_ entry: ScheduleListEntry, now: Date, timeZone: TimeZone) -> String {
        let schedule = entry.schedule
        var text = "\(schedule.id) \(line(schedule.name, 24))\(schedule.enabled ? "" : " (off)")  "
            + "\(Format.scheduleWhen(schedule, timeZone: timeZone)) → \(Format.scheduleAction(schedule.action))"
        if let run = entry.activeRun {
            text += "  [running: \(run.state.rawValue) \(run.id)]"
        } else if let next = entry.nextFireAt, schedule.enabled, schedule.trigger != .once(at: next) {
            text += "  next \(Format.scheduleTime(next, timeZone: timeZone))"
        }
        if let last = entry.lastRun { text += "  last \(last.state.rawValue) \(AgentResume.relative(last.lastActivityAt, now: now))" }
        if let problem = entry.problem { text += "  ! \(problem)" }
        return line(text, .max)
    }

    // MARK: move_workspace

    /// Where `id` is in `after` (the app's answer), and what became of its group.
    static func movedText(_ id: String, before: WorkspaceInfo, after: [WorkspaceInfo]) -> String {
        guard let index = after.firstIndex(where: { $0.id == id }) else { return "Moved \(id)." }
        let old = before.group.map { line($0, 60) }
        var text = "\(id) is now \(index + 1) of \(after.count)"
        if let group = after[index].group {
            text += ", in the group \(line(group, 60))"
            if let old, before.group != group { text += " (it was in \(old))" }
        } else if let old {
            text += ", no longer in the group \(old)"
        }
        return text + "."
    }
}
