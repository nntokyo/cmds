import Foundation

/// A `flutter run` (or `flutter attach`) in a terminal pane, read from its process's arguments (#861): the pane a device
/// view's Hot Reload types `r` into. `flutter` is a script that ends in `exec dart … flutter_tools.snapshot <args>`, so
/// the pane's foreground process is `dart` with the tool's snapshot (or `flutter_tools.dart` from source) and then the
/// person's arguments.
public struct FlutterRun: Equatable, Sendable {
    /// The `-d` / `--device-id` value; nil when none was given (Flutter then picks the only device, or asks).
    public var device: String?

    /// nil when the arguments are not `flutter run` / `flutter attach`.
    public static func parse(_ arguments: [String]) -> FlutterRun? {
        guard let tool = arguments.firstIndex(where: {
            $0.hasSuffix("/flutter_tools.snapshot") || $0.hasSuffix("/flutter_tools.dart")
        }) else { return nil }
        let rest = Array(arguments[(tool + 1)...])
        // `-d` is a global option too (`flutter -d emulator-5554 run`), so it is read before and after the command.
        // Other global options that take a separate value would make their value look like the command: such a run
        // is not found (nothing is typed), never mistaken for another.
        let separateValue: Set<String> = ["-d", "--device-id", "--local-engine", "--local-engine-host",
                                          "--local-engine-src-path", "--local-web-sdk", "--packages"]
        var device: String?
        var command: String?
        var index = 0
        while index < rest.count {
            let argument = rest[index]
            if argument == "--" { break }
            if argument == "-d" || argument == "--device-id" {
                if index + 1 < rest.count { device = rest[index + 1] }
                index += 2
                continue
            }
            if command == nil, separateValue.contains(argument) {
                index += 2
                continue
            }
            if argument.hasPrefix("--device-id=") {
                device = String(argument.dropFirst("--device-id=".count))
            } else if argument.hasPrefix("-d"), argument.count > 2, !argument.hasPrefix("--") {
                device = String(argument.dropFirst(2))
            } else if command == nil, !argument.hasPrefix("-") {
                command = argument
                guard ["run", "attach"].contains(argument) else { return nil }
            }
            index += 1
        }
        guard command != nil else { return nil }
        return FlutterRun(device: device?.isEmpty == true ? nil : device)
    }

    /// Whether `-d` names `device`: its id (a simulator's UDID), its adb serial, its name, or an AVD's name.
    public func targets(_ device: DeviceInfo) -> Bool {
        guard let wanted = self.device?.lowercased() else { return false }
        var names = [device.id, device.name]
        if let serial = device.serial { names.append(serial) }
        if device.id.hasPrefix("avd:") { names.append(String(device.id.dropFirst(4))) }
        return names.contains { $0.lowercased() == wanted }
    }

    /// The one run to reload for `device` among `runs` (keyed by pane): the only one aimed at it, else the only one
    /// with no device given when none is aimed elsewhere at it. nil when there is none or more than one could be it.
    public static func pick<Key>(for device: DeviceInfo, among runs: [(Key, FlutterRun)]) -> Key? {
        let aimed = runs.filter { $0.1.targets(device) }
        if aimed.count == 1 { return aimed[0].0 }
        guard aimed.isEmpty else { return nil }
        let unaimed = runs.filter { $0.1.device == nil }
        return unaimed.count == 1 ? unaimed[0].0 : nil
    }
}
