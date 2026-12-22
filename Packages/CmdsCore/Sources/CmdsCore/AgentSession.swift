import Foundation

// Resuming AI agent sessions after cmds restarts (docs/guide/ai-agents.md "Resuming sessions").
// The app remembers per terminal pane the agent session that ran there (`AgentSession`, saved in session.json),
// offers it again after a relaunch and, when asked, types the resume command into the pane's own shell.

/// The coding agent session last seen in a terminal pane. Only resumable agents (Claude Code, Codex, Antigravity) are
/// kept.
public struct AgentSession: Codable, Equatable, Sendable {
    public var agent: AgentKind
    /// Claude Code: `session_id` of the status-line JSON; Codex: the rollout session id; Antigravity: the status line's
    /// `conversation_id` (#590). Always passes
    /// `AgentResume.isValidSessionID`.
    public var sessionID: String
    /// Directory the agent was started in (on `host` for SSH panes); the resume command `cd`s there first.
    public var cwd: String?
    /// SSH panes: the server (the session lives there).
    public var host: String?
    /// Pane title while the agent ran (Claude Code sets it to the conversation topic).
    public var title: String?
    public var model: String?
    /// Last time the agent reported (status line / session file).
    public var lastSeen: Date
    /// Claude Code under one of the user's accounts (`ClaudeAccount`): its name, and the config directory the resume
    /// command passes as `CLAUDE_CONFIG_DIR` (absolute). nil: the shell's own environment.
    public var account: String?
    public var configDir: String?
    /// Options the agent was started with that its resume command repeats (`AgentLaunchFlags`, #919), in their typed
    /// form; nil: none, or not known (an SSH pane, a session from before).
    public var flags: [String]?

    public init(agent: AgentKind, sessionID: String, cwd: String? = nil, host: String? = nil, title: String? = nil,
                model: String? = nil, lastSeen: Date = Date(), account: String? = nil, configDir: String? = nil,
                flags: [String]? = nil) {
        self.agent = agent
        self.sessionID = sessionID
        self.cwd = cwd
        self.host = host
        self.title = title
        self.model = model
        self.lastSeen = lastSeen
        self.account = account
        self.configDir = configDir
        self.flags = AgentLaunchFlags.validated(agent: agent, saved: flags)
    }

    private enum CodingKeys: String, CodingKey {
        case agent, sessionID, cwd, host, title, model, lastSeen, account, configDir, flags
    }

    /// Fails for records that cannot be resumed (unknown agent, malformed id), so callers can drop them.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        agent = (try? c.decode(AgentKind.self, forKey: .agent)) ?? .other
        guard AgentResume.supports(agent) else {
            throw DecodingError.dataCorruptedError(forKey: .agent, in: c, debugDescription: "not a resumable agent")
        }
        guard let id = c.lenientString(.sessionID), AgentResume.isValidSessionID(id) else {
            throw DecodingError.dataCorruptedError(forKey: .sessionID, in: c, debugDescription: "invalid session id")
        }
        sessionID = id
        cwd = c.lenientString(.cwd)
        host = c.lenientString(.host)
        title = c.lenientString(.title)
        model = c.lenientString(.model)
        lastSeen = c.lenientDate(.lastSeen) ?? Date()
        account = c.lenientString(.account)
        // Typed into a shell: only a directory every shell quotes the same way (else resumed without it).
        configDir = c.lenientString(.configDir).flatMap { $0.hasPrefix("/") && AgentResume.quotedPath($0) != nil ? $0 : nil }
        // Typed into a shell too: only options that pass `AgentLaunchFlags` again (else resumed without them).
        flags = AgentLaunchFlags.validated(agent: agent, saved: try? c.decodeIfPresent([String].self, forKey: .flags))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(agent, forKey: .agent)
        try c.encode(sessionID, forKey: .sessionID)
        try c.encodeIfPresent(cwd, forKey: .cwd)
        try c.encodeIfPresent(host, forKey: .host)
        try c.encodeIfPresent(title, forKey: .title)
        try c.encodeIfPresent(model, forKey: .model)
        try c.encode(lastSeen.timeIntervalSince1970, forKey: .lastSeen)
        try c.encodeIfPresent(account, forKey: .account)
        try c.encodeIfPresent(configDir, forKey: .configDir)
        try c.encodeIfPresent(flags, forKey: .flags)
    }

    /// `Claude Code session "Fix login" (Opus, 3 h ago)`-style one-liner for banners and the CLI.
    public func summary(now: Date = Date()) -> String {
        var details: [String] = []
        if let model, !model.isEmpty { details.append(model) }
        details.append(AgentResume.relative(lastSeen, now: now))
        var text = "\(AgentResume.displayName(agent)) session"
        if let title = AgentResume.cleanTitle(title) { text += " “\(title)”" }
        return text + " (\(details.joined(separator: ", ")))"
    }
}

