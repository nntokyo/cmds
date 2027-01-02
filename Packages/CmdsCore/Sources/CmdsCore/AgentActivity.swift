import Foundation

/// What the coding agent in a pane (or a workspace) is doing, for the sidebar badge.
/// Derived from Claude Code hook events, status-line reports and the spinner glyph agents put in the terminal title
/// (docs/guide/workspaces-and-panes.md "Agent state").
public enum AgentActivity: String, Codable, Sendable, Comparable {
    /// No agent runs (it exited, or none was seen).
    case none
    /// The agent finished its turn and waits for the next prompt.
    case idle
    /// The agent is working.
    case busy
    /// The agent asked for input or permission.
    case needsInput

    private var rank: Int {
        switch self {
        case .none: return 0
        case .idle: return 1
        case .busy: return 2
        case .needsInput: return 3
        }
    }

    /// Workspace state = the most pressing pane state (needs input > busy > idle > none).
    public static func < (lhs: AgentActivity, rhs: AgentActivity) -> Bool { lhs.rank < rhs.rank }
}

/// Parses terminal titles set by coding agents. Claude Code titles its terminal `✳ <topic>` while idle and animates a
/// spinner glyph (`◐◑◒◓`, braille dots, `✢✶✻✽`) in front of the topic while working.
public enum AgentTitle {
    public enum Glyph: Equatable, Sendable {
        case busy
        case idle
    }

    public struct Parsed: Equatable, Sendable {
        /// The leading status glyph; nil when the title has none (a shell title, not an agent's).
        public var glyph: Glyph?
        /// The glyph character itself (a change with the same topic means the spinner animates).
        public var glyphCharacter: Character?
        /// The title without the glyph; nil without a glyph or when it is only the agent's name.
        public var topic: String?
    }

    static let busyGlyphs: Set<Character> = ["◐", "◑", "◒", "◓", "◴", "◵", "◶", "◷", "✢", "✶", "✻", "✽", "·", "⏳"]
    static let idleGlyphs: Set<Character> = ["✳"]
    /// Default titles that say nothing about the task.
    static let genericTopics: Set<String> = ["claude code", "claude", "codex"]

    public static func parse(_ title: String) -> Parsed {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first, let glyph = glyph(of: first) else { return Parsed() }
        let rest = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
        let topic = rest.isEmpty || genericTopics.contains(rest.lowercased()) ? nil : rest
        return Parsed(glyph: glyph, glyphCharacter: first, topic: topic)
    }

    /// A spinner frame (#1173): `new`'s glyph when `old` and `new` both have one and the same topic (only the glyph
    /// moved), else nil. The same as comparing `parse` of both; titles that differ only in their first character, a
    /// glyph in each, are told without parsing (an agent's title changes this way several times a second).
    public static func spinnerFrame(from old: String, to new: String) -> Glyph? {
        if let oldFirst = old.first, let newFirst = new.first, glyph(of: oldFirst) != nil,
           let glyph = glyph(of: newFirst), old.dropFirst() == new.dropFirst() {
            return glyph
        }
        let parsed = parse(new), previous = parse(old)
        guard let glyph = parsed.glyph, previous.glyph != nil, previous.topic == parsed.topic else { return nil }
        return glyph
    }

    private static func glyph(of character: Character) -> Glyph? {
        if idleGlyphs.contains(character) { return .idle }
        if busyGlyphs.contains(character) || isBraille(character) { return .busy }
        return nil
    }

    private static func isBraille(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1 else { return false }
        return (0x2801...0x28FF).contains(scalar.value)
    }
}

/// Everything the app knows about a pane's agent, with timestamps; `activity(at:)` picks the latest evidence.
public struct AgentSignals: Equatable, Sendable {
    public enum HookState: Equatable, Sendable {
        /// `Notification`: permission prompt or waiting for input.
        case needsInput
        /// `UserPromptSubmit`, `PreToolUse`, `PostToolUse`.
        case busy
        /// `Stop`.
        case finished
    }

    /// Spinner frames younger than this mean the agent is working right now.
    public static let animationWindow: TimeInterval = 4
    /// A status-line report this long after a notification/stop counts as "working again" (reports trail the event).
    public static let reportGrace: TimeInterval = 3
    /// Busy without any new evidence for this long (and no spinner in the title) falls back to idle
    /// (an interrupted turn sends no `Stop`).
    public static let busyTimeout: TimeInterval = 10 * 60
    /// Busy known only from status-line reports falls back to idle sooner (reports stop when the turn ends).
    public static let reportBusyTimeout: TimeInterval = 90

    /// Latest hook event and when it arrived.
    public var hook: HookState?
    public var hookAt: Date?
    /// The last `UserPromptSubmit` / tool hook, kept after a later `Stop` (a turn can end within one look).
    public var workingHookAt: Date?
    /// Current title glyph and when the title last changed to/with a glyph.
    public var titleGlyph: AgentTitle.Glyph?
    public var titleChangedAt: Date?
    /// Last time the glyph changed while the topic stayed (spinner animation).
    public var titleAnimatedAt: Date?
    /// Last status-line report whose figures changed (cost, tokens, context): the agent made an API call.
    public var reportChangedAt: Date?
    /// The pane has agent usage (status line / Codex session) right now.
    public var hasUsage = false
    /// The agent process was seen exiting (or `SessionEnd`); older title and hook evidence no longer applies.
    public var endedAt: Date?
    /// Busy from a hook lasts only while the title spinner runs (Codex): a turn that ends without a `Stop` hook (a usage
    /// limit or an error stops it) shows as idle once the spinner has stopped, not after `busyTimeout`.
    public var hookBusyFollowsSpinner = false
    /// The user last typed into the pane (an answered prompt: a parked Codex notification no longer holds, #1162).
    public var keyInputAt: Date?

