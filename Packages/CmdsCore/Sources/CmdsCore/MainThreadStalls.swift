import Foundation

/// Short stalls of the main thread, which a person feels while typing (#1353): what counts, and what is written about one. The
/// app's `HangWatchdog` measures them in release builds too. Longer hangs: `HangWatchdogPolicy`.
///
/// Nothing of the screen, no path, title or command can get into the record: the name of the work is a `StaticString`, written
/// in the code, and the rest are numbers.
public enum MainThreadStalls {
    /// From here on a stall gets a line in `hangs.log`.
    public static let recordAfter: TimeInterval = 0.5
    /// From here on it is also counted as a long one.
    public static let longAfter: TimeInterval = 2
    /// From here on a sample is taken, while it lasts.
    public static let sampleAfter: TimeInterval = 5
    /// `hangs.log` is cut to about three quarters of this when it is larger; the oldest lines go.
    public static let maxLogBytes = 1_000_000

    public struct Stall: Sendable {
        public var duration: TimeInterval
        /// The part of the work that took longest by itself; nil when no named part did.
        public var work: StaticString?

        public init(duration: TimeInterval, work: StaticString?) {
            self.duration = duration
            self.work = work
        }
    }

    /// Times the passes of the main run loop and the named work in them. Used on the main thread only; times are nanoseconds of a
    /// clock that stops while the Mac sleeps.
    public struct Clock: Sendable {
        private struct Part { var work: StaticString; var start: UInt64; var inner: UInt64 }

        private var passStart: UInt64?
        private var parts: [Part] = []
        private var longest: (work: StaticString, time: UInt64)?

        public init() {}

        /// The run loop woke, or goes round once more: the pass before is over, a new one begins.
        public mutating func begin(at now: UInt64) -> Stall? {
            let ended = end(at: now)
            passStart = now
            // Work that itself runs the run loop (a dialog) goes on: only its time in this pass counts.
            for index in parts.indices { parts[index].start = now; parts[index].inner = 0 }
            return ended
        }

        /// The run loop waits for something to do. The stall that ended with it, if it was one.
        public mutating func end(at now: UInt64) -> Stall? {
            defer { passStart = nil; longest = nil }
            guard let passStart, now > passStart else { return nil }
            let duration = Double(now - passStart) / 1e9
            guard duration >= recordAfter else { return nil }
            var inner: UInt64 = 0
            for part in parts.reversed() { // still going on
                let whole = now - min(now, part.start)
                note(part.work, own: whole - min(whole, part.inner + inner))
                inner = whole
            }
            // Named only when it explains the stall.
            let work = longest.flatMap { Double($0.time) / 1e9 >= duration / 2 ? $0.work : nil }
            return Stall(duration: duration, work: work)
        }

        public mutating func workBegan(_ work: StaticString, at now: UInt64) { parts.append(Part(work: work, start: now, inner: 0)) }

        public mutating func workEnded(at now: UInt64) {
            guard let part = parts.popLast() else { return }
            let whole = now > part.start ? now - part.start : 0
            if !parts.isEmpty { parts[parts.count - 1].inner += whole }
            note(part.work, own: whole - min(whole, part.inner))
        }

        private mutating func note(_ work: StaticString, own: UInt64) {
            if own > longest?.time ?? 0 { longest = (work, own) }
        }

        /// A dialog of cmds' own waited for a person until now: no stall. What goes on after it is timed from here.
        public mutating func waitedForPerson(until now: UInt64) {
            passStart = now
            longest = nil
            for index in parts.indices { parts[index].start = now; parts[index].inner = 0 }
        }
    }

    /// What is beside a stall or an hour: whether cmds was in front, how many agents ran, how busy the Mac was.
    public struct Surroundings: Equatable, Sendable {
        public var inFront: Bool
        public var agents: Int
        /// Average load of the last minute.
        public var load: Double

        public init(inFront: Bool, agents: Int, load: Double) {
            self.inFront = inFront
            self.agents = agents
            self.load = load
        }

        var text: String { "agents \(agents)\tload \(String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), load))" }
    }