/// Resume setting: View › Resume Agent Sessions on Launch.
public enum AgentResumeMode: String, Codable, Sendable, CaseIterable {
    /// Show a banner with Resume / Dismiss (default).
    case ask
    /// Resume automatically once the pane's shell prompt is ready.
    case always
    /// Forget remembered sessions on launch.
    case never
}

/// State of a remembered session in `agent.sessions`.
public enum AgentSessionState: String, Codable, Sendable {
    /// From the previous run: offered (banner), not resumed yet.
    case offered
    /// Resume requested; waiting for the shell prompt (SSH panes: for the connection) before typing.
    case waiting
    /// The agent is running in the pane (this is its current session).
    case running
    /// Resumed earlier in this run.
    case resumed
    /// Seen earlier in this run; not running now and not offered (e.g. skipped because an agent was running).
    case remembered
}

/// One pane's remembered session (`agent.sessions`).
public struct AgentSessionEntry: Codable, Equatable, Sendable {
    public var workspace: String
    public var pane: String
    public var state: AgentSessionState
    public var session: AgentSession
    /// The command that resuming types into the pane.
    public var command: String?
    /// Its agent was cut off while working when cmds quit: with Resume Always it is told to continue once resumed.
    public var interrupted: Bool?

    public init(workspace: String, pane: String, state: AgentSessionState, session: AgentSession, command: String?,
                interrupted: Bool? = nil) {
        self.workspace = workspace
        self.pane = pane
        self.state = state
        self.session = session
        self.command = command
        self.interrupted = interrupted
    }
}

public struct AgentSessionList: Codable, Equatable, Sendable {
    public var mode: AgentResumeMode
    public var sessions: [AgentSessionEntry]

    public init(mode: AgentResumeMode, sessions: [AgentSessionEntry]) {
        self.mode = mode
        self.sessions = sessions
    }
}

/// Result of `agent.resume`.
public struct AgentResumeResult: Codable, Equatable, Sendable {
    public struct Skipped: Codable, Equatable, Sendable {
        public var pane: String
        public var reason: String
        public init(pane: String, reason: String) {
            self.pane = pane
            self.reason = reason
        }
    }

    /// Panes that will get the resume command once their shell prompt is ready (or got it already).
    public var queued: [String]
    public var skipped: [Skipped]

    public init(queued: [String] = [], skipped: [Skipped] = []) {
        self.queued = queued
        self.skipped = skipped
    }
}

/// Building and checking resume commands. Everything typed into a shell comes from here.
public enum AgentResume {
    public static func supports(_ agent: AgentKind) -> Bool { agent == .claude || agent == .codex || agent == .antigravity }

    public static func displayName(_ agent: AgentKind) -> String {
        switch agent {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .antigravity: return "Antigravity"
        case .other: return "Agent"
        }
    }

    /// Session ids are typed into a shell, so only plain ids: letters, digits, `-`, `_`, `.`, 1–128 characters,
    /// not starting with `-` or `.` (Claude Code and Codex use UUIDs).
    public static func isValidSessionID(_ id: String) -> Bool {
        guard (1...128).contains(id.count), let first = id.unicodeScalars.first,
              CharacterSet.alphanumerics.contains(first), first.isASCII else { return false }
        return id.unicodeScalars.allSatisfy(sessionIDCharacters.contains)
    }

    private static let sessionIDCharacters =
        CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")