    public init() {}

    /// Evidence older than the agent's exit is ignored.
    private func valid(_ date: Date?) -> Date? {
        guard let date else { return nil }
        if let endedAt, date <= endedAt { return nil }
        return date
    }

    public func activity(at now: Date) -> AgentActivity {
        let titleAt = valid(titleChangedAt)
        let hookAt = valid(hookAt)
        let animatedAt = valid(titleAnimatedAt)
        let reportAt = valid(reportChangedAt)
        let titleGlyph = titleAt == nil ? nil : titleGlyph
        guard hasEvidence else { return .none }
        if isSpinning(at: now) { return .busy }

        // Latest evidence wins.
        var best: (date: Date, activity: AgentActivity, timeout: TimeInterval)?
        func consider(_ date: Date?, _ activity: AgentActivity, timeout: TimeInterval = Self.busyTimeout) {
            guard let date else { return }
            if best == nil || date >= best!.date { best = (date, activity, timeout) }
        }
        if let hook = self.hook, let hookAt {
            switch hook {
            case .needsInput: consider(hookAt, .needsInput)
            case .busy:
                if hookBusyFollowsSpinner, let animatedAt, animatedAt > hookAt, titleGlyph != .busy,
                   now.timeIntervalSince(animatedAt) >= Self.animationWindow {
                    consider(animatedAt, .idle)  // the spinner ran after the hook and has stopped
                } else {
                    consider(hookAt, .busy)
                }
            case .finished: consider(hookAt, .idle)
            }
        }
        if let titleGlyph, let titleAt { consider(titleAt, titleGlyph == .busy ? .busy : .idle) }
        if let reportAt {
            // A report right after a notification/stop belongs to that turn.
            let settledAt = (hook == .needsInput || hook == .finished) ? hookAt : nil
            if settledAt.map({ reportAt.timeIntervalSince($0) > Self.reportGrace }) ?? true {
                consider(reportAt, .busy, timeout: Self.reportBusyTimeout)
            }
        }
        guard let best else { return .idle }
        if best.activity == .busy, titleGlyph != .busy, now.timeIntervalSince(best.date) > best.timeout { return .idle }
        return best.activity
    }

    /// Some evidence of an agent that has not ended: usage, a glyph in the title or a hook (else `.none`).
    private var hasEvidence: Bool {
        hasUsage || (valid(titleChangedAt) != nil && titleGlyph != nil) || valid(hookAt) != nil
    }

    /// A title change where only the spinner glyph moved (`AgentTitle.spinnerFrame`), at `now`: the glyph is the
    /// title's and the spinner animates (its frames may include the idle glyph, so a quick change counts too).
    public mutating func noteSpinnerFrame(_ glyph: AgentTitle.Glyph, at now: Date) {
        let lastChange = titleChangedAt
        titleGlyph = glyph
        titleChangedAt = now
        if glyph == .busy || lastChange.map({ now.timeIntervalSince($0) < 1.5 }) == true {
            titleAnimatedAt = now
        }
    }

    /// `activity(at: now)` is `.busy` because the title spins: a spinner frame less than `animationWindow` ago, after
    /// the last hook unless that was a busy one. Spinner frames can include the idle glyph `✳`; once the frames stop,
    /// the glyph left in the title decides. `activity(at:)` decides by this first; a spinner frame that changes nothing
    /// else is told by it alone (#1173).
    public func isSpinning(at now: Date) -> Bool {
        guard hasEvidence, let animatedAt = valid(titleAnimatedAt),
              now.timeIntervalSince(animatedAt) < Self.animationWindow else { return false }
        return hook == .busy || valid(hookAt).map { animatedAt > $0 } ?? true
    }

    /// The title has a working sign now, and it moves (#593). Stricter than `isSpinning`, which goes on for `animationWindow` after the
    /// sign is gone once a hook or a notice came in: a chat's Stop pressed then would send Esc to an agent at rest.
    public func titleSaysWorking(at now: Date) -> Bool {
        titleGlyph == .busy && isSpinning(at: now)
    }

    /// A question the agent asked at `date` is over (#1358): it went on, stopped, or ended. By the same evidence as `activity(at:)`, so a
    /// question is not left behind when the agent's state has moved on.
    public func questionIsOver(since date: Date, at now: Date) -> Bool {
        if let endedAt, endedAt >= date { return true }
        if let hookAt, hookAt > date, hook != .needsInput { return true }
        let settled = date.addingTimeInterval(Self.reportGrace)
        if let lastBusyAt, lastBusyAt > settled { return true }
        // Refused (Esc sends no hook): the title went back to the idle sign.
        if let titleChangedAt, titleGlyph == .idle, titleChangedAt > settled { return true }
        return false
    }

    /// The agent was seen working after `date`, even if the turn has ended since (a schedule run's prompt).
    public func workedSince(_ date: Date) -> Bool {
        (lastBusyAt ?? .distantPast) > date || (valid(workingHookAt) ?? .distantPast) > date
    }

    /// The latest evidence of work that `workedSince` reads (the team board's "since", #972).
    public var lastWorkedAt: Date? {
        [lastBusyAt, valid(workingHookAt)].compactMap { $0 }.max()
    }

    /// When the agent last showed it was working (to tell whether it resumed after a notification).
    public var lastBusyAt: Date? {
        var dates: [Date] = []
        if hook == .busy, let date = valid(hookAt) { dates.append(date) }
        if let date = valid(titleAnimatedAt) { dates.append(date) }
        if titleGlyph == .busy, let date = valid(titleChangedAt) { dates.append(date) }
        if let date = valid(reportChangedAt) { dates.append(date) }
        return dates.max()
    }
}
