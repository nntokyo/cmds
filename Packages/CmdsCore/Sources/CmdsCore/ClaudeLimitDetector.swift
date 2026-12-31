import Foundation

/// A usage or rate limit Claude Code reported in a pane (`ClaudeLimitDetector`).
public struct ClaudeLimitHit: Equatable, Sendable {
    public var kind: ClaudeLimitKind
    /// From the message; nil when it had no (readable) time.
    public var resetsAt: Date?
    /// The line as shown (glyphs and box characters trimmed).
    public var line: String

    public init(kind: ClaudeLimitKind, resetsAt: Date?, line: String) {
        self.kind = kind
        self.resetsAt = resetsAt
        self.line = line
    }

    /// The limit to record for the account; without a reset time it is estimated (`fallbackDuration`).
    public func limit(now: Date = Date()) -> ClaudeAccountLimit {
        if let resetsAt, resetsAt > now {
            return ClaudeAccountLimit(kind: kind, resetsAt: resetsAt, estimated: false, detectedAt: now, message: line)
        }
        // Just over: a moment, for a clock that differs. Not the hours of a message that names no time.
        let reset = now.addingTimeInterval(resetsAt == nil ? ClaudeLimitDetector.fallbackDuration(kind) : 300)
        return ClaudeAccountLimit(kind: kind, resetsAt: reset, estimated: true, detectedAt: now, message: line)
    }
}

extension ClaudeLimitHit {
    /// Whether this is the message of `limit`, or tells its reset (the status line may have recorded it instead).
    public func shows(_ limit: ClaudeAccountLimit) -> Bool {
        if let message = limit.message, message == String(line.prefix(ClaudeAccountLimit.maxMessageLength)) { return true }
        guard let resetsAt, !limit.estimated else { return false }
        return abs(resetsAt.timeIntervalSince(limit.resetsAt)) <= 60
    }
}

/// Recognises Claude Code's limit messages on a pane's screen and in its status-line limits.
///
/// Screen lines (the last `scannedLines` non-empty lines, newest first) must *start* with the message, after the
/// glyphs Claude Code puts in front (`⎿`, `⏺`, `●`, `│`, `>`), so a file or diff that merely contains the words does not
/// count:
/// - usage limit: `You've hit your limit · resets 3pm (Asia/Tokyo)`, `You've hit your weekly limit · resets Nov 7,
///   9am`, `5-hour limit reached ∙ resets 3pm`, `Claude usage limit reached. Your limit will reset at 3pm
///   (America/New_York).`, `Claude AI usage limit reached|1760000000`, `Usage limit reached · continuing
///   automatically at 4:50pm · esc to cancel` (Claude Code 2.1.3xx, which then continues by itself);
/// - rate limit: `API Error: 429 {"type":"error","error":{"type":"rate_limit_error",…}}`, `API Error: Rate limit
///   reached`, `Request rejected (429)`.
/// Warnings such as `Approaching usage limit · resets at 10pm` or `You've used 90% of your weekly limit` are not hits.
/// `Usage limit reset · Continuing automatically` ends the limit: the messages above it are over.
public enum ClaudeLimitDetector {
    public static let scannedLines = 40
    /// Claude Code's usage window: a usage limit without a reset time lasts this long.
    public static let sessionWindow: TimeInterval = 5 * 3600
    /// A rate limit without a reset time lasts this long.
    public static let rateLimitWait: TimeInterval = 15 * 60

    /// How long an account counts as limited when the message had no reset time.
    public static func fallbackDuration(_ kind: ClaudeLimitKind) -> TimeInterval {
        switch kind {
        case .usageLimit: return sessionWindow
        case .rateLimit: return rateLimitWait
        }
    }

    /// The newest limit message on `screen` (rows joined by "\n") whose line is not in `ignoring`, or nil. With a
    /// `memo` (one per pane), rows seen in its last screen are not cleaned and matched again.
    public static func detect(screen: String, now: Date = Date(), timeZone: TimeZone = .current,
                              ignoring: Set<String> = [], memo: ClaudeLimitLineMemo? = nil) -> ClaudeLimitHit? {
        guard mayHaveLimit(screen) else { return nil }
        let recent = lastLines(screen, memo: memo)
        for index in recent.indices.reversed() {
            let scanned = recent[index]
            if scanned.resetNotice { return nil }
            guard !ignoring.contains(scanned.text), let kind = scanned.kind else { continue }
            let line = scanned.text
            // A long message may wrap: the reset time can be on the next row.
            // A time zone cut by the wrap (`(America/Ne` / `w_York).`) continues on the next row without a space.
            var reset = resetDate(in: line, now: now, timeZone: timeZone)
            if reset == nil, recent.indices.contains(index + 1) {
                let next = recent[index + 1].text
                reset = resetDate(in: line + next, now: now, timeZone: timeZone)
                    ?? resetDate(in: line + " " + next, now: now, timeZone: timeZone)
            }
            // A zone that cannot be read even so: the Mac's zone is the best guess left.
            if reset == nil { reset = resetDate(in: line, now: now, timeZone: timeZone, unreadableZone: .useDefault) }
            // Over, and still on the screen (an hour: clocks differ). The messages above it are older still.
            if let reset, reset < now.addingTimeInterval(-3600) { return nil }
            return ClaudeLimitHit(kind: kind, resetsAt: reset, line: line)
        }
        return nil
    }

