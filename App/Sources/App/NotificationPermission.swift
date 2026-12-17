import AppKit
import UserNotifications

/// Whether macOS shows cmds's notifications (#919). Refreshed at launch, whenever cmds comes to the front (the
/// person may have changed it in System Settings meanwhile) and when Settings opens, so `notify_user` can say that
/// nothing appeared and Settings can point to the switch.
@MainActor
final class NotificationPermission {
    static let shared = NotificationPermission()
    static let didChange = Notification.Name("cmds.notificationPermission.didChange")

    /// The person turned cmds's notifications off, or chose no alert style: banners never appear. Unknown (not
    /// asked yet, or not read yet) counts as on.
    private(set) var alertsOff = false

    func refresh() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let off = settings.authorizationStatus == .denied
                || (settings.authorizationStatus == .authorized && settings.alertStyle == .none)
            Task { @MainActor in
                let permission = NotificationPermission.shared
                guard permission.alertsOff != off else { return }
                permission.alertsOff = off
                NotificationCenter.default.post(name: Self.didChange, object: nil)
            }
        }
    }

    /// System Settings › Notifications at cmds's own entry.
    static func openSettings() {
        let id = Bundle.main.bundleIdentifier ?? ""
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)") {
            NSWorkspace.shared.open(url)
        }
    }
}
