import Foundation

/// A simulator or emulator cmds can use (#861). Physical devices never become one: they hold a person's data and
/// accounts, so `DeviceList` drops them in one place.
public struct DeviceInfo: Codable, Equatable, Sendable {
    public enum Platform: String, Codable, Sendable { case ios, android }
    public enum State: String, Codable, Sendable { case shutdown, booting, booted, shuttingDown }

    /// The simulator's UDID, or `avd:<name>` for an Android Virtual Device.
    public var id: String
    public var platform: Platform
    public var name: String
    /// "iOS 18.6", "API 35"; nil when unknown.
    public var runtime: String?
    public var state: State
    /// Android: `emulator-NNNN` while it runs.
    public var serial: String?
    /// cmds started it (and stops it at quit); one the person started is left alone.
    public var startedByCmds: Bool

    public init(id: String, platform: Platform, name: String, runtime: String? = nil, state: State,
                serial: String? = nil, startedByCmds: Bool = false) {
        self.id = id
        self.platform = platform
        self.name = name
        self.runtime = runtime
        self.state = state
        self.serial = serial
        self.startedByCmds = startedByCmds
    }
}

public enum DeviceList {
    // MARK: iOS

    /// `xcrun simctl list devices available --json`: available simulators, newest runtime first, by name within one.
    public static func parseSimctl(json data: Data) -> [DeviceInfo] {
        struct Listing: Decodable {
            struct Device: Decodable {
                var udid: String
                var name: String
                var state: String
                var isAvailable: Bool?
            }
            var devices: [String: [Device]]
        }
        guard let listing = try? JSONDecoder().decode(Listing.self, from: data) else { return [] }
        var result: [(order: [Int], device: DeviceInfo)] = []
        for (runtimeID, devices) in listing.devices {
            guard let runtime = runtimeName(runtimeID), runtime.platform == "iOS" else { continue }
            for device in devices where device.isAvailable != false {
                let state: DeviceInfo.State = switch device.state {
                case "Booted": .booted
                case "Booting": .booting
                case "Shutting Down": .shuttingDown
                default: .shutdown
                }
                result.append((runtime.version, DeviceInfo(id: device.udid, platform: .ios, name: device.name,
                                                           runtime: "iOS " + runtime.version.map(String.init).joined(separator: "."),
                                                           state: state)))
            }
        }
        return result.sorted {
            $0.order != $1.order ? $0.order.lexicographicallyPrecedes($1.order) == false : $0.device.name < $1.device.name
        }.map(\.device)
    }

    /// `com.apple.CoreSimulator.SimRuntime.iOS-18-6` → ("iOS", [18, 6]); nil for anything else.
    static func runtimeName(_ id: String) -> (platform: String, version: [Int])? {
        guard let last = id.split(separator: ".").last else { return nil }
        let parts = last.split(separator: "-")
        guard parts.count >= 2 else { return nil }
        let numbers = parts.dropFirst().compactMap { Int($0) }
        guard numbers.count == parts.count - 1 else { return nil }
        return (String(parts[0]), numbers)
    }

    // MARK: Android

    /// `emulator -list-avds`: one AVD name a line (the emulator's own info lines start with "INFO" or "WARNING").
    public static func parseAVDs(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { line in
            !line.isEmpty && line.allSatisfy { $0.isLetter || $0.isNumber || "_-.".contains($0) }
                && !line.hasPrefix("INFO") && !line.hasPrefix("WARNING") && !line.hasPrefix("ERROR")
        }
    }

