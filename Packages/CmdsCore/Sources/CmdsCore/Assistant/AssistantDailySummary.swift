import Foundation

/// The morning and evening summaries the assistant says by itself (#614, #243 P2): when each is due.
public enum AssistantDailySummary: String, CaseIterable, Sendable {
    case morning, evening

    /// A summary missed at its time (the Mac asleep, the assistant off) is still said this long after; later, skipped.
    public static let lateness = 60

    /// The times offered in Settings, minutes after midnight.
    public var choices: [Int] {
        switch self {
        case .morning: return [7, 8, 9, 10].map { $0 * 60 }
        case .evening: return [17, 18, 19, 20].map { $0 * 60 }
        }
    }

    /// Whether the summary set for `time` (minutes after midnight; nil: off) is due at `minute` of `day`, given the
    /// day it was last said: from its time to `lateness` after, once a day.
    public static func isDue(time: Int?, minute: Int, day: Date, lastSaid: Date?) -> Bool {
        guard let time, minute >= time, minute < time + lateness else { return false }
        return lastSaid != day
    }
}
