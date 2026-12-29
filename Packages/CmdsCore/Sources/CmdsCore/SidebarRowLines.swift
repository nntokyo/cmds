import Foundation

/// The lines of a workspace's row in the sidebar under its title. With short rows (#1365) a row has its title with the state, and one line:
/// the branch, or what the agent works on; the selected workspace's row shows everything. What the person has to know is never left out.
public struct SidebarRowLines: Equatable, Sendable {
    /// The agent's task or the folder, with the subagents.
    public var status: Bool
    /// The SSH host.
    public var host: Bool
    public var branch: Bool
    public var ports: Bool
    public var usage: Bool
    /// The agent's model, context and cost: two lines.
    public var agent: Bool
    /// The latest notification, one or two lines.
    public var notification: Bool
    /// A short row: less room above and below.
    public private(set) var isShort = false

    public init(status: Bool, host: Bool, branch: Bool, ports: Bool, usage: Bool, agent: Bool, notification: Bool) {
        (self.status, self.host, self.branch, self.ports, self.usage, self.agent, self.notification) = (status, host, branch, ports, usage, agent, notification)
    }

    /// The lines of a short row. `self`: those of the full row.
    /// - `disconnected`: an SSH connection is down.
    /// - `calls`: a question or a failure; the notification says which.
    public func short(disconnected: Bool, calls: Bool) -> SidebarRowLines {
        let host = host && disconnected, notification = notification && calls
        var lines = SidebarRowLines(status: status && !branch && !host && !notification, host: host, branch: branch, ports: false, usage: false, agent: false,
                                    notification: notification)
        lines.isShort = true
        return lines
    }

    /// The heights of a row's parts, in points.
    public struct Metrics: Sendable {
        public static let spacing = 2.0
        /// Above and below the lines.
        public static func inset(short: Bool) -> Double { short ? 4 : 6 }
        public var title: Double
        public var detail: Double
        /// `scale`: the sidebar's text size.
        public init(scale: Double) { (title, detail) = ((17 * scale).rounded(), (14 * scale).rounded()) }
    }

    /// `notificationLines`: 1 or 2.
    public func height(_ metrics: Metrics, notificationLines: Int = 1) -> Double {
        let details = [status, host, branch, ports, usage, agent, agent].count { $0 }
        let lines = 1 + details + (notification ? 1 : 0)
        return metrics.title + Double(details + (notification ? notificationLines : 0)) * metrics.detail + Double(lines - 1) * Metrics.spacing + 2 * Metrics.inset(short: isShort)
    }
}
