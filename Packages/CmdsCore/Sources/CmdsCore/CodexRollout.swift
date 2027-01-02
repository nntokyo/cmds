import Foundation

/// Reads the usage figures out of Codex CLI session files (`$CODEX_HOME/sessions/YYYY/MM/DD/rollout-*.jsonl`).
///
/// PRIVACY: these files hold the user's conversations. Only lines mentioning `token_count` (usage events),
/// `turn_context` (model and reasoning effort) or `usage_limit_exceeded` (a turn refused at the usage limit) are
/// decoded, into types that have just those fields; everything else is skipped unparsed and nothing read here is
/// logged or stored beyond the resulting figures (of a refused turn: that the limit was reached and its reset time).
public enum CodexRollout {
    /// Tokens Codex assumes for its own prompt when computing "context left" (codex-rs `BASELINE_TOKENS`).
    public static let baselineTokens = 12_000

    /// Figures from the newest relevant lines of a rollout file.
    public struct Snapshot: Equatable, Sendable {
        public struct Tokens: Equatable, Sendable {
            public var input = 0
            public var cachedInput = 0
            public var output = 0
            public var reasoning = 0
            public var total = 0
            public init() {}
        }

        /// Session totals and the last turn (what is in the context window).
        public var total: Tokens?
        public var last: Tokens?
        public var contextWindow: Int?
        public var usageDate: Date?
        public var limits: [UsageLimit] = []
        public var limitsDate: Date?
        public var plan: String?
        public var model: String?
        public var effort: String?
        /// Set by a turn refused at the account's usage limit after the newest `limits`; a later usage event with
        /// figures clears it.
        public var limitReached: LimitReached?
        /// The last turn event read: a turn started (`.started`) or ended, with its error if it failed (#919); nil
        /// when none was read (a merge keeps the older one).
        public var turn: Turn?
        /// When `turn` was written.
        public var turnDate: Date?
        /// When the last turn read was started.
        public var turnStarted: Date?

        public init() {}

        public enum Turn: Equatable, Sendable {
            case started
            case ended(CmdsCore.TurnError?)
        }

        /// The last turn's error while no newer turn has started.
        public var turnError: CmdsCore.TurnError? {
            if case .ended(let error)? = turn { return error }
            return nil
        }

        /// Codex refused a turn because the account hit its usage limit (`codex_error_info: usage_limit_exceeded`).
        public struct LimitReached: Equatable, Sendable {
            /// When it was written.
            public var date: Date?
            /// When Codex said it can be used again (from its message); nil when not understood.
            public var resetsAt: Date?

            public init(date: Date?, resetsAt: Date?) {
                self.date = date
                self.resetsAt = resetsAt
            }
        }

        public var hasUsage: Bool { last != nil || total != nil }

        /// Overlays `newer` (read from later lines) on these figures.
        public mutating func merge(_ newer: Snapshot) {
            if newer.hasUsage {
                total = newer.total ?? total
                last = newer.last ?? last
                contextWindow = newer.contextWindow ?? contextWindow
                usageDate = newer.usageDate ?? usageDate
            }
            if !newer.limits.isEmpty {
                limits = newer.limits
                limitsDate = newer.limitsDate
                limitReached = newer.limitReached
            } else if let reached = newer.limitReached {
                limitReached = reached
            }
            if newer.turn != nil {
                turn = newer.turn
                turnDate = newer.turnDate
            }
            turnStarted = newer.turnStarted ?? turnStarted
            plan = newer.plan ?? plan
            model = newer.model ?? model
            effort = newer.effort ?? effort
        }

        /// Pane usage; nil until the session reported tokens or a turn failed. `processStarted`: when the pane's
        /// Codex started; a turn error written before (the run a resume appends to) is not this run's (#919).
        public func usage(sessionID: String?, fallbackDate: Date, processStarted: Date? = nil) -> AgentUsage? {
            var error = turnError
            if let processStarted, let turnDate, turnDate < processStarted { error = nil }
            guard hasUsage || error != nil else { return nil }
            var usage = AgentUsage(agent: .codex, model: model, effort: effort, sessionID: sessionID,
                                   limits: limits, plan: plan, updatedAt: usageDate ?? turnDate ?? fallbackDate)
            usage.turnError = error
            if let last {
                let inContext = max(0, last.total &- last.reasoning)
                usage.contextTokens = inContext
                if let window = contextWindow, window > 0 {
                    usage.contextWindow = window
                    usage.contextUsedPercent = CodexRollout.contextUsedPercent(tokens: inContext, window: window)
                }
            }
            if let total {
                usage.inputTokens = total.input
                usage.cachedInputTokens = total.cachedInput
                usage.outputTokens = total.output
                usage.reasoningTokens = total.reasoning
            }
            return usage
        }

