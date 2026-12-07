import Foundation

/// What the assistant knows when it plans an answer (#243): the workspaces as the menu bar sees them
/// (`AgentOverview` in the app builds it), with the panes a reply could go to. A plain value, so the planner and the
/// status text are unit-tested without the app.
public struct AssistantWorld: Equatable, Sendable {
    public struct Pane: Equatable, Sendable {
        public var id: String
        public var title: String
        /// An SSH session: text typed there runs on a server.
        public var isSSH: Bool
        /// The agent running in it ("Claude"), if any.
        public var agent: String?
        /// It waits for the user (an unanswered call, or its agent asks).
        public var waiting: Bool
        /// The numbered choice the agent shows at the bottom of its screen.
        public var prompt: AgentPromptOptions?
        /// The last lines of its screen above the choice (what a permission prompt asks about), for the safety check.
        public var promptContext: [String]
        /// What its shell runs, from the pane's foreground process (nil: not known, an SSH pane, or an agent runs).
        public var shell: Shell?

        public init(id: String, title: String, isSSH: Bool = false, agent: String? = nil, waiting: Bool = false,
                    prompt: AgentPromptOptions? = nil, promptContext: [String] = [], shell: Shell? = nil) {
            self.id = id
            self.title = title
            self.isSSH = isSSH
            self.agent = agent
            self.waiting = waiting
            self.prompt = prompt
            self.promptContext = promptContext
            self.shell = shell
        }
    }

    /// A pane's shell, as the app reads its foreground process (never guessed from the screen).
    public enum Shell: Equatable, Sendable {
        /// The shell itself is in the foreground: it waits for a command.
        case idle
        /// Another program is in the foreground (its process name: "vim", "node").
        case running(String)
    }

    public struct Workspace: Equatable, Sendable {
        public var id: String
        public var title: String
        /// nil: no agent ran here in this run.
        public var state: MenuBarSummary.State?
        public var agent: String?
        /// What the agent does (its terminal title).
        public var topic: String?
        /// The latest notification (what it asks when it needs the user).
        public var notification: String?
        /// Since when it waits for the user.
        public var waitingSince: Date?
        /// Its local folder.
        public var directory: String?
        /// Its terminal panes, in reading order.
        public var panes: [Pane]
        /// Its sidebar group (#543).
        public var group: String?

        public init(id: String, title: String, state: MenuBarSummary.State? = nil, agent: String? = nil,
                    topic: String? = nil, notification: String? = nil, waitingSince: Date? = nil,
                    directory: String? = nil, panes: [Pane] = [], group: String? = nil) {
            self.group = group
            self.id = id
            self.title = title
            self.state = state
            self.agent = agent
            self.topic = topic
            self.notification = notification
            self.waitingSince = waitingSince
            self.directory = directory
            self.panes = panes
        }

        /// No agent runs here: none of its panes has one, and it neither works nor waits for the user.
        public var hasNoAgent: Bool {
            agent == nil && panes.allSatisfy { $0.agent == nil } && state != .working && state != .needsUser
        }
    }

    /// In sidebar order (a group's members together).
    public var workspaces: [Workspace]

    /// The sidebar group `name` means (#543): its name, with or without "group" / 「グループ」 said around it (case,
    /// width and kana folded), exact, else the one group whose name starts with it. A plain name means a workspace
    /// first: only a name said with "group", or one no workspace has, means a group.
    public func group(named name: String?) -> String? {
        guard let name else { return nil }
        var names: [String] = []
        for workspace in workspaces { if let group = workspace.group, !names.contains(group) { names.append(group) } }
        let whole = AssistantText.key(name)
        // A group named with the marker itself ("Group A"), said in full.
        if let exact = names.first(where: { AssistantText.key($0) == whole }) { return exact }
        // A workspace with exactly this title ("Backend group") is meant, not a group.
        if workspaces.contains(where: { AssistantText.key($0.title) == whole }) { return nil }
        var key = whole
        let markers = ["グループ", "group", "ぐるーぷ"].map(AssistantText.key)
        var marked = false
        for marker in markers {
            if key.hasSuffix(marker), key.count > marker.count { key.removeLast(marker.count); marked = true }
            if key.hasPrefix(marker), key.count > marker.count { key.removeFirst(marker.count); marked = true }
        }
        if key.hasSuffix("の") { key.removeLast() }
        guard !key.isEmpty else { return nil }
        if !marked, find(name) != .notFound { return nil }
        if let exact = names.first(where: { AssistantText.key($0) == key }) { return exact }
        let started = names.filter { AssistantText.key($0).hasPrefix(key) }
        return started.count == 1 ? started[0] : nil
    }
    public var now: Date
    /// The workspace selected in the window.
    public var focusedID: String?
    /// The workspace the last request was about (a few minutes ago at most).
    public var recentID: String?

    public init(workspaces: [Workspace], now: Date = Date(), focusedID: String? = nil, recentID: String? = nil) {
        self.workspaces = workspaces
        self.now = now
        self.focusedID = focusedID
        self.recentID = recentID
    }

