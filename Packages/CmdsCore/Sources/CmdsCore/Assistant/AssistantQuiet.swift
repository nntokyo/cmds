import Foundation

/// Quiet times (#243 P2): while a camera is on (a video call) and during the hours the user set, the assistant speaks
/// nothing; answers and reports show as text only. The app says whether a camera runs (Core Media IO); the rules are
/// here.
public struct AssistantQuiet: Equatable, Sendable {
    public enum Reason: String, Equatable, Sendable {
        /// A camera is in use, by any app.
        case camera
        /// Within the quiet hours.
        case hours
    }

    /// Silent while a camera is on.
    public var whileCamera: Bool
    /// Silent from `start` to `end` (minutes after midnight, local time); nil: no quiet hours. `start` after `end`
    /// crosses midnight (22:00 to 07:00); equal: never.
    public var hours: (start: Int, end: Int)?

    public init(whileCamera: Bool = true, hours: (start: Int, end: Int)? = nil) {
        self.whileCamera = whileCamera
        self.hours = hours.map { (Self.clamp($0.start), Self.clamp($0.end)) }
    }

    public static func == (a: AssistantQuiet, b: AssistantQuiet) -> Bool {
        a.whileCamera == b.whileCamera && a.hours?.start == b.hours?.start && a.hours?.end == b.hours?.end
    }

    /// The default quiet hours offered in Settings: 22:00 to 07:00.
    public static let defaultHours = (start: 22 * 60, end: 7 * 60)

    /// Why it is quiet now, or nil when it may speak. The camera first (it ends sooner, and the menu says so).
    public func reason(cameraInUse: Bool, now: Date, calendar: Calendar = .current) -> Reason? {
        reason(cameraInUse: cameraInUse, minute: Self.minute(of: now, calendar: calendar))
    }

    /// The same at `minute` of the day.
    public func reason(cameraInUse: Bool, minute: Int) -> Reason? {
        if whileCamera, cameraInUse { return .camera }
        if let hours, Self.within(hours, minute: minute) { return .hours }
        return nil
    }

    /// The minute of the day (0…1439) of `date`.
    public static func minute(of date: Date, calendar: Calendar = .current) -> Int {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    /// `minute` falls in [start, end), across midnight when start > end.
    public static func within(_ hours: (start: Int, end: Int), minute: Int) -> Bool {
        if hours.start == hours.end { return false }
        if hours.start < hours.end { return minute >= hours.start && minute < hours.end }
        return minute >= hours.start || minute < hours.end
    }

    /// "22:00" for 1320.
    public static func clock(_ minute: Int) -> String {
        String(format: "%02d:%02d", clamp(minute) / 60, clamp(minute) % 60)
    }

    /// 1320 for "22:00" or "22:00:00"; nil for anything else.
    public static func minute(fromClock text: String) -> Int? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":")
        guard (2...3).contains(parts.count), parts.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
              let hour = Int(parts[0]), let minute = Int(parts[1]), hour < 24, minute < 60 else { return nil }
        return hour * 60 + minute
    }

    private static func clamp(_ minute: Int) -> Int { min(max(minute, 0), 24 * 60 - 1) }
}
