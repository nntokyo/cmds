import Foundation

/// Which pane last used which simulator or emulator (#861, devices.md "Later": devices on the team board). Noted when
/// a `device.*` call comes from a terminal pane's own program (an agent, its MCP server or a script there); a device
/// leaves when it is shut down, when a listing whose tools answered shows it no longer running, when its pane closes
/// and after `keepFor` without use.
public struct DeviceUsers: Equatable, Sendable {
    public struct Use: Equatable, Sendable {
        public var pane: String
        public var name: String
        public var platform: DeviceInfo.Platform
        public var at: Date
    }

    /// A device not used for this long is no longer shown as anyone's.
    public static let keepFor: TimeInterval = 2 * 60 * 60

    /// By device id.
    public private(set) var uses: [String: Use] = [:]

    public init() {}

    /// `pane` used the device: it is that pane's now (a device has one user, the last).
    public mutating func note(_ device: DeviceInfo, pane: String, at now: Date) {
        uses[device.id] = Use(pane: pane, name: device.name, platform: device.platform, at: now)
    }

    public mutating func forget(device id: String) {
        uses[id] = nil
    }

    /// A listing started at `startedAt` came back: a device it shows not running leaves, but only when its platform's
    /// tools `answered` (simctl, or adb for every running emulator: a timeout or an offline serial lists a running
    /// emulator as shut down) and it was not used after the listing started (a boot that finished meanwhile).
    public mutating func apply(listing: [DeviceInfo], answered: Set<DeviceInfo.Platform>, startedAt: Date) {
        let running = Set(listing.filter { $0.state == .booted || $0.state == .booting }.map(\.id))
        uses = uses.filter { id, use in
            running.contains(id) || !answered.contains(use.platform) || use.at >= startedAt
        }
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
