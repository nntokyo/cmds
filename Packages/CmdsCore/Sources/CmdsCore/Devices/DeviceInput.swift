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
    public static func memoryNeeded(_ platform: DeviceInfo.Platform) -> UInt64 {
        platform == .ios ? 3 << 30 : 4 << 30
    }

    /// Devices cmds started that may run at once.
    public static let maxStartedByCmds = 2
}