    /// `adb devices -l`: serials of running emulators that are ready (`device`). Everything else is dropped:
    /// USB and wireless phones (any serial not `emulator-<even port>`), and emulators offline or unauthorized.
    public static func parseADB(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard fields.count >= 2, fields[1] == "device" else { return nil }
            let serial = String(fields[0])
            return isEmulatorSerial(serial) ? serial : nil
        }
    }

    /// Every emulator serial `adb devices` shows, in any state (offline while starting, unauthorized): the ports
    /// taken. Never used to talk to a device (`parseADB` is).
    public static func emulatorSerials(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let serial = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init) ?? ""
            return isEmulatorSerial(serial) ? serial : nil
        }
    }

    /// `emulator-5554` … `emulator-5682`: the console ports the emulator takes (even, 5554 to 5682).
    public static func isEmulatorSerial(_ serial: String) -> Bool {
        guard serial.hasPrefix("emulator-"), let port = Int(serial.dropFirst("emulator-".count)),
              String(port) == serial.dropFirst("emulator-".count) else { return false }
        return (5554...5682).contains(port) && port % 2 == 0
    }

    /// AVDs, each with its serial when it runs. `running`: serial → AVD name (`adb -s S emu avd name`). A running
    /// emulator whose AVD is not in the list (another SDK's) is left out: cmds cannot tell what it is.
    /// `apiLevels`: AVD name → "API 35" read from its `.ini` (`avdTarget`); an AVD without one falls back to its
    /// name (#914).
    public static func androidDevices(avds: [String], running: [String: String],
                                      apiLevels: [String: String] = [:]) -> [DeviceInfo] {
        let serialByAVD = Dictionary(running.map { ($0.value, $0.key) }, uniquingKeysWith: min)
        return avds.map { avd in
            let serial = serialByAVD[avd]
            return DeviceInfo(id: "avd:" + avd, platform: .android, name: avd.replacingOccurrences(of: "_", with: " "),
                              runtime: apiLevels[avd] ?? apiLevel(avd), state: serial == nil ? .shutdown : .booted,
                              serial: serial)
        }
    }

    /// "Pixel_9_Pro_XL_API_35" → "API 35".
    static func apiLevel(_ avd: String) -> String? {
        guard let range = avd.range(of: #"API_(\d+)"#, options: .regularExpression) else { return nil }
        return "API " + avd[range].dropFirst(4)
    }

    /// Folders that may hold `<avd>.ini`, in about the emulator's order of AVD roots: `ANDROID_AVD_HOME`; then
    /// `ANDROID_PREFS_ROOT` and `ANDROID_SDK_HOME` (each as `.android/avd` and `avd`); `ANDROID_EMULATOR_HOME/avd`;
    /// `ANDROID_USER_HOME/avd` (Android Studio's docs); `~/.android/avd`. The first folder holding the file is read.
    public static func avdHomes(environment env: [String: String], home: String) -> [String] {
        func value(_ key: String) -> String? { env[key].flatMap { $0.isEmpty ? nil : $0 } }
        func join(_ dir: String, _ sub: String) -> String { (dir as NSString).appendingPathComponent(sub) }
        var homes: [String] = []
        if let dir = value("ANDROID_AVD_HOME") { homes.append(dir) }
        for key in ["ANDROID_PREFS_ROOT", "ANDROID_SDK_HOME"] {
            if let dir = value(key) { homes += [join(dir, ".android/avd"), join(dir, "avd")] }
        }
        if let dir = value("ANDROID_EMULATOR_HOME") { homes.append(join(dir, "avd")) }
        if let dir = value("ANDROID_USER_HOME") { homes.append(join(dir, "avd")) }
        homes.append(join(home, ".android/avd"))
        var seen = Set<String>()
        return homes.filter { seen.insert($0).inserted }
    }

    /// Whether an AVD name from `emulator -list-avds` can name a file in an AVD folder: never a path or a dot name.
    public static func isPlainAVDName(_ avd: String) -> Bool {
        !avd.isEmpty && !avd.hasPrefix(".") && !avd.contains("/") && parseAVDs(avd) == [avd]
    }

    /// The API level an AVD's `.ini` names: `target=android-35` → "API 35"; an add-on target
    /// (`target=Google Inc.:Google APIs:24`) → "API 24". A preview name (`android-Baklava`) or none → nil.
    public static func avdTarget(ini: String) -> String? {
        for line in ini.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1)
            guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces) == "target" else { continue }
            let value = parts[1].trimmingCharacters(in: .whitespaces)
            let level: Substring
            if value.hasPrefix("android-") {
                level = value.dropFirst("android-".count)
            } else if let last = value.split(separator: ":", omittingEmptySubsequences: false).last, value.contains(":") {
                level = last
            } else {
                return nil
            }
            guard let range = level.range(of: #"^\d+(\.\d+)?$"#, options: .regularExpression) else { return nil }
            return "API " + level[range]
        }
        return nil
    }

    /// The first line of `adb -s S emu avd name` (then "OK").
    public static func parseAVDName(_ text: String) -> String? {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && $0 != "OK" }
    }

    // MARK: Lookup

    public enum Match: Equatable, Sendable {
        case one(DeviceInfo)
        case none
        case several([DeviceInfo])
    }

    /// An id (exact) or a name (case-insensitive, exact before prefix). Several matches are never guessed between.
    public static func resolve(_ query: String, in devices: [DeviceInfo]) -> Match {
        if let device = devices.first(where: { $0.id == query || $0.id.lowercased() == query.lowercased() }) { return .one(device) }
        let wanted = query.lowercased()
        let names = { (device: DeviceInfo) in [device.name.lowercased(), device.id.hasPrefix("avd:") ? String(device.id.dropFirst(4)).lowercased() : ""] }
        let exact = devices.filter { names($0).contains(wanted) }
        if exact.count == 1 { return .one(exact[0]) }
        if exact.count > 1 { return .several(exact) }
        let prefix = devices.filter { names($0).contains { !$0.isEmpty && $0.hasPrefix(wanted) } }
        switch prefix.count {
        case 0: return .none
        case 1: return .one(prefix[0])
        default: return .several(prefix)
        }
    }
}
