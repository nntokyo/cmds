import AppKit
import UserNotifications

/// Whether macOS shows cmds's notifications (#919). Settings' note uses the value kept here (refreshed at launch,
/// whenever cmds comes to the front and when Settings opens); `notify_user` reads it afresh at each call
/// (`bannersOff()`), as the person changes it in System Settings while cmds is in the background.
@MainActor
final class NotificationPermission {
    static let shared = NotificationPermission()
    static let didChange = Notification.Name("cmds.notificationPermission.didChange")

    /// The person turned cmds's notifications off, or chose no alert style: banners never appear. Unknown (not
    /// asked yet, or not read yet) counts as on.
    private(set) var alertsOff = false

    func refresh() {
        Task { _ = await bannersOff() }
    }

    /// Reads the setting now: true when a notification posted now shows no banner (also while the person has not
    /// answered macOS's first question yet). Updates `alertsOff` for Settings on the way.
    func bannersOff() async -> Bool {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        let off = settings.authorizationStatus == .denied
            || (settings.authorizationStatus == .authorized && settings.alertStyle == .none)
        if alertsOff != off {
            alertsOff = off
            NotificationCenter.default.post(name: Self.didChange, object: nil)
        }
        return off || settings.authorizationStatus == .notDetermined
    }

    /// System Settings › Notifications at cmds's own entry.
    static func openSettings() {
        let id = Bundle.main.bundleIdentifier ?? ""
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)") {
            NSWorkspace.shared.open(url)
        }
    }
}