    /// Every limit message line on `screen` (as `ClaudeLimitHit.line`), e.g. the ones a resumed session shows again.
    public static func hitLines(screen: String, memo: ClaudeLimitLineMemo? = nil) -> Set<String> {
        guard mayHaveLimit(screen) else { return [] }
        return Set(lastLines(screen, memo: memo).filter { $0.kind != nil }.map(\.text))
    }

    /// How often each limit message line is on `screen` (`SeenLimitLines.look`).
    public static func hitCounts(screen: String, memo: ClaudeLimitLineMemo? = nil) -> [String: Int] {
        guard mayHaveLimit(screen) else { return [:] }
        return lastLines(screen, memo: memo).filter { $0.kind != nil }.reduce(into: [:]) { $0[$1.text, default: 0] += 1 }
    }

    /// The screen text `detect` and `hitLines` are to read (#1179): `quick` when that gives the same answers, else
    /// `exact()`.
    /// `quick` is the viewport of `rows` rows read in one go, cheaper than row by row; libghostty joins soft-wrapped rows
    /// in such a read and drops the blank rows at the end. With exactly `rows` lines it has neither (each row adds at most
    /// one line break), so its lines are the rows. Otherwise each row's text is still in it unchanged (a joined row
    /// can at most gain leading spaces, which `clean` drops), so without "limit" / "429" in it no row has them and
    /// nothing can be found on the screen.
    public static func screenToScan(quick: String, rows: Int, exact: () -> String) -> String {
        if !mayHaveLimit(quick) || lineCount(quick) == rows { return quick }
        return exact()
    }

    /// Line breaks + 1.
    static func lineCount(_ text: String) -> Int {
        var text = text
        return text.withUTF8 { bytes in bytes.reduce(1) { $1 == 0x0A ? $0 + 1 : $0 } }
    }

    /// Whether any line could be a limit message or the reset notice: each has "limit" or "429" in it (#689). One
    /// pass over the screen instead of cleaning and matching every line, which cmds does for every Claude Code pane
    /// every 2 seconds on the main thread.
    /// A scan of the UTF-8 bytes: about 150 times faster than Foundation's case-insensitive search on a full screen.
    static func mayHaveLimit(_ screen: String) -> Bool {
        var screen = screen
        return screen.withUTF8 { bytes -> Bool in
            let count = bytes.count
            var index = 0
            while index + 2 < count {
                let byte = bytes[index]
                // "limit" in any case (ASCII: OR 0x20 lowers a letter), or "429".
                if byte | 0x20 == 0x6C, index + 4 < count, bytes[index + 1] | 0x20 == 0x69, bytes[index + 2] | 0x20 == 0x6D,
                   bytes[index + 3] | 0x20 == 0x69, bytes[index + 4] | 0x20 == 0x74 { return true }
                if byte == 0x34, bytes[index + 1] == 0x32, bytes[index + 2] == 0x39 { return true }
                index += 1
            }
            return false
        }
    }

    /// A screen line, cleaned, and what the patterns make of it.
    struct ScannedLine: Equatable {
        var text: String
        var kind: ClaudeLimitKind?
        var resetNotice: Bool

        /// The reset notice and every limit message have "limit" or "429" in them: other lines skip the patterns
        /// (#1179; matching every line took about 2 ms per screen that mentions a limit anywhere).
        init(row: String) {
            text = ClaudeLimitDetector.clean(row)
            let mayBe = ClaudeLimitDetector.mayHaveLimit(text)
            kind = mayBe ? ClaudeLimitDetector.kind(of: text) : nil
            resetNotice = mayBe && ClaudeLimitDetector.isResetNotice(text)
        }
    }