        /// Account limits from the newest usage event that had them, with a reached limit on top: the window whose
        /// reset matches Codex's message goes to 100 %, else a `UsageLimit.usageLimit` at 100 % (with that reset, or
        /// none when unknown) is added.
        public func accountLimits(fallbackDate: Date) -> AgentLimits? {
            guard let reached = limitReached else {
                guard !limits.isEmpty else { return nil }
                return AgentLimits(agent: .codex, limits: limits, plan: plan, updatedAt: limitsDate ?? fallbackDate)
            }
            var windows = limits
            if let reset = reached.resetsAt,
               let index = windows.firstIndex(where: { window in
                   window.resetsAt.map { abs($0.timeIntervalSince(reset)) <= CodexRollout.resetMatchTolerance } ?? false
               }) {
                windows[index].usedPercent = max(windows[index].usedPercent, 100)
            } else {
                windows.append(UsageLimit(id: UsageLimit.usageLimit, usedPercent: 100, resetsAt: reached.resetsAt))
            }
            return AgentLimits(agent: .codex, limits: windows, plan: plan,
                               updatedAt: max(reached.date ?? fallbackDate, limitsDate ?? .distantPast))
        }
    }

    /// A reset in Codex's limit message (minute precision, local time) belongs to a known window whose `resets_at`
    /// is this close.
    static let resetMatchTolerance: TimeInterval = 15 * 60

    /// Codex's "context left" turned around: share of the window above the baseline that the last turn used.
    public static func contextUsedPercent(tokens: Int, window: Int) -> Double {
        guard window > baselineTokens else { return 100 }
        let effective = Double(window - baselineTokens)
        let used = Double(max(0, tokens - baselineTokens))
        let remaining = max(0, effective - used)
        return 100 - min(100, max(0, (remaining / effective * 100).rounded()))
    }

