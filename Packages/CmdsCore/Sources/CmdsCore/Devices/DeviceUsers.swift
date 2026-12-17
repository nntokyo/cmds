import Foundation

/// Which pane last used which simulator or emulator (#861, devices.md "Later": devices on the team board). Noted when
/// a `device.*` call comes from a terminal pane's own program (an agent, its MCP server or a script there); a device
/// leaves when it is shut down, when a listing shows it no longer running, and after `keepFor` without use.
public struct DeviceUsers: Equatable, Sendable {
    public struct Use: Equatable, Sendable {
        public var pane: String
        public var name: String
        public var at: Date
    }

    /// A device not used for this long is no longer shown as anyone's.
    public static let keepFor: TimeInterval = 2 * 60 * 60

    /// By device id.
    public private(set) var uses: [String: Use] = [:]

    public init() {}

    /// `pane` used the device: it is that pane's now (a device has one user, the last).
    public mutating func note(device id: String, name: String, pane: String, at now: Date) {
        uses[id] = Use(pane: pane, name: name, at: now)
    }

    public mutating func forget(device id: String) {
        uses[id] = nil
    }

    /// After a listing: only devices still running stay.
    public mutating func keep(running ids: Set<String>) {
        uses = uses.filter { ids.contains($0.key) }
    }

    /// A closed pane uses nothing.
    public mutating func forget(pane: String) {
        uses = uses.filter { $0.value.pane != pane }
    }

    /// The names of the devices `pane` used within `keepFor`, by name; nil when none.
    public func names(pane: String, now: Date) -> [String]? {
        let names = uses.values.filter { $0.pane == pane && now.timeIntervalSince($0.at) < Self.keepFor }.map(\.name).sorted()
        return names.isEmpty ? nil : names
    }
}