    /// The last `scannedLines` non-empty lines, cleaned and matched; the rows above them are left alone, and rows the
    /// `memo` has from the last screen are taken from it (#1179).
    static func lastLines(_ screen: String, memo: ClaudeLimitLineMemo? = nil) -> ArraySlice<ScannedLine> {
        var lines: [ScannedLine] = []
        lines.reserveCapacity(scannedLines)
        var seen: [String: ScannedLine] = [:]
        for row in screen.components(separatedBy: "\n").reversed() {
            let line = memo?.rows[row] ?? ScannedLine(row: row)
            if memo != nil { seen[row] = line }
            guard !line.text.isEmpty else { continue }
            lines.append(line)
            if lines.count == scannedLines { break }
        }
        memo?.rows = seen
        return ArraySlice(lines.reversed())
    }

    /// A status-line window (5-hour, 7-day, spend) at 100 %: the account is limited until the latest such reset.
    public static func hit(fromLimits limits: [UsageLimit], now: Date = Date()) -> ClaudeLimitHit? {
        let full = limits.filter { $0.usedPercent >= 100 && ($0.resetsAt.map { $0 > now } ?? true) }
        guard !full.isEmpty else { return nil }
        let reset = full.compactMap(\.resetsAt).max()
        let names = full.map(\.id).joined(separator: ", ")
        return ClaudeLimitHit(kind: .usageLimit, resetsAt: reset, line: "status line: \(names) at 100%")
    }

    // MARK: Lines