    /// Parses JSONL `data` that starts at a line boundary. An unterminated last line is ignored; `consumed`
    /// is the number of bytes up to and including the last newline (where an incremental read continues).
    public static func parse(_ data: Data) -> (snapshot: Snapshot, consumed: Int) {
        var snapshot = Snapshot()
        let decoder = JSONDecoder()
        var consumed = 0
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            var start = 0
            while start < raw.count, let newline = memchr(base + start, 0x0A, raw.count - start) {
                let end = base.distance(to: UnsafeRawPointer(newline))
                defer { start = end + 1 }
                consumed = end + 1
                let line = UnsafeRawBufferPointer(start: base + start, count: end - start)
                guard line.count > 2,
                      contains(line, tokenCountMarker) || contains(line, turnContextMarker) || contains(line, usageLimitMarker)
                        || turnMarkers.contains(where: { contains(line, $0) }),
                      let entry = try? decoder.decode(Line.self, from: Data(line)) else { continue }
                apply(entry, to: &snapshot)
            }
        }
        return (snapshot, consumed)
    }

    /// Session id and working directory from the first line (`session_meta`).
    public struct SessionMeta: Equatable, Sendable {
        public var id: String?
        public var cwd: String?
        public var timestamp: Date?
        /// The program the session was begun in (`codex-tui`, `codex_exec`, an editor's or the desktop app's name).
        public var originator: String?

        /// Begun in the terminal's Codex. The sessions of an editor, of the desktop app and of `codex exec` are not a pane's, whatever
        /// their folder (#593), unless a command names them (`codex resume <id>`). `source` does not tell: it is `vscode` for a terminal's session in the daemon too.
        public var isTerminal: Bool { originator.map { ["codex-tui", "codex_cli_rs"].contains($0) } ?? true }
    }

    public static func sessionMeta(firstLine: Data) -> SessionMeta? {
        guard let entry = try? JSONDecoder().decode(MetaLine.self, from: firstLine), entry.type == "session_meta",
              let payload = entry.payload else { return nil }
        return SessionMeta(id: payload.id, cwd: payload.cwd,
                           timestamp: (payload.timestamp ?? entry.timestamp).flatMap(FlexibleDate.date(from:)),
                           originator: payload.originator)
    }

    /// `true` for `…/rollout-<date>-<id>.jsonl`.
    public static func isRolloutPath(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        return name.hasPrefix("rollout-") && name.hasSuffix(".jsonl")
    }

    /// The session id at the end of a rollout file name (a UUID), if any.
    public static func sessionID(fromPath path: String) -> String? {
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        guard name.count >= 36 else { return nil }
        let candidate = String(name.suffix(36))
        return UUID(uuidString: candidate) != nil ? candidate.lowercased() : nil
    }

    // MARK: - Decoding (only the fields we use)

    private static let tokenCountMarker = Array(#""token_count""#.utf8)
    /// Lines that start or end a turn (#919): `task_started`, `user_message`, `task_complete`, an `error` event.
    private static let turnMarkers = [#""type":"task_started""#, #""type":"user_message""#, #""type":"task_complete""#,
                                      #""type":"error""#].map { Array($0.utf8) }
    private static let turnContextMarker = Array(#""turn_context""#.utf8)
    private static let usageLimitMarker = Array("\"\(usageLimitExceededCode)\"".utf8)

    /// `codex_error_info` of a turn refused at the account's usage limit (#227).
    private static let usageLimitExceededCode = "usage_limit_exceeded"
    /// Event types that can carry a turn's error: `task_complete` (`error: {message, codex_error_info}`) and `error`.
    private static let errorEventTypes: Set<String> = ["task_complete", "error"]
    /// Events that start a turn: an older turn's error no longer stands.
    private static let turnStartTypes: Set<String> = ["task_started", "user_message"]

    private struct Line: Decodable {
        var timestamp: String?
        var type: String?
        var payload: Payload?
    }

    private struct Payload: Decodable {
        var type: Lenient<String>?
        var info: Lenient<Info>?
        var rate_limits: Lenient<RateLimits>?
        var model: Lenient<String>?
        var effort: Lenient<String>?
        /// `task_complete` (Codex 0.16x): `{message, codex_error_info}`.
        var error: Lenient<TurnError>?
        /// An `error` event: the same fields on the payload.
        var message: Lenient<String>?
        var codex_error_info: Lenient<JSONValue>?
    }

    private struct TurnError: Decodable {
        var message: Lenient<String>?
        var codex_error_info: Lenient<JSONValue>?
    }

    /// `"usage_limit_exceeded"`, or the single key of `{"usage_limit_exceeded": {…}}`.
    private static func errorCode(_ value: JSONValue?) -> String? {
        switch value {
        case .string(let code)?: return code
        case .object(let object)? where object.count == 1: return object.keys.first
        default: return nil
        }
    }

    /// A field of another shape decodes as nil instead of failing the line.
    private struct Lenient<Value: Decodable>: Decodable {
        var value: Value?
        init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
    }

    private struct Info: Decodable {
        var total_token_usage: Usage?
        var last_token_usage: Usage?
        var model_context_window: Int?
    }

    private struct Usage: Decodable {
        var input_tokens: Int?
        var cached_input_tokens: Int?
        var output_tokens: Int?
        var reasoning_output_tokens: Int?
        var total_tokens: Int?

        var tokens: Snapshot.Tokens {
            var tokens = Snapshot.Tokens()
            tokens.input = input_tokens ?? 0
            tokens.cachedInput = cached_input_tokens ?? 0
            tokens.output = output_tokens ?? 0
            tokens.reasoning = reasoning_output_tokens ?? 0
            tokens.total = total_tokens ?? (tokens.input &+ tokens.output)
            return tokens
        }
    }

    private struct RateLimits: Decodable {
        var primary: Window?
        var secondary: Window?
        var plan_type: String?
    }

    private struct Window: Decodable {
        var used_percent: Double?
        var window_minutes: Int?
        var resets_at: Double?
        /// Older Codex versions.
        var resets_in_seconds: Double?
    }

    private struct MetaLine: Decodable {
        var timestamp: String?
        var type: String?
        var payload: MetaPayload?
    }

    private struct MetaPayload: Decodable {
        var id: String?
        var cwd: String?
        var timestamp: String?
        var originator: String?
    }

    private static func apply(_ entry: Line, to snapshot: inout Snapshot) {
        let date = entry.timestamp.flatMap(FlexibleDate.date(from:))
        switch entry.type {
        case "event_msg":
            guard let payload = entry.payload else { return }
            if let type = payload.type?.value, turnStartTypes.contains(type) {
                snapshot.turn = .started
                snapshot.turnDate = date
                snapshot.turnStarted = date
                return
            }
            if let type = payload.type?.value, errorEventTypes.contains(type) {
                if let reached = limitReached(in: payload, date: date) { snapshot.limitReached = reached }
                let error = turnError(in: payload)
                // A turn that ends without an error after an `error` event (Codex retried and went on) has none;
                // an `error` event alone counts until the turn ends.
                if type == "task_complete" || error != nil {
                    snapshot.turn = .ended(error)
                    snapshot.turnDate = date
                }
                return
            }
            guard payload.type?.value == "token_count" else { return }
            if let info = payload.info?.value, info.total_token_usage != nil || info.last_token_usage != nil {
                snapshot.total = info.total_token_usage?.tokens ?? snapshot.total
                snapshot.last = info.last_token_usage?.tokens ?? snapshot.last
                snapshot.contextWindow = info.model_context_window ?? snapshot.contextWindow
                snapshot.usageDate = date ?? snapshot.usageDate
            }
            // Some events carry another limit family with empty windows; keep the last real ones.
            if let rates = payload.rate_limits?.value {
                let windows = [(rates.primary, "primary"), (rates.secondary, "secondary")].compactMap { window, name in
                    window.flatMap { limit(from: $0, fallbackID: name, eventDate: date) }
                }
                if !windows.isEmpty {
                    snapshot.limits = windows
                    snapshot.limitsDate = date
                    snapshot.plan = rates.plan_type ?? snapshot.plan
                    snapshot.limitReached = nil
                }
            }
        case "turn_context":
            if let model = entry.payload?.model?.value, !model.isEmpty { snapshot.model = model }
            if let effort = entry.payload?.effort?.value, !effort.isEmpty { snapshot.effort = effort }
        default:
            return
        }
    }

    /// The error a `task_complete` or `error` event carries, as the team board shows it (#919): the kind from
    /// `codex_error_info` (a refusal at the usage limit is `limit`, a sign-in problem `login`, a failed or dropped
    /// connection `network`, anything else `api`) and Codex's message, cut. nil without an error.
    private static func turnError(in payload: Payload) -> CmdsCore.TurnError? {
        let error = payload.error?.value
        let info = error?.codex_error_info?.value ?? payload.codex_error_info?.value
        let message = error?.message?.value ?? payload.message?.value
        guard info != nil || (payload.type?.value == "error" && message != nil) || error != nil else { return nil }
        let code = errorCode(info) ?? ""
        let kind: CmdsCore.TurnError.Kind
        switch code {
        case usageLimitExceededCode: kind = .limit
        case "unauthorized": kind = .login
        // codex-cli 0.165 sends a 401 as `other`: "… unauthorized (401) …".
        case "other" where (message ?? "").lowercased().contains("401") || (message ?? "").lowercased().contains("unauthorized"):
            kind = .login
        case "http_connection_failed", "response_stream_connection_failed", "response_stream_disconnected",
             "response_too_many_failed_attempts":
            kind = .network
        default: kind = .api
        }
        let line = message.map { $0.split(whereSeparator: \.isNewline).first.map(String.init) ?? $0 }
        return CmdsCore.TurnError(kind: kind, line: line.map(TeamBoard.cut) ?? (code.isEmpty ? nil : code))
    }

    /// A turn refused at the usage limit (#227); nil for any other error. Only the error code is looked at, and only
    /// the reset time is taken from the message.
    private static func limitReached(in payload: Payload, date: Date?) -> Snapshot.LimitReached? {
        let error = payload.error?.value
        guard errorCode(error?.codex_error_info?.value ?? payload.codex_error_info?.value) == usageLimitExceededCode else {
            return nil
        }
        let message = error?.message?.value ?? payload.message?.value
        return .init(date: date, resetsAt: message.flatMap { limitReset(fromMessage: $0, eventDate: date ?? Date()) })
    }

    private static func limit(from window: Window, fallbackID: String, eventDate: Date?) -> UsageLimit? {
        guard let used = window.used_percent, used.isFinite else { return nil }
        let id: String
        switch window.window_minutes {
        case 300?: id = UsageLimit.fiveHour
        case 10080?: id = UsageLimit.sevenDay
        default: id = fallbackID
        }
        var resetsAt = window.resets_at.flatMap(FlexibleDate.date(epoch:))
        if resetsAt == nil, let seconds = window.resets_in_seconds, let eventDate {
            resetsAt = eventDate.addingTimeInterval(seconds)
        }
        return UsageLimit(id: id, usedPercent: used, resetsAt: resetsAt, windowMinutes: window.window_minutes)
    }

    // MARK: - Reset time of a reached limit

    /// The reset time in Codex's usage-limit message: `… try again at Dec 7th, 2026 11:05 PM.` (also without the
    /// year, the ordinal suffix or the date, `11:05 PM`) in `timeZone` (Codex formats it in the Mac's local time), or
    /// `… try again in 3 hours 20 minutes.` counted from `eventDate`. Nil when there is none or it is not understood.
    public static func limitReset(fromMessage message: String, eventDate: Date, timeZone: TimeZone = .current) -> Date? {
        let text = message.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ")
        if let range = text.range(of: relativeResetPrefix, options: .caseInsensitive) {
            return duration(in: String(text[range.upperBound...])).map { eventDate.addingTimeInterval($0) }
        }
        guard let range = text.range(of: absoluteResetPrefix, options: .caseInsensitive) else { return nil }
        return absoluteReset(resetText(String(text[range.upperBound...])), eventDate: eventDate, timeZone: timeZone)
    }

    /// `… try again in <duration>.`
    private static let relativeResetPrefix = "try again in "
    /// `… try again at <date>.`
    private static let absoluteResetPrefix = "try again at "
    /// `7th` → `7`.
    private static let ordinalSuffixPattern = #"(\d)(st|nd|rd|th)\b"#
    /// The forms of the date after `try again at`, tried in order, each with the part it leaves out (the year or the
    /// day: a date before the event is moved on by one of it); nil for a full date.
    private static let resetFormats: [(format: String, step: Calendar.Component?)] = [
        ("MMM d, yyyy h:mm a", nil), ("MMMM d, yyyy h:mm a", nil), ("MMM d yyyy h:mm a", nil),
        ("MMM d, h:mm a", .year), ("MMMM d, h:mm a", .year), ("MMM d h:mm a", .year), ("h:mm a", .day), ("HH:mm", .day),
    ]
    /// A date written without the year or the day is the next one at or after the event, with this much slack.
    private static let resetSlack: TimeInterval = 60

    /// The date after `try again at`: up to the end of the sentence (the first dot or line break; the date has none),
    /// without ordinal suffixes.
    private static func resetText(_ text: String) -> String {
        var value = text
        if let end = value.firstIndex(where: { $0 == "." || $0 == "\n" }) { value = String(value[..<end]) }
        value = value.replacingOccurrences(of: ordinalSuffixPattern, with: "$1", options: [.regularExpression, .caseInsensitive])
        return value.trimmingCharacters(in: .whitespaces)
    }

    /// `value` read with the first of `resetFormats` that fits, in `timeZone`. The parts not written are the event's
    /// day and 0 seconds; a date before the event (less `resetSlack`) is moved on by the part left out.
    private static func absoluteReset(_ value: String, eventDate: Date, timeZone: TimeZone) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = timeZone
        formatter.defaultDate = calendar.startOfDay(for: eventDate)
        let earliest = eventDate.addingTimeInterval(-resetSlack)
        for (format, step) in resetFormats {
            formatter.dateFormat = format
            guard var date = formatter.date(from: value) else { continue }
            if let step, date < earliest, let next = calendar.date(byAdding: step, value: 1, to: date) { date = next }
            return date
        }
        return nil
    }

    /// `3 hours 20 minutes`, `2 days`, `45 min`: a count and its unit.
    private static let durationPattern = #"(\d+)\s*(day|hour|hr|minute|min|second|sec)s?\b"#
    /// Seconds per unit of `durationPattern`.
    private static let durationUnitSeconds: [String: TimeInterval] = [
        "day": 86400, "hour": 3600, "hr": 3600, "minute": 60, "min": 60, "second": 1, "sec": 1,
    ]

    /// `3 hours 20 minutes`, `2 days`, `45 min` up to the end of the sentence → seconds; nil without any.
    private static func duration(in text: String) -> TimeInterval? {
        let sentence = text.split(separator: ".", maxSplits: 1).first.map(String.init) ?? text
        guard let regex = try? NSRegularExpression(pattern: durationPattern, options: .caseInsensitive) else { return nil }
        let ns = sentence as NSString
        var total: TimeInterval = 0
        var found = false
        for match in regex.matches(in: sentence, range: NSRange(location: 0, length: ns.length)) {
            guard let count = Double(ns.substring(with: match.range(at: 1))),
                  let unit = durationUnitSeconds[ns.substring(with: match.range(at: 2)).lowercased()] else { continue }
            total += count * unit
            found = true
        }
        return found ? total : nil
    }

    private static func contains(_ haystack: UnsafeRawBufferPointer, _ needle: [UInt8]) -> Bool {
        guard haystack.count >= needle.count, let base = haystack.baseAddress else { return false }
        return needle.withUnsafeBytes { n in memmem(base, haystack.count, n.baseAddress, n.count) != nil }
    }
}

/// Decides which Codex session file belongs to which pane.
///
/// A Codex process that writes its own session holds the rollout file open, which settles it. Codex TUIs that run
/// their sessions in the shared app-server daemon (`codex app-server`, the default since Codex 0.16x) hold no
/// file: the daemon does. Such a file is matched by the session's working directory (`session_meta.cwd`) and
/// time: it goes to the pane whose Codex started most recently before the session was created (a new session or
/// `/new`), else — for a resumed session — to the one that started most recently before its last write. Two Codex
/// panes in the same directory can still be confused when the older one starts a new session.
public enum CodexSessionMatcher {
    public struct Pane: Equatable, Sendable {
        public var paneID: String
        /// Start of the pane's Codex process.
        public var started: Date
        public var cwd: String?
        /// Rollout files the pane's Codex processes hold open.
        public var openFiles: [String]
        /// The session its Codex was started to go on with (`codex resume <id>`).
        public var resumed: String?

        public init(paneID: String, started: Date, cwd: String?, openFiles: [String] = [], resumed: String? = nil) {
            self.paneID = paneID
            self.started = started
            self.cwd = cwd
            self.openFiles = openFiles
            self.resumed = resumed
        }

        func isResuming(_ file: File) -> Bool {
            resumed != nil && CodexRollout.sessionID(fromPath: file.path)?.lowercased() == resumed
        }
    }

    public struct File: Equatable, Sendable {
        public var path: String
        /// From `session_meta`; nil when unknown (matches any directory).
        public var cwd: String?
        public var created: Date?
        public var modified: Date
        /// The file has a usage event (files without one are only taken when a pane holds them).
        public var hasUsage: Bool
        /// When its last turn was started.
        public var turnStarted: Date?

        public init(path: String, cwd: String?, created: Date?, modified: Date, hasUsage: Bool, turnStarted: Date? = nil) {
            self.path = path
            self.cwd = cwd
            self.created = created
            self.modified = modified
            self.hasUsage = hasUsage
            self.turnStarted = turnStarted
        }
    }

    /// Slack between a process start and the session it creates (clock granularity).
    static let startSlack: TimeInterval = 2

    /// - Parameters:
    ///   - panes: panes running a Codex session process.
    ///   - files: every known rollout file (held by a pane or by a daemon).
    /// - Returns: rollout path per pane ID.
    public static func match(panes: [Pane], files: [File]) -> [String: String] {
        let byPath = Dictionary(files.map { ($0.path, $0) }) { first, _ in first }
        var result: [String: String] = [:]
        var claimed = Set<String>()
        // Files a pane holds itself: the newest one with usage, else the newest.
        for pane in panes {
            let held = pane.openFiles.compactMap { byPath[$0] }
            claimed.formUnion(held.map(\.path))
            let pick = held.filter(\.hasUsage).max { $0.modified < $1.modified } ?? held.max { $0.modified < $1.modified }
            if let pick { result[pane.paneID] = pick.path }
        }
        let open = panes.filter { result[$0.paneID] == nil }
        guard !open.isEmpty else { return result }
        var owned: [String: [File]] = [:]
        for file in files where file.hasUsage && !claimed.contains(file.path) {
            // A session named in a command is that pane's, whatever the folders, and no other's (#593).
            let resuming = panes.filter { $0.isResuming(file) }
            let owners = resuming.isEmpty ? open.filter { sameDirectory($0.cwd, file.cwd) } : resuming.filter { result[$0.paneID] == nil }
            let created = file.created ?? file.modified
            let owner = owners.filter { $0.started <= created.addingTimeInterval(startSlack) }.max { $0.started < $1.started }
                ?? owners.filter { $0.started <= file.modified || $0.isResuming(file) }.max { $0.started < $1.started }
            if let owner { owned[owner.paneID, default: []].append(file) }
        }
        for (paneID, candidates) in owned {
            if let newest = candidates.max(by: { $0.modified < $1.modified }) { result[paneID] = newest.path }
        }
        return result
    }

    /// Same path, ignoring `/private` (`/tmp` vs `/private/tmp`); nil matches anything.
    public static func sameDirectory(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b else { return true }
        return normalize(a) == normalize(b)
    }

    private static func normalize(_ path: String) -> String {
        var path = (path as NSString).standardizingPath
        if path.hasPrefix("/private/") { path.removeFirst("/private".count) }
        return path
    }
}

/// Panes whose Codex session is only guessed (#593): a daemon writes the session files, and another Codex runs in the same folder, in a
/// pane or in another app. A wrong guess does little harm in the usage line; in a chat the person would read one conversation and write
/// into another, so the chat shows none there. The doubt stays while that Codex runs, also once the other one has ended: the daemon
/// can still hold the other's file. Another one seen only once leaves none behind: a `codex exec` holds no file for a moment as it
/// starts and ends.
public struct CodexSessionDoubt: Sendable {
    /// The start of the Codex a pane is in doubt for (a new one there begins without it), and how often the other was seen, up to 2.
    private var doubted: [String: (started: Date, seen: Int)] = [:]

    public init() {}

    /// A file matched to a Codex only because it was written after that Codex began, although all its turns are older: the daemon goes on
    /// with the turn of a Codex that was closed (seen, #593), or the session was picked in `/resume` and has no message yet. Not so for
    /// the session the command names.
    public static func isOlder(_ file: CodexSessionMatcher.File, than pane: CodexSessionMatcher.Pane) -> Bool {
        guard pane.openFiles.isEmpty, (file.created ?? file.modified) < pane.started.addingTimeInterval(-CodexSessionMatcher.startSlack) else { return false }
        if pane.isResuming(file) { return false }
        return file.turnStarted.map { $0 < pane.started } ?? true
    }

    /// - Parameters:
    ///   - panes: panes running a Codex session process.
    ///   - outside: the folders of Codex sessions in no pane that hold no file of their own.
    ///   - daemon: a daemon that can hold session files runs.
    /// - Returns: the panes in doubt.
    public mutating func update(panes: [CodexSessionMatcher.Pane], outside: [String] = [], daemon: Bool) -> Set<String> {
        var now: [String: (started: Date, seen: Int)] = [:]
        // A Codex that holds its own file is known by it.
        let guessed = panes.filter(\.openFiles.isEmpty)
        for pane in guessed {
            let shared = daemon && (guessed.contains { $0.paneID != pane.paneID && CodexSessionMatcher.sameDirectory($0.cwd, pane.cwd) }
                || outside.contains { CodexSessionMatcher.sameDirectory($0, pane.cwd) })
            let before = doubted[pane.paneID].flatMap { $0.started == pane.started ? $0.seen : nil } ?? 0
            if shared || before >= 2 { now[pane.paneID] = (pane.started, min(before + (shared ? 1 : 0), 2)) }
        }
        doubted = now
        return Set(now.keys)
    }
}

/// Recognises agent processes from their executable path and arguments (`KERN_PROCARGS2`).
public enum AgentProcessClassifier {
    public enum CodexRole: Equatable, Sendable {
        /// An interactive or `exec`/`review` session.
        case session
        /// A shared server that runs sessions for clients (`codex app-server` daemon, MCP server).
        case service
        /// Any other subcommand (login, features…).
        case utility
    }

    /// Claude Code (native build in `…/claude/versions/<v>`, `claude` launcher or the npm package), Codex or Antigravity
    /// (`agy`).
    public static func agent(executablePath: String, arguments: [String]) -> AgentKind? {
        let executable = (executablePath as NSString).lastPathComponent
        let first = arguments.first.map { ($0 as NSString).lastPathComponent } ?? ""
        // Script run by an interpreter (npm installs: `node …/bin/codex`).
        let script = arguments.dropFirst().first ?? ""
        let scriptName = (script as NSString).lastPathComponent
        if executable == "codex" || first == "codex" || scriptName == "codex" || scriptName == "codex.js"
            || script.contains("@openai/codex/") {
            return .codex
        }
        if executable == "agy" || first == "agy" { return .antigravity }
        if executable == "claude" || first == "claude" || executablePath.contains("/claude/versions/")
            || scriptName == "claude" || script.contains("@anthropic-ai/claude-code/") {
            return .claude
        }
        return nil
    }

    /// The agent whose own program `executablePath` is, whatever its arguments: the native Claude Code and Antigravity.
    /// Saves reading the arguments (#1155). nil: they decide (an interpreter running a script, Codex and its roles).
    public static func agent(ownProgram executablePath: String) -> AgentKind? {
        if executablePath.contains("/claude/versions/") || executablePath.hasSuffix("/claude") { return .claude }
        return executablePath.hasSuffix("/agy") ? .antigravity : nil
    }

    /// Agent CLIs cmds has no other evidence for, by executable or script name, with the name the team board shows
    /// (#839, #841). One row per CLI; `agent(executablePath:arguments:)` is asked first.
    public static let otherAgents: [(names: Set<String>, display: String)] = [
        (["gemini"], "Gemini CLI"),
        (["aider"], "Aider"),
        (["opencode"], "opencode"),
        (["cursor-agent"], "Cursor Agent"),
        (["amp"], "Amp"),
        (["goose"], "Goose"),
        (["qwen"], "Qwen Code"),
    ]

    /// The display name of another agent CLI the process runs (`gemini`, or `node …/bin/gemini`), else nil.
    public static func otherAgentName(executablePath: String, arguments: [String]) -> String? {
        guard agent(executablePath: executablePath, arguments: arguments) == nil else { return nil }
        let executable = (executablePath as NSString).lastPathComponent
        let first = arguments.first.map { ($0 as NSString).lastPathComponent } ?? ""
        let scriptName = ((arguments.dropFirst().first ?? "") as NSString).lastPathComponent
        let script = scriptName.hasSuffix(".js") ? String(scriptName.dropLast(3)) : scriptName
        for row in otherAgents where row.names.contains(executable) || row.names.contains(first) || row.names.contains(script) {
            return row.display
        }
        return nil
    }

    private static let serviceCommands: Set<String> = ["app-server", "exec-server", "mcp-server"]
    private static let utilityCommands: Set<String> = [
        "login", "logout", "mcp", "completion", "sandbox", "debug", "features", "doctor", "update", "app",
        "remote-control", "cloud", "apply", "a", "plugin", "agents", "archive", "unarchive", "delete",
        "migrate-rollouts", "queue", "help", "--version", "-V", "--help", "-h",
    ]

    /// The session in `codex … resume … <id>`, from the whole command.
    public static func codexResumed(command: String) -> String? {
        let words = command.split(separator: " ")
        guard let resume = words.firstIndex(of: "resume") else { return nil }
        return words[words.index(after: resume)...].first { UUID(uuidString: String($0)) != nil }.map { $0.lowercased() }
    }

    public static func codexRole(arguments: [String]) -> CodexRole {
        var rest = Array(arguments.dropFirst())
        if let script = rest.first, script.hasSuffix(".js") || script.hasSuffix("/codex") { rest.removeFirst() } // node wrapper
        if rest.contains(where: serviceCommands.contains) { return .service }
        if let command = rest.first(where: { !$0.hasPrefix("-") || ["--version", "-V", "--help", "-h"].contains($0) }),
           utilityCommands.contains(command) {
            return .utility
        }
        return .session
    }

    private static let antigravityCommands: Set<String> = [
        "acp", "agent", "agents", "changelog", "conversations", "help", "install", "login", "logout", "mcp", "mic-serve",
        "models", "plugin", "plugins", "remote-control", "update", "usage",
    ]

    /// `agy` runs its interactive UI (which runs the status line), not print mode (`-p`, `--print`, `--prompt`), a
    /// subcommand (`agy login`, `agy acp`, …) or help/version (#595). `arguments` as for `agent` (argv[0] first).
    public static func antigravityInteractive(arguments: [String]) -> Bool {
        for argument in arguments.dropFirst() {
            let flag = argument.split(separator: "=", maxSplits: 1).first.map(String.init) ?? argument
            if ["-p", "--print", "--prompt", "-h", "--help", "-v", "--version"].contains(flag) { return false }
        }
        if let first = arguments.dropFirst().first, !first.hasPrefix("-"), antigravityCommands.contains(first) { return false }
        return true
    }

    /// Shells and wrappers between an agent and the hooks it runs.
    public static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "fish", "ksh", "tcsh", "csh", "env", "timeout", "nice", "nohup"]
}

