import Foundation

/// The team board's rules (#839): a pane's state, its error and kind of prompt, and its `last` line, from what the app
/// observes. Pure, so every row of docs/internals/orchestration-detail.md 2.2 is unit-tested.
public enum TeamBoard {
    /// `last` and an error's line are cut to this many characters.
    public static let lineLimit = 100

    /// One pane as the app sees it now.
    public struct Observation: Equatable, Sendable {
        public var kind: MemberKind
        /// The kind a running agent reports or its process shows; nil when no agent is seen now (the remembered kind
        /// is in `kind`).
        public var agentNow: Bool
        public var activity: AgentActivity
        public var subagentRunning: Bool
        public var foreground: PaneForeground
        /// The agent draws no title spinner and raises no hooks: its screen changing is the only sign of work.
        public var screenOnly: Bool
        public var screenUnchangedFor: TimeInterval
        public var choiceOnScreen: Bool
        /// The visible screen (no scrollback).
        public var screen: String
        public var title: String
        public var program: String?
        public var lastCommand: FinishedCommand?
        /// Limit lines already handled (an account switch carried the session on): not a limit now.
        public var handledLimitLines: Set<String> = []
        /// An account switch moves the session now (waiting for idle, quitting or resuming), and Claude Code's account
        /// question is not on screen: `switching`, whatever the screen shows (#858).
        public var switching = false
        /// The agent's own record of its last turn's error (Codex's session file, #919); Claude Code's is read from
        /// the screen.
        public var reportedTurnError: TurnError?
        /// The terminal's last command failed and no command finished since (the shell keeps it as the last one).
        public var lastCommandFailed: Bool { (lastCommand?.exitCode ?? 0) != 0 && lastCommand?.shellExited != true }

        public init(kind: MemberKind, agentNow: Bool, activity: AgentActivity = .none, subagentRunning: Bool = false,
                    foreground: PaneForeground = .unknown, screenOnly: Bool = false, screenUnchangedFor: TimeInterval = 0,
                    choiceOnScreen: Bool = false, screen: String = "", title: String = "", program: String? = nil,
                    lastCommand: FinishedCommand? = nil, handledLimitLines: Set<String> = []) {
            self.kind = kind
            self.agentNow = agentNow
            self.activity = activity
            self.subagentRunning = subagentRunning
            self.foreground = foreground
            self.screenOnly = screenOnly
            self.screenUnchangedFor = screenUnchangedFor
            self.choiceOnScreen = choiceOnScreen
            self.screen = screen
            self.title = title
            self.program = program
            self.lastCommand = lastCommand
            self.handledLimitLines = handledLimitLines
        }
    }

    public struct Reading: Equatable, Sendable {
        public var state: MemberState
        public var error: TurnError?
        public var ask: AskKind?
    }

    /// The state, first match wins (detail 2.2).
    public static func read(_ o: Observation) -> Reading {
        // A prompt that waits (a permission prompt, a question, a numbered choice) wins: only the person answers it,
        // and the switch waits for it too (#858).
        if o.switching {
            if o.agentNow, o.activity == .needsInput || o.choiceOnScreen {
                return Reading(state: .asks, ask: AskDetector.kind(o.kind, screen: o.screen))
            }
            return Reading(state: .switching)
        }
        if o.kind.isAgent {
            if !o.agentNow {
                // Rows 7 and 8: the agent that ran here is gone. With its shell in front it stopped; otherwise (an SSH
                // pane, a process not read yet) nothing is known beyond "not seen working".
                return Reading(state: o.foreground == .shell ? .stopped : .idle)
            }
            // A working agent is working, whatever an older limit line on screen says; but not one that only repeats a
            // request that fails (#1481).
            if o.activity == .busy {
                if let error = AgentTurnError.retrying(kind: o.kind, screen: o.screen) {
                    return Reading(state: .error, error: error)
                }
                return Reading(state: .working)
            }
            if o.kind == .claude, ClaudeLimitDetector.detect(screen: o.screen, ignoring: o.handledLimitLines) != nil {
                let line = ClaudeLimitDetector.hitLines(screen: o.screen).subtracting(o.handledLimitLines).first
                return Reading(state: .error, error: TurnError(kind: .limit, line: line.map { cut(AgentTurnError.stripMarks($0)) }))
            }
            if o.activity == .needsInput || o.choiceOnScreen {
                return Reading(state: .asks, ask: AskDetector.kind(o.kind, screen: o.screen))
            }
            if o.activity == .busy { return Reading(state: .working) }
            if o.screenOnly, o.screenUnchangedFor < PaneReadiness.codexIdleTime { return Reading(state: .working) }
            if let error = o.reportedTurnError ?? AgentTurnError.detect(kind: o.kind, screen: o.screen) {
                return Reading(state: .error, error: error)
            }
            if o.subagentRunning { return Reading(state: .background) }
            return Reading(state: .idle)
        }
        if o.foreground == .other { return Reading(state: .working) }
        if o.lastCommandFailed, o.foreground != .other {
            return Reading(state: .error, error: TurnError(kind: .exit, exitCode: o.lastCommand?.exitCode))
        }
        return Reading(state: .idle)
    }