    /// Workspaces with an agent, those that need the user first (the menu bar's order).
    public var withAgents: [Workspace] {
        let summary = MenuBarSummary(workspaces.map {
            MenuBarSummary.Entry(id: $0.id, needsUser: $0.state == .needsUser, activity: $0.state)
        })
        return summary.entries.compactMap { entry in workspaces.first { $0.id == entry.id } }
    }

    public func workspace(id: String) -> Workspace? { workspaces.first { $0.id == id } }

    // MARK: Finding a workspace

    public enum Match: Equatable, Sendable {
        case found(Workspace)
        /// Several fit: ask which.
        case ambiguous([Workspace])
        case notFound
    }

    /// The workspace `name` means: its title (exact, then the start, then a part of it, case, width and kana folded),
    /// its number in the sidebar ("2", "workspace 2"), the agent running in it when only one runs it ("Codex"), and
    /// last a title that sounds like it as speech recognition may have heard it (エーピーアイ or EPA for api:
    /// `AssistantVocabulary.soundDistance`, the closest ones only). No name: the one workspace that needs the user, if
    /// exactly one does.
    public func find(_ name: String?) -> Match {
        guard let name, !AssistantText.key(name).isEmpty else {
            let waiting = workspaces.filter { $0.state == .needsUser }
            switch waiting.count {
            case 1: return .found(waiting[0])
            case 0: return .notFound
            default: return .ambiguous(waiting)
            }
        }
        if let number = AssistantText.number(name), workspaces.indices.contains(number - 1),
           !workspaces.contains(where: { AssistantText.key($0.title) == AssistantText.key(name) }) {
            return .found(workspaces[number - 1])
        }
        let key = AssistantText.key(name)
        let titled = workspaces.map { (workspace: $0, key: AssistantText.key($0.title)) }
        for matches in [
            titled.filter { $0.key == key },
            titled.filter { $0.key.hasPrefix(key) },
            titled.filter { $0.key.contains(key) || (!$0.key.isEmpty && key.contains($0.key) && $0.key.count >= 3) },
            workspaces.filter { $0.agent.map(AssistantText.key) == key }.map { (workspace: $0, key: key) },
        ] where !matches.isEmpty {
            return matches.count == 1 ? .found(matches[0].workspace) : .ambiguous(matches.map(\.workspace))
        }
        let heard = soundsLike(name)
        return heard.isEmpty ? .notFound : heard.count == 1 ? .found(heard[0]) : .ambiguous(heard)
    }

    /// The title for a workspace the assistant creates whose title would be `base` (its folder's name): nil when no
    /// workspace is called that (it keeps the title from its folder), else `base-2`, `base-3`… (the first free one,
    /// compared as `AssistantText.key`), so "api" still means the original and "api 2" the new one.
    public static func uniqueTitle(_ base: String, taken: [String]) -> String? {
        let keys = Set(taken.map(AssistantText.key))
        guard keys.contains(AssistantText.key(base)) else { return nil }
        var number = 2
        while keys.contains(AssistantText.key("\(base)-\(number)")) { number += 1 }
        return "\(base)-\(number)"
    }

    /// The workspaces whose title sounds closest to `name` as heard (none when none is close enough).
    public func soundsLike(_ name: String) -> [Workspace] {
        let scored = workspaces.compactMap { workspace in
            AssistantVocabulary.soundDistance(name, workspace.title).map { (workspace: workspace, distance: $0) }
        }
        guard let best = scored.map(\.distance).min() else { return [] }
        return scored.filter { $0.distance == best }.map(\.workspace)
    }

    /// Workspaces an utterance names, also as misheard ("EPAの進捗" names api): by title, or a word that sounds like one.
    public func mentioned(in utterance: String) -> [Workspace] {
        let key = AssistantText.key(utterance)
        var found: [Workspace] = workspaces.filter { workspace in
            let title = AssistantText.key(workspace.title)
            return title.count >= 2 && key.contains(title)
        }
        for word in AssistantVocabulary.nameCandidates(in: utterance) {
            for workspace in soundsLike(word) where !found.contains(where: { $0.id == workspace.id }) {
                found.append(workspace)
            }
        }
        return found
    }

    public enum PaneMatch: Equatable, Sendable {
        case found(Pane)
        case ambiguous([Pane])
        case none

        /// The pane, when it is clear.
        public var found: Pane? {
            if case .found(let pane) = self { return pane }
            return nil
        }
    }

    /// The pane an action on `workspace` goes to, only when it is clear: the one pane that waits; else the one pane
    /// with an agent; else the only terminal pane. Two waiting panes, or two agents and none waiting, are ambiguous.
    public static func targetPane(in workspace: Workspace) -> PaneMatch {
        for candidates in [workspace.panes.filter(\.waiting), workspace.panes.filter { $0.agent != nil }, workspace.panes]
        where !candidates.isEmpty {
            return candidates.count == 1 ? .found(candidates[0]) : .ambiguous(candidates)
        }
        return .none
    }
}