/// Parses a `KERN_PROCARGS2` buffer: argc, executable path, argv, environment.
public enum ProcessArguments {
    /// - Parameters:
    ///   - buffer: the sysctl result.
    ///   - maxArguments: argv entries to return (the rest is skipped).
    ///   - environmentNames: variables to pick from the environment.
    public static func parse(_ buffer: UnsafeRawBufferPointer, maxArguments: Int = 6,
                             environmentNames: [String] = []) -> (executable: String, arguments: [String], environment: [String: String])? {
        let size = buffer.count
        guard size > MemoryLayout<Int32>.size else { return nil }
        let bytes = buffer.bindMemory(to: UInt8.self)
        let argc = Int(buffer.loadUnaligned(as: Int32.self))
        var index = MemoryLayout<Int32>.size
        func string(from start: Int, to end: Int) -> String {
            String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<end]), as: UTF8.self)
        }
        let executableStart = index
        while index < size, bytes[index] != 0 { index += 1 }
        let executable = string(from: executableStart, to: index)
        while index < size, bytes[index] == 0 { index += 1 }
        var arguments: [String] = []
        var skipped = 0
        while index < size, skipped < argc {
            let start = index
            while index < size, bytes[index] != 0 { index += 1 }
            if arguments.count < maxArguments { arguments.append(string(from: start, to: index)) }
            index += 1
            skipped += 1
        }
        var environment: [String: String] = [:]
        guard !environmentNames.isEmpty else { return (executable, arguments, environment) }
        let prefixes = environmentNames.map { (name: $0, bytes: Array(($0 + "=").utf8)) }
        while index < size, bytes[index] != 0, environment.count < prefixes.count {
            let start = index
            while index < size, bytes[index] != 0 { index += 1 }
            for prefix in prefixes where environment[prefix.name] == nil && index - start > prefix.bytes.count
                && prefix.bytes.indices.allSatisfy({ bytes[start + $0] == prefix.bytes[$0] }) {
                environment[prefix.name] = string(from: start + prefix.bytes.count, to: index)
            }
            index += 1
        }
        return (executable, arguments, environment)
    }
}