    /// The member's `last` (detail 2.3): pane text, at most `lineLimit` characters, from the visible screen only.
    public static func last(_ o: Observation, state: MemberState) -> String? {
        switch o.kind {
        case .claude:
            return lastReply(o.screen, isReply: isClaudeReply)
        case .codex:
            return lastReply(o.screen, isReply: isCodexReply)
        case .antigravity, .agent:
            // The title's topic; a title without a status glyph (many CLIs draw none) as it is.
            let parsed = AgentTitle.parse(o.title)
            if let topic = parsed.topic { return cut(topic) }
            let title = o.title.trimmingCharacters(in: .whitespaces)
            return parsed.glyph == nil && !title.isEmpty ? cut(title) : nil
        case .terminal:
            if state == .working, let program = o.program { return cut(program) }
            let title = o.title.trimmingCharacters(in: .whitespaces)
            let result = o.lastCommand.map(\.summary)
            let parts = [title.isEmpty ? nil : title, result].compactMap { $0 }
            return parts.isEmpty ? nil : cut(parts.joined(separator: " · "))
        }
    }

    /// `⏺ Text` but not a tool call (`⏺ Bash(…)`, `⏺ Read 3 files`), nor the "main" agent label.
    static func isClaudeReply(_ row: String) -> Bool {
        let trimmed = row.drop { $0 == " " }
        guard trimmed.hasPrefix("⏺ ") else { return false }
        let text = trimmed.dropFirst(2)
        if text == "main" { return false }
        if let paren = text.firstIndex(of: "("), text[..<paren].allSatisfy({ $0.isLetter || $0 == "_" || $0 == ":" }),
           !text[..<paren].isEmpty {
            return false
        }
        return !["Read ", "Searched ", "Listed ", "Wrote ", "Updated ", "Ran "].contains { text.hasPrefix($0) }
    }

    /// Codex prints its replies after `• `; tool rows read `• Ran …`, `• Explored`, `• Edited …`.
    static func isCodexReply(_ row: String) -> Bool {
        let trimmed = row.drop { $0 == " " }
        guard trimmed.hasPrefix("• ") else { return false }
        let text = trimmed.dropFirst(2)
        return !["Ran ", "Explored", "Edited ", "Read ", "Searched ", "Updated Plan", "Working", "Waited"]
            .contains { text.hasPrefix($0) }
    }

    private static func lastReply(_ screen: String, isReply: (String) -> Bool) -> String? {
        let rows = screen.components(separatedBy: "\n")
        let end = AgentInputBox.claudeBox(rows).map { $0.lowerBound } ?? rows.count
        guard let row = rows[..<end].last(where: isReply) else { return nil }
        let text = row.drop { $0 == " " }.dropFirst(2).trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : cut(text)
    }

    public static func cut(_ text: String) -> String {
        text.count <= lineLimit ? text : String(text.prefix(lineLimit - 1)) + "…"
    }
}

/// The board's answers per pane, kept while what was observed stays the same (#1227): most panes show the same screen from
/// one sample to the next, and reading it again gives the same answers.
public struct TeamReadingMemo {
    private struct Entry {
        var observation: TeamBoard.Observation
        var reading: TeamBoard.Reading
        var last: String?
    }

    private var entries: [String: Entry] = [:]
    /// How many observations `read` worked out (tests).
    private(set) var misses = 0

    public init() {}

    /// Whether the rules look at `Observation.choiceOnScreen`: not for a working agent, unless its account switches.
    static func asksForChoice(_ o: TeamBoard.Observation) -> Bool {
        o.kind.isAgent && o.agentNow && (o.activity != .busy || o.switching)
    }