    /// A line of `hangs.log`: `2026-12-26T16:20:01+09:00⇥0.6 s⇥session.save⇥front⇥agents 12⇥load 5.1`.
    public static func logLine(_ stall: Stall, startedAt: Date, _ around: Surroundings) -> String {
        let length = String(format: "%.1f s", locale: Locale(identifier: "en_US_POSIX"), stall.duration)
        return "\(time(startedAt))\t\(length)\t\(stall.work.map { "\($0)" } ?? "-")\t\(around.inFront ? "front" : "behind")\t\(around.text)\n"
    }

    static func time(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        return formatter.string(from: date)
    }

    /// The stalls of an hour while cmds was in front, so versions can be compared.
    public struct Hour: Equatable, Sendable {
        public let start: Date
        public private(set) var inFront: TimeInterval = 0
        public private(set) var short = 0
        public private(set) var long = 0
        public private(set) var longest: TimeInterval = 0

        public init(at now: Date) { start = Date(timeIntervalSinceReferenceDate: (now.timeIntervalSinceReferenceDate / 3600).rounded(.down) * 3600) }

        public func isOver(at now: Date) -> Bool { now < start || now.timeIntervalSince(start) >= 3600 }

        public mutating func add(front seconds: TimeInterval) { inFront += max(0, seconds) }

        public mutating func add(_ stall: Stall, inFront: Bool) {
            guard inFront else { return }
            short += 1
            if stall.duration >= longAfter { long += 1 }
            longest = max(longest, stall.duration)
        }

        /// nil when cmds was not in front in it.
        public func logLine(_ around: Surroundings) -> String? {
            guard inFront >= 1 else { return nil }
            let longest = String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), longest)
            return "\(time(start))\thour\tfront \(Int(inFront.rounded())) s\tstalls \(short)\tof 2 s and more \(long)\tlongest \(longest) s\t\(around.text)\n"
        }
    }

    /// The log without its oldest lines, once it is too large; nil: it stays as it is.
    public static func trimmed(_ log: Data, max limit: Int = maxLogBytes) -> Data? {
        guard log.count > limit else { return nil }
        let tail = log.suffix(limit * 3 / 4)
        guard let lineEnd = tail.firstIndex(of: UInt8(ascii: "\n")) else { return Data() }
        return Data(tail[tail.index(after: lineEnd)...])
    }

    /// The name of a socket method's work: its family, or the method itself for panes, from these lists. What a client sends
    /// may hold anything.
    public static func apiWork(_ method: String) -> StaticString {
        switch method.prefix(while: { $0 != "." }) {
        case "account": "api.account"
        case "agent": "api.agent"
        case "app": "api.app"
        case "browser": "api.browser"
        case "files": "api.files"
        case "pane": paneWork(method)
        case "project": "api.project"
        case "remote": "api.remote"
        case "schedule": "api.schedule"
        case "shortcuts": "api.shortcuts"
        case "sidebar": "api.sidebar"
        case "skills": "api.skills"
        case "state": "api.state"
        case "sync": "api.sync"
        case "system": "api.system"
        case "team": "api.team"
        case "view": "api.view"
        case "workspace": "api.workspace"
        default: "api"
        }
    }

    /// Requests about panes were most of the named stalls recorded on a busy Mac (#1155), so each has its own name: the `pane.`
    /// methods of `APIServer`. One that is not in this list is only `api.pane`.
    private static func paneWork(_ method: String) -> StaticString {
        switch method {
        case "pane.close": "api.pane.close"
        case "pane.export": "api.pane.export"
        case "pane.focus": "api.pane.focus"
        case "pane.list": "api.pane.list"
        case "pane.move": "api.pane.move"
        case "pane.new_tab": "api.pane.new_tab"
        case "pane.open_file": "api.pane.open_file"
        case "pane.read_text": "api.pane.read_text"
        case "pane.reconnect": "api.pane.reconnect"
        case "pane.send_text": "api.pane.send_text"
        case "pane.split": "api.pane.split"
        case "pane.swap": "api.pane.swap"
        case "pane.tag": "api.pane.tag"
        case "pane.wait_command": "api.pane.wait_command"
        default: "api.pane"
        }
    }
}
