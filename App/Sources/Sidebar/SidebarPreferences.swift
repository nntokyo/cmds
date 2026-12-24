import Foundation

@MainActor
enum SidebarPreferences {
    /// View › Show CPU and Memory per Workspace (off by default; the footer shows the Mac's totals).
    static var showsWorkspaceUsage: Bool {
        get { AppSettings.shared.defaults.bool(forKey: "SidebarShowsWorkspaceUsage") }
        set { AppSettings.shared.defaults.set(newValue, forKey: "SidebarShowsWorkspaceUsage") }
    }
}
