import Foundation

/// `agent.overview` (#551): what the agents in every workspace are doing, as the menu bar and the assistant see it.
/// No screen text: the state, the agent, its topic and the sidebar's text only.
public struct AgentOverviewInfo: Codable, Equatable, Sendable {
    public struct Workspace: Codable, Equatable, Sendable {
        public var id: String
        public var title: String
        /// needsUser, failed, working, done, notice, idle or stopped (`MenuBarSummary.State`).
        public var state: String
        /// "Claude Code", "Codex", … of the workspace's main agent.
        public var agent: String?
        /// What the agent works on (its session's title), when known.
        public var topic: String?
        /// The sidebar's text (the last notification or status).
        public var notification: String?
        /// When it started to wait for the user (epoch seconds).
        public var waitingSince: Double?
        public var group: String?
        /// The panes running an agent.
        public var panes: [String]

        public init(id: String, title: String, state: String, agent: String? = nil, topic: String? = nil,
                    notification: String? = nil, waitingSince: Double? = nil, group: String? = nil, panes: [String] = []) {
            self.id = id
            self.title = title
            self.state = state
            self.agent = agent
            self.topic = topic
            self.notification = notification
            self.waitingSince = waitingSince
            self.group = group
            self.panes = panes
        }
    }

    /// Workspaces where an agent ran, those that need the user first (menu bar order).
    public var workspaces: [Workspace]

    public init(workspaces: [Workspace]) { self.workspaces = workspaces }

    public static func stateName(_ state: MenuBarSummary.State) -> String {
        switch state {
        case .needsUser: return "needsUser"
        case .working: return "working"
        case .done: return "done"
        case .idle: return "idle"
        case .stopped: return "stopped"
        case .failed: return "failed"
        case .notice: return "notice"
        }
    }

    /// One line per workspace, for agents (`list_agents`): `w2 API {Backend}  needs you (4 min)  Claude Code — fix login  · "Allow edit?"`.
    /// `own`: the asking agent's workspace, marked "(yours)".
    public func text(own: String?, now: Date = Date()) -> String {
        guard !workspaces.isEmpty else { return "No agents in cmds." }
        return workspaces.map { workspace in
            var line = "\(workspace.id) \(Self.oneLine(workspace.title, 80))"
            if let group = workspace.group { line += " {\(Self.oneLine(group, 60))}" }
            if workspace.id == own { line += " (yours)" }
            var state = Self.stateWords(workspace.state)
            if workspace.state == "needsUser", let since = workspace.waitingSince {
                let minutes = max(0, Int(now.timeIntervalSince1970 - since) / 60)
                state += minutes < 1 ? " (just now)" : " (\(minutes) min)"
            }
            line += "  \(state)"
            if let agent = workspace.agent { line += "  \(agent)" }
            if let topic = workspace.topic { line += " — \(Self.oneLine(topic, 120))" }
            if let note = workspace.notification { line += "  · \"\(Self.oneLine(note, 200))\"" }
            if !workspace.panes.isEmpty { line += "  [panes \(workspace.panes.joined(separator: ", "))]" }
            return line
        }.joined(separator: "\n")
    }

    public static func stateWords(_ state: String) -> String {
        switch state {
        case "needsUser": return "needs the user"
        case "working": return "working"
        case "done": return "done"
        case "idle": return "idle"
        case "stopped": return "stopped"
        case "failed": return "failed"
        case "notice": return "has a notice"
        default: return state
        }
    }

    /// Text from the app on one line, cut at `limit` characters.
    public static func oneLine(_ text: String, _ limit: Int) -> String {
        let flat = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        return flat.count > limit ? String(flat.prefix(limit - 1)) + "…" : flat
    }
}