    /// The command line typed into the pane's shell (without the trailing Return):
    /// `cd '<cwd>' && claude --resume <id>` / `cd '<cwd>' && codex resume <id>` / `cd '<cwd>' && agy --resume <id>`
    /// (#590); a Claude Code session of an account
    /// (`configDir`) runs `env CLAUDE_CONFIG_DIR='<dir>' claude --resume <id>` (`env` works in every shell).
    /// The default directory (`~/.claude`) is plain `claude`, `env -u CLAUDE_CONFIG_DIR claude …` (#360): Claude Code
    /// keeps a plain `claude`'s sign-in in `~/.claude.json` and the keychain's own entry, but with
    /// `CLAUDE_CONFIG_DIR` set (even to `~/.claude`) in `<dir>/.claude.json` and another entry, which may be signed in
    /// to another Claude account.
    /// nil when the session cannot be resumed safely (unsupported agent, invalid id, unquotable config dir).
    /// A cwd that cannot be quoted for every shell (quotes, backslashes, control characters) is left out.
    public static func command(for session: AgentSession, home: String = NSHomeDirectory()) -> String? {
        guard isValidSessionID(session.sessionID) else { return nil }
        let resume: String
        // The options it was started with (#919), checked again: they are typed too.
        let flags = AgentLaunchFlags.validated(agent: session.agent, saved: session.flags).map { $0.joined(separator: " ") + " " } ?? ""
        switch session.agent {
        case .claude:
            guard let claude = claudeCommand(configDir: session.configDir, home: home) else { return nil }
            resume = "\(claude) \(flags)--resume \(session.sessionID)"
        case .codex: resume = "codex resume \(flags)\(session.sessionID)"
        case .antigravity: resume = "agy --resume \(session.sessionID)"
        case .other: return nil
        }
        guard let cwd = session.cwd, let quoted = quotedPath(cwd) else { return resume }
        return "cd \(quoted) && \(resume)"
    }

    /// Claude Code anew (no `--resume`) in the session's folder and under its account: for a session that has no
    /// conversation to continue. nil for other agents and SSH panes.
    public static func startCommand(for session: AgentSession, home: String = NSHomeDirectory()) -> String? {
        guard session.agent == .claude, session.host == nil,
              var start = claudeCommand(configDir: session.configDir, home: home) else { return nil }
        if let flags = AgentLaunchFlags.validated(agent: .claude, saved: session.flags) {
            start += " " + flags.joined(separator: " ")
        }
        guard let cwd = session.cwd, let quoted = quotedPath(cwd) else { return start }
        return "cd \(quoted) && \(start)"
    }

    /// `claude` under `configDir` (see `command(for:)`); nil when the directory cannot be typed safely.
    static func claudeCommand(configDir: String?, home: String) -> String? {
        guard let dir = configDir else { return "claude" }
        guard dir.hasPrefix("/"), let quoted = quotedPath(dir) else { return nil }
        if ClaudeAccounts.isDefaultConfigDir(dir, home: home) { return "env -u \(ClaudeAccounts.configDirVariable) claude" }
        return "env \(ClaudeAccounts.configDirVariable)=\(quoted) claude"
    }

    /// A local Claude Code session has a conversation to continue: its transcript
    /// (`<config dir>/projects/*/<id>.jsonl`, `~/.claude` without an account) exists. Claude Code writes it at the
    /// first prompt, so a session that was started and never used has none, and `claude --resume <id>` would only
    /// print "No conversation found". Other agents and SSH sessions: true (not checked).
    public static func hasConversation(_ session: AgentSession, home: String = NSHomeDirectory()) -> Bool {
        guard session.agent == .claude, session.host == nil else { return true }
        return ClaudeSessionSharing.transcriptReachable(sessionID: session.sessionID, configDir: session.configDir ?? "~/.claude",
                                                        home: home)
    }

    /// What to type to bring the session back: `command`, or `startCommand` when a local Claude Code session has no
    /// conversation yet.
    public static func typedCommand(for session: AgentSession, home: String = NSHomeDirectory()) -> String? {
        if !hasConversation(session, home: home), let start = startCommand(for: session, home: home) { return start }
        return command(for: session, home: home)
    }

