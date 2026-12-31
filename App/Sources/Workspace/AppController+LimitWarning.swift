import CmdsCore
import Foundation
import UserNotifications

/// The notification before an account reaches its limit (`LimitWarnings`, #1434; Settings › Agents).
extension AppController {
    private static let limitWarningsKey = "limitWarnings.told"
    /// In a notification's user info: shown while cmds is in front too, since no ring or row tells it.
    static let limitWarningInfoKey = "limitWarning"

    /// Called with every report of an agent's account limits. What was told is noted also while the setting is off, so that
    /// switching it on does not bring up old news.
    func warnBeforeLimit(_ limits: AgentLimits, now: Date = Date()) {
        let defaults = AppSettings.shared.defaults
        let old = limitWarnings ?? defaults.data(forKey: Self.limitWarningsKey)
            .flatMap { try? JSONDecoder().decode(LimitWarnings.self, from: $0) } ?? LimitWarnings()
        var warnings = old
        let due = warnings.warnings(for: limits, now: now)
        limitWarnings = warnings
        if warnings != old, let data = try? JSONEncoder().encode(warnings) { defaults.set(data, forKey: Self.limitWarningsKey) }
        guard AppSettings.shared.limitWarning else { return }
        for warning in due {
            let text = Self.limitWarningText(warning)
            lastLimitWarning = text
            // The figures of an isolated test instance are not the person's.
            guard CmdsEnv.supportDirectoryOverride() == nil else { continue }
            let content = UNMutableNotificationContent()
            content.title = text.title
            content.body = text.body
            content.sound = .default
            content.userInfo = [Self.limitWarningInfoKey: true]
            UNUserNotificationCenter.current().add(UNNotificationRequest(
                identifier: "cmds.limitwarning.\(warning.account).\(warning.window)", content: content, trigger: nil))
        }
    }

    static func limitWarningText(_ warning: LimitWarning) -> (title: String, body: String) {
        let used = Int(warning.usedPercent)
        let resets = warning.resetsAt.formatted(.dateTime.weekday(.abbreviated).month().day().hour().minute())
        let title = String(localized: "\(warning.displayName): the limit is near", comment: "notification title: account name (#1434)")
        let body = warning.window == UsageLimit.sevenDay
            ? String(localized: "\(used)% of the 7-day limit is used. It resets \(resets).", comment: "notification: percent, date (#1434)")
            : String(localized: "\(used)% of the 5-hour limit is used. It resets \(resets).", comment: "notification: percent, date (#1434)")
        return (title, body)
    }
}
