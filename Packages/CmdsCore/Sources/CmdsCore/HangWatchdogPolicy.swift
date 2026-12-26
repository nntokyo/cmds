import Foundation

/// When cmds records a hang of its main thread (the app's `HangWatchdog`). A hang leaves no crash report, and
/// everything (windows, the socket API, `cmds ping`) waits on the main thread, so without a record there is nothing to
/// go on afterwards. A blocked main thread gets one `sample` of all threads per hang, written to `<support dir>/hangs`.
public enum HangWatchdogPolicy {
    /// How often the watchdog checks.
    public static let checkInterval: TimeInterval = 1
    /// From here on `system.ping` is answered off the main thread: busy, blocked for so long.
    public static let busyAfter: TimeInterval = 5
    /// Blocked this long: a sample is taken (once per hang).
    public static let recordAfter: TimeInterval = 30
    /// At most one sample this often, however many hangs.
    public static let minGapBetweenRecords: TimeInterval = 10 * 60
    /// Seconds `sample` watches the process.
    public static let sampleSeconds = 3
    /// Samples kept (the oldest go).
    public static let keep = 5
    public static let directoryName = "hangs"
    /// One line per hang: start, how long, the sample's file.
    public static let logName = "hangs.log"

    /// Take a sample now: blocked long enough, none taken in this hang yet, none taken recently.
    public static func shouldRecord(blockedFor: TimeInterval, recordedThisHang: Bool, lastRecordAt: Date?, now: Date) -> Bool {
        guard blockedFor >= recordAfter, !recordedThisHang else { return false }
        guard let lastRecordAt else { return true }
        return now.timeIntervalSince(lastRecordAt) >= minGapBetweenRecords
    }

    /// `hang-20261119-151644.txt`: sorts by time.
    public static func fileName(at date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "hang-\(formatter.string(from: date)).txt"
    }

    /// The sample of a stall that is no hang yet (`MainThreadStalls.sampleAfter`); it gets the hang's name when it lasts on.
    public static func stallFileName(at date: Date, timeZone: TimeZone = .current) -> String {
        "stall-" + fileName(at: date, timeZone: timeZone).dropFirst("hang-".count)
    }

    /// Take a sample of a stall now: long enough, none taken in it yet, and no sample of any kind lately.
    public static func shouldSampleStall(blockedFor: TimeInterval, sampledThisHang: Bool, lastSampleAt: Date?, now: Date) -> Bool {
        guard blockedFor >= MainThreadStalls.sampleAfter, !sampledThisHang else { return false }
        return lastSampleAt.map { now.timeIntervalSince($0) >= minGapBetweenRecords } ?? true
    }

    /// The samples to delete so that `keep` stay of the hangs and as many of the short stalls, so these never push out a hang
    /// (oldest first by name); other files are left alone.
    public static func filesToDelete(_ names: [String], keep: Int = keep) -> [String] {
        ["hang-", "stall-"].flatMap { prefix in
            names.filter { $0.hasPrefix(prefix) && $0.hasSuffix(".txt") }.sorted().dropLast(keep)
        }
    }

    /// The line of `hangs.log` written with a sample, while it is not over (the end: `MainThreadStalls.logLine`).
    public static func logLine(startedAt: Date, file: String) -> String {
        "\(MainThreadStalls.time(startedAt))\tnot over\t\(file)\n"
    }
}