    /// Fills in `choiceOnScreen` (`ScheduleRunTiming.showsChoice`) where the rules look at it: the last sample's answer if
    /// that one worked it out from the same screen.
    public func fillChoice(pane: String, _ o: inout TeamBoard.Observation) {
        guard Self.asksForChoice(o) else { return }
        if let kept = entries[pane]?.observation, Self.asksForChoice(kept), kept.screen == o.screen {
            o.choiceOnScreen = kept.choiceOnScreen
        } else {
            o.choiceOnScreen = ScheduleRunTiming.showsChoice(screen: o.screen)
        }
    }

    /// `TeamBoard.read` and `TeamBoard.last`, whose answers follow from the observation alone.
    public mutating func read(pane: String, _ observation: TeamBoard.Observation) -> (reading: TeamBoard.Reading, last: String?) {
        var o = observation
        // What changes without mattering: the time while the screen is still (the rules only ask whether it reached
        // this, and only for `screenOnly`), and the title's spinner where `last` comes from the screen.
        o.screenUnchangedFor = o.screenOnly && o.screenUnchangedFor < PaneReadiness.codexIdleTime ? 0 : PaneReadiness.codexIdleTime
        if o.kind == .claude || o.kind == .codex { o.title = "" }
        if let kept = entries[pane], kept.observation == o { return (kept.reading, kept.last) }
        misses += 1
        let reading = TeamBoard.read(o), last = TeamBoard.last(o, state: reading.state)
        entries[pane] = Entry(observation: o, reading: reading, last: last)
        return (reading, last)
    }

    public mutating func keep(only open: Set<String>) { entries = entries.filter { open.contains($0.key) } }
}

/// Per pane: the agent kind remembered after the agent exits (so it can be `stopped`), the state and since when, and
/// the last state changes (phase 2's "did it work after the order"). Pure; the app updates it on a timer (detail 2.5).
public struct TeamTracker: Sendable {
    public static let historyLimit = 32

    public struct Change: Equatable, Sendable {
        public var state: MemberState
        public var at: Date
    }

    private struct Entry: Sendable {
        var kind: MemberKind?
        var history: [Change] = []
    }

    private var entries: [String: Entry] = [:]

    public init() {}

    /// The kind to describe the pane by: what is seen now, else the agent kind remembered for it, else terminal.
    public mutating func kind(pane: String, seen: MemberKind?) -> MemberKind {
        if let seen, seen.isAgent {
            entries[pane, default: Entry()].kind = seen
            return seen
        }
        return entries[pane]?.kind ?? seen ?? .terminal
    }

    /// Forgets the remembered agent (the user started something else, or `stopped` should end).
    public mutating func forgetKind(pane: String) {
        entries[pane]?.kind = nil
    }

    /// Records `state` at `now`; returns since when the pane has been in it (`watched` before any record).
    /// `lastWorked`: when the pane's own signals (hooks, title spinner, status-line reports) last showed work. The board
    /// samples only while it is in use, so a pane seen idle before and after a gap may have worked in between (#972):
    /// `idle` seen again after later work is recorded again from that work. Only `idle`: a question or an error can come
    /// with signals that keep ticking (a title spinner, reports), which must not restart it.
    @discardableResult
    public mutating func update(pane: String, state: MemberState, now: Date, watched: Date, lastWorked: Date? = nil) -> Date {
        var entry = entries[pane] ?? Entry()
        if let last = entry.history.last, last.state == state {
            guard state == .idle, let lastWorked, lastWorked > last.at else { return last.at }
            let at = min(lastWorked, now)
            // Two idle records in a row at most: the newer one moves (a report can land seconds after Stop), and the
            // older one stays for the order checks' "state before the order" (`TeamOrderBook.worked`).
            if entry.history.count >= 2, entry.history[entry.history.count - 2].state == .idle {
                entry.history[entry.history.count - 1].at = at
            } else {
                entry.history.append(Change(state: state, at: at))
            }
            if entry.history.count > Self.historyLimit { entry.history.removeFirst(entry.history.count - Self.historyLimit) }
            entries[pane] = entry
            return at
        }
        let at = entry.history.isEmpty ? min(watched, now) : now
        entry.history.append(Change(state: state, at: at))
        if entry.history.count > Self.historyLimit { entry.history.removeFirst(entry.history.count - Self.historyLimit) }
        entries[pane] = entry
        return at
    }

    public func history(pane: String) -> [Change] { entries[pane]?.history ?? [] }

    public mutating func forget(pane: String) { entries[pane] = nil }

    /// Panes no longer open.
    public mutating func keep(only panes: Set<String>) {
        entries = entries.filter { panes.contains($0.key) }
    }
}