    /// Without leading glyphs / box drawing and surrounding spaces; typographic apostrophes made plain.
    private static let glyphs = CharacterSet(charactersIn: "⎿⏺●○•·✻✳✽│┃|>❯ \t\u{00A0}")
    private static let edges = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "│┃"))

    static func clean(_ line: String) -> String {
        var text = line.replacingOccurrences(of: "’", with: "'")
        while let first = text.unicodeScalars.first, glyphs.contains(first) { text.unicodeScalars.removeFirst() }
        text = text.trimmingCharacters(in: edges)
        return text
    }

    /// `<window> limit reached` (`5-hour`, `weekly`, `Opus weekly`…), but not a limit of the conversation itself
    /// (`Context limit reached · /compact or /clear to continue`, output or token limits), which no account switch helps.
    private static let usagePattern = regex(
        #"^(?:error:\s*)?(?:you've (?:hit|reached) your\b.*\blimit\b|claude(?: ai)? usage limit reached|(?:(?!(?:context|conversation|output|tokens?|length|size)\b)[a-z0-9-]+ ){0,3}limit reached\b)"#)
    private static let ratePattern = regex(
        #"^(?:(?:api )?error\b.*(?:\b429\b|rate_limit_error|rate limit)|(?:api error: )?rate limit (?:reached|exceeded)|request rejected \(429\))"#)
    private static let warningWords = ["approaching", "you've used", "% of your", "will be reached"]

    /// Claude Code says the limit has reset (and continues by itself): `Usage limit reset · Continuing automatically`.
    static func isResetNotice(_ line: String) -> Bool {
        line.lowercased().hasPrefix("usage limit reset")
    }

    static func kind(of line: String) -> ClaudeLimitKind? {
        let lower = line.lowercased()
        guard !warningWords.contains(where: lower.contains) else { return nil }
        let range = NSRange(lower.startIndex..., in: lower)
        // Rate limit first: "Rate limit reached" also has the shape of "<window> limit reached".
        if ratePattern.firstMatch(in: lower, range: range) != nil { return .rateLimit }
        if usagePattern.firstMatch(in: lower, range: range) != nil { return .usageLimit }
        return nil
    }

    // MARK: Reset times

    private static let epochPattern = regex(#"limit reached\|(\d{10,13})\b"#)
    private static let relativePattern = regex(
        #"\breset(?:s)?\s+in\s+(?:(\d{1,3})\s*(?:h|hr|hrs|hours?)\b)?\s*(?:(\d{1,4})\s*(?:m|min|mins|minutes?)\b)?"#)
    private static let absolutePattern = regex(
        #"(?:\breset(?:s)?(?:\s+at)?|\bcontinuing automatically at)[\s:]+(?:(mon|tue|wed|thu|fri|sat|sun)[a-z]*\.?,?\s+)?(?:(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.?\s+(\d{1,2})(?:st|nd|rd|th)?(?:,?\s+(20\d{2}))?,?\s+(?:at\s+)?)?(\d{1,2})(?::(\d{2}))?\s*(am|pm|a\.m\.|p\.m\.)?(?:\s*\(([A-Za-z_]+(?:/[A-Za-z0-9_+\-]+){0,2})\)|\s*(\([^)]*$))?"#)

    /// What `resetDate` does with a time zone it cannot read (cut off at the end of the text, or not known).
    enum UnreadableZone {
        /// No date: the caller tries again with the next row joined.
        case giveUp
        /// The time in the given `timeZone`.
        case useDefault
    }

    /// The reset time in a limit message: `…|<epoch>`, `resets in 2h 5m`, or a clock time (after `resets` / `reset at` /
    /// `continuing automatically at`) with an optional weekday or
    /// month, day and year and an optional `(Area/City)` time zone (else `timeZone`). Clock times are the next one after `now`.
    /// A zone cut off at the end of `text` or not known: nil (`.giveUp`, the caller joins the next row), or read in
    /// `timeZone` (`.useDefault`).
    static func resetDate(in text: String, now: Date, timeZone: TimeZone,
                          unreadableZone: UnreadableZone = .giveUp) -> Date? {
        let range = NSRange(text.startIndex..., in: text)
        if let match = epochPattern.firstMatch(in: text, range: range), let raw = group(match, 1, in: text),
           let number = Double(raw) {
            return FlexibleDate.date(epoch: number)
        }
        if let match = relativePattern.firstMatch(in: text, range: range) {
            let hours = group(match, 1, in: text).flatMap(Int.init)
            let minutes = group(match, 2, in: text).flatMap(Int.init)
            if hours != nil || minutes != nil {
                return now.addingTimeInterval(TimeInterval((hours ?? 0) * 3600 + (minutes ?? 0) * 60))
            }
        }
        guard let match = absolutePattern.firstMatch(in: text, range: range),
              var hour = group(match, 5, in: text).flatMap(Int.init) else { return nil }
        let minute = group(match, 6, in: text).flatMap(Int.init)
        let meridiem = group(match, 7, in: text)?.lowercased().replacingOccurrences(of: ".", with: "")
        // A bare number ("resets 3") is not a time.
        guard meridiem != nil || minute != nil, (0...59).contains(minute ?? 0) else { return nil }
        if let meridiem {
            guard (1...12).contains(hour) else { return nil }
            hour = hour % 12 + (meridiem == "pm" ? 12 : 0)
        } else {
            guard (0...23).contains(hour) else { return nil }
        }
        var calendar = Calendar(identifier: .gregorian)
        let zoneName = group(match, 8, in: text)
        let zone = zoneName.flatMap(TimeZone.init(identifier:))
        if unreadableZone == .giveUp, (zoneName != nil && zone == nil) || group(match, 9, in: text) != nil { return nil }
        calendar.timeZone = zone ?? timeZone
        let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        if let monthName = group(match, 2, in: text)?.lowercased().prefix(3), let month = months.firstIndex(of: String(monthName)),
           let day = group(match, 3, in: text).flatMap(Int.init), (1...31).contains(day) {
            let year = calendar.component(.year, from: now)
            // Claude Code names the year when it is not this one ("Jan 4, 2027 at 5am"). Without it, the nearest: "Dec 31" still on
            // the screen on January 2 is over, not a year ahead.
            let years = group(match, 4, in: text).flatMap(Int.init).map { [$0] } ?? [year - 1, year, year + 1]
            return years.compactMap { calendar.date(from: DateComponents(year: $0, month: month + 1, day: day, hour: hour, minute: minute ?? 0)) }
                .min { abs($0.timeIntervalSince(now)) < abs($1.timeIntervalSince(now)) }
        }
        let time = DateComponents(hour: hour, minute: minute ?? 0, second: 0)
        if let weekdayName = group(match, 1, in: text)?.lowercased().prefix(3) {
            let weekdays = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]
            guard let weekday = weekdays.firstIndex(of: String(weekdayName)) else { return nil }
            var parts = time
            parts.weekday = weekday + 1
            return calendar.nextDate(after: now, matching: parts, matchingPolicy: .nextTime)
        }
        return calendar.nextDate(after: now, matching: time, matchingPolicy: .nextTime)
    }

    private static func group(_ match: NSTextCheckingResult, _ index: Int, in text: String) -> String? {
        let range = match.range(at: index)
        guard range.location != NSNotFound, let swiftRange = Range(range, in: text) else { return nil }
        return String(text[swiftRange])
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }
}

/// The rows of a pane's last screen as `ClaudeLimitDetector` cleaned and matched them (#1179). An agent at work changes
/// its screen every scan, but most rows stay as they were: only new rows are cleaned and matched. Holds the rows of
/// one screen; not thread-safe.
public final class ClaudeLimitLineMemo {
    var rows: [String: ClaudeLimitDetector.ScannedLine] = [:]

    public init() {}
}