    /// Single-quoted for sh/bash/zsh/fish/tcsh alike: only absolute or `~/…` paths without `'`, `\`, `!` or
    /// control characters (those would need shell-specific escaping). `~/x` becomes `~/'x'` so the tilde expands.
    public static func quotedPath(_ path: String) -> String? {
        guard !path.isEmpty, path.count <= 1024,
              !path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F || "'\\!".unicodeScalars.contains($0) })
        else { return nil }
        if path == "~" { return "~" }
        if path.hasPrefix("~/") { return "~/'\(path.dropFirst(2))'" }
        guard path.hasPrefix("/") else { return nil }
        return "'\(path)'"
    }

    /// The last non-empty screen line looks like a shell prompt waiting for a command (used for SSH panes, whose
    /// remote shell cannot be seen as a process): ends in `$ # % > ❯ ➜ λ »` (optionally followed by a space) and
    /// is not asking for a password, passphrase or confirmation.
    public static func looksLikePrompt(screen: String) -> Bool {
        guard let line = screen.split(separator: "\n", omittingEmptySubsequences: true)
            .last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else { return false }
        let lower = line.lowercased()
        for word in ["password", "passphrase", "passcode", "verification code", "(yes/no", "[y/n]", "(y/n)"]
            where lower.contains(word) { return false }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let last = trimmed.last else { return false }
        return "$#%>❯➜λ»".contains(last)
    }

    /// The shell waits at an empty command line: the text left of the cursor on its row ends in a prompt character
    /// (`looksLikePrompt`), so nothing has been typed after the prompt (a right-side prompt after the cursor is
    /// fine). `screen` = rows joined by "\n" as in `TerminalSurface.visibleText()`; `cursor` = 0-based row and cell
    /// column (wide characters take two cells).
    public static func isAtEmptyPrompt(screen: String, cursor: (row: Int, col: Int)?) -> Bool {
        guard let cursor else { return false }
        let rows = screen.components(separatedBy: "\n")
        guard rows.indices.contains(cursor.row) else { return false }
        var prefix = ""
        var cells = 0
        for character in rows[cursor.row] {
            guard cells < cursor.col else { break }
            prefix.append(character)
            cells += TerminalCells.width(of: character)
        }
        return looksLikePrompt(screen: prefix)
    }

    /// Terminal titles are often decorated (`✳ Fix login`, spinner glyphs); returns the readable part, nil when empty
    /// or just a default title (a path or `user@host:path` set by the shell, a shell or agent name, or the command line
    /// the shell shows while a command starts, such as a typed resume command, #49).
    public static func cleanTitle(_ title: String?) -> String? {
        guard let title else { return nil }
        return cleanTrimmedTitle(trimTitle(title))
    }

    /// `cleanTitle` for one pane's title, again and again (#1173: on every status report): the part after the
    /// trimming is kept for the trimmed title it was made from, which a spinner's frames do not change.
    public struct TitleCleaner: Sendable {
        private var last: (trimmed: String, clean: String?)?

        public init() {}

        public mutating func clean(_ title: String?) -> String? {
            guard let title else { return nil }
            let trimmed = AgentResume.trimTitle(title)
            // Byte for byte (`==` would also take another normalization of the same text, which may clean otherwise).
            if let last, last.trimmed.utf8.elementsEqual(trimmed.utf8) { return last.clean }
            let clean = AgentResume.cleanTrimmedTitle(trimmed)
            last = (trimmed, clean)
            return clean
        }
    }

    private static let titleDecoration = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "✳✻✽✶✢·*⠁⠂⠄⡀⢀⠠⠐⠈⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏"))

    private static func trimTitle(_ title: String) -> String {
        title.trimmingCharacters(in: titleDecoration)
    }

    private static func cleanTrimmedTitle(_ trimmed: String) -> String? {
        let lower = trimmed.lowercased()
        guard !trimmed.isEmpty, trimmed != "Terminal", !["claude", "claude code", "codex", "agy", "antigravity"].contains(lower),
              !AgentProcessClassifier.shells.contains(lower), !trimmed.hasPrefix("/"), !trimmed.hasPrefix("~"),
              !matches(userAtHostPattern, trimmed),
              !isCommandLine(trimmed) else { return nil }
        return String(trimmed.prefix(80))
    }

    /// A shell command line rather than a title: one starting with `cd`, `env`, `claude`, `codex` or `agy` and an argument,
    /// or a `NAME=value` assignment, or containing `&&`, `||` or `--resume` (#49).
    private static func isCommandLine(_ title: String) -> Bool {
        matches(commandPattern, title) || matches(assignmentPattern, title)
            || title.contains("&&") || title.contains("||") || title.contains("--resume")
    }

    // Compiled once (#1165): titles are cleaned on every status report of every agent.
    private static let userAtHostPattern = try! NSRegularExpression(pattern: #"^[^\s]+@[^\s]+:"#)
    private static let commandPattern = try! NSRegularExpression(pattern: #"^(cd|env|claude|codex|agy)\s+\S"#)
    private static let assignmentPattern = try! NSRegularExpression(pattern: #"^[A-Za-z_][A-Za-z0-9_]*=\S"#)

    private static func matches(_ pattern: NSRegularExpression, _ text: String) -> Bool {
        pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// `just now`, `5 min ago`, `3 h ago`, `2 d ago`.
    public static func relative(_ date: Date, now: Date = Date()) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return "just now" }
        if seconds < 3600 { return "\(Int(seconds / 60)) min ago" }
        if seconds < 86400 { return "\(Int(seconds / 3600)) h ago" }
        return "\(Int(seconds / 86400)) d ago"
    }
}
