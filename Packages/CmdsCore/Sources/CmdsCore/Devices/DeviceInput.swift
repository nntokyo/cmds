import Foundation

/// What callers (people, agents, scripts) hand to device commands, checked before any tool runs (#861).
public enum DeviceInput {
    public enum Problem: Error, Equatable, CustomStringConvertible, Sendable {
        case noSuchFile(String)
        case wrongKind(String, expected: String)
        case badURL(String)
        case schemeNotAllowed(String)

        public var description: String {
            switch self {
            case .noSuchFile(let path): "no such file: \(path)"
            case .wrongKind(let path, let expected): "\(path) is not \(expected)"
            case .badURL(let url): "not a URL: \(url)"
            case .schemeNotAllowed(let scheme): "\(scheme): URLs are not opened on devices"
            }
        }
    }

    /// An app to install: an `.app` folder for the iOS Simulator, an `.apk` file for the emulator. Symlinks are
    /// followed, so the check is on what the tool will read. Only local files: nothing is downloaded.
    public static func appPath(_ path: String, platform: DeviceInfo.Platform,
                               fileManager: FileManager = .default) -> Result<URL, Problem> {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return .failure(.noSuchFile(path)) }
        switch platform {
        case .ios:
            guard isDirectory.boolValue, url.pathExtension == "app" else { return .failure(.wrongKind(path, expected: "an .app bundle")) }
        case .android:
            guard !isDirectory.boolValue, url.pathExtension.lowercased() == "apk" else { return .failure(.wrongKind(path, expected: "an .apk file")) }
        }
        return .success(url)
    }

    /// A URL to open on a device: any scheme an app may register, but not files of this Mac or script.
    public static func openURL(_ text: String) -> Result<URL, Problem> {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)), let scheme = url.scheme?.lowercased(),
              !scheme.isEmpty else { return .failure(.badURL(text)) }
        guard !["file", "javascript", "data"].contains(scheme) else { return .failure(.schemeNotAllowed(scheme)) }
        return .success(url)
    }

    /// An app's bundle identifier or package name (`com.example.app`): letters, digits, `.`, `_`, `-`.
    public static func isAppIdentifier(_ text: String) -> Bool {
        !text.isEmpty && text.count <= 255 && !text.hasPrefix("-")
            && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
    }

    /// Free memory a device needs before it is started (bytes): Android emulators take more.
    public static func memoryNeeded(_ platform: DeviceInfo.Platform, energySaver: Bool = false) -> UInt64 {
        platform == .ios ? 3 << 30 : energySaver ? 3 << 30 : 4 << 30
    }

    /// Devices cmds started that may run at once.
    public static let maxStartedByCmds = 2

    /// Energy saver (#1097): the emulator's memory in MB (`-memory`, in place of the AVD's own, often 4 GB or more).
    public static let energySaverEmulatorMemoryMB = 2048

    /// Energy saver: what the Android emulator is started with besides the AVD: memory capped at
    /// `energySaverEmulatorMemoryMB` (never more than the AVD's own `hw.ramSize`), two cores, no audio, no cameras
    /// (the AVD's files are left as they are).
    public static func energySaverEmulatorArguments(avdMemoryMB: Int?) -> [String] {
        let memory = min(energySaverEmulatorMemoryMB, avdMemoryMB.flatMap { $0 > 0 ? $0 : nil } ?? energySaverEmulatorMemoryMB)
        return ["-memory", String(memory), "-cores", "2", "-no-audio", "-camera-back", "none", "-camera-front", "none"]
    }

    /// An AVD's memory in MB from its `config.ini` (`hw.ramSize=2048`, `1536M`, `4G`); nil when not set.
    public static func avdMemoryMB(configINI: String) -> Int? {
        for line in configINI.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, parts[0] == "hw.ramSize" else { continue }
            var value = parts[1].uppercased()
            var scale = 1
            if value.hasSuffix("MB") || value.hasSuffix("M") { value = String(value.prefix { $0.isNumber }) }
            else if value.hasSuffix("GB") || value.hasSuffix("G") { value = String(value.prefix { $0.isNumber }); scale = 1024 }
            return Int(value).map { $0 * scale }
        }
        return nil
    }

    /// Energy saver: a device cmds started with no device command and no live view for this long is shut down.
    public static let energySaverIdleShutdown: TimeInterval = 20 * 60

    /// Energy saver: the devices to shut down now, from those cmds started (`started`), the ones a live view shows
    /// (`shown`) and when each was last used (`lastUse`, else `since`, when it was started or the app noticed it).
    public static func idleDevices(started: [String], shown: Set<String>, lastUse: [String: Date], since: Date,
                                   now: Date) -> [String] {
        started.filter { id in
            !shown.contains(id) && now.timeIntervalSince(lastUse[id] ?? since) >= energySaverIdleShutdown
        }
    }
}

/// The energy saver's shutdowns that failed: after `maxInARow` a device is left running until a device command uses it
/// (#1229).
public struct FailedShutdowns: Equatable, Sendable {
    public static let maxInARow = 3
    private var counts: [String: Int] = [:]

    public init() {}

    public func triesAgain(_ id: String) -> Bool { counts[id, default: 0] < Self.maxInARow }
    public mutating func failed(_ id: String) { counts[id, default: 0] += 1 }
    /// A device command used it, or it no longer runs.
    public mutating func used(_ id: String) { counts[id] = nil }
}
