import Foundation
import CmdsCore

/// Apps, URLs, screenshots and logs on a running device (#861).
extension DeviceService {
    func running(_ query: String) async throws -> DeviceInfo {
        let device = try await resolve(query)
        guard device.state == .booted else { throw Failure.notBooted(device.name) }
        return device
    }

    func adbArgs(_ device: DeviceInfo) throws -> (String, [String]) {
        guard let adb = Self.adb else { throw Failure.toolMissing("The Android SDK (adb)") }
        guard let serial = device.serial else { throw Failure.notBooted(device.name) }
        return (adb, ["-s", serial])
    }

    func checked(_ output: Output, _ what: String) throws -> String {
        if output.timedOut { throw Failure.tool("\(what) did not finish in time") }
        guard output.status == 0 else {
            let line = output.stderr.split(whereSeparator: \.isNewline).last.map(String.init) ?? "exit \(output.status)"
            throw Failure.tool("\(what) failed: \(line)")
        }
        return String(decoding: output.stdout, as: UTF8.self)
    }

    private func appID(_ text: String) throws -> String {
        guard DeviceInput.isAppIdentifier(text) else { throw Failure.tool("not a bundle identifier or package name: \(text)") }
        return text
    }

    func install(_ query: String, path: String) async throws -> DeviceInfo {
        let device = try await running(query)
        let url: URL
        switch DeviceInput.appPath(path, platform: device.platform) {
        case .success(let checked): url = checked
        case .failure(let problem): throw Failure.input(problem)
        }
        switch device.platform {
        case .ios:
            _ = try checked(await Self.run(Self.xcrun, ["simctl", "install", device.id, url.path], timeout: 300), "simctl install")
        case .android:
            let (adb, s) = try adbArgs(device)
            _ = try checked(await Self.run(adb, s + ["install", "-r", url.path], timeout: 300), "adb install")
        }
        return device
    }

    func launch(_ query: String, app: String, arguments: [String]) async throws -> String {
        let device = try await running(query)
        let id = try appID(app)
        switch device.platform {
        case .ios:
            // simctl reads options of its own (`--stdout=<file>` writes a file); arguments starting with "--" are
            // refused so none is taken as one. Apps' own flags are "-Name value" (review of #861).
            if let bad = arguments.first(where: { $0.hasPrefix("--") }) {
                throw Failure.tool("launch arguments may not start with \"--\": \(bad)")
            }
            let out = try checked(await Self.run(Self.xcrun, ["simctl", "launch", "--terminate-running-process", device.id, id] + arguments,
                                                 timeout: 60), "simctl launch")
            return out.trimmingCharacters(in: .whitespacesAndNewlines)
        case .android:
            let (adb, s) = try adbArgs(device)
            guard arguments.isEmpty else { throw Failure.tool("launch arguments are for iOS apps only") }
            // `--pct-syskeys 0`: on an AVD without hardware keys monkey refuses its default system-key share (exit 251).
            _ = try checked(await Self.run(adb, s + ["shell", "monkey", "-p", id, "-c", "android.intent.category.LAUNCHER",
                                                     "--pct-syskeys", "0", "1"],
                                           timeout: 60), "adb launch")
            return "\(id) started"
        }
    }

    func terminate(_ query: String, app: String) async throws {
        let device = try await running(query)
        let id = try appID(app)
        switch device.platform {
        case .ios: _ = try checked(await Self.run(Self.xcrun, ["simctl", "terminate", device.id, id], timeout: 30), "simctl terminate")
        case .android:
            let (adb, s) = try adbArgs(device)
            _ = try checked(await Self.run(adb, s + ["shell", "am", "force-stop", id], timeout: 30), "adb force-stop")
        }
    }

    func openURL(_ query: String, url text: String) async throws {
        let device = try await running(query)
        let url: URL
        switch DeviceInput.openURL(text) {
        case .success(let checked): url = checked
        case .failure(let problem): throw Failure.input(problem)
        }
        switch device.platform {
        case .ios: _ = try checked(await Self.run(Self.xcrun, ["simctl", "openurl", device.id, url.absoluteString], timeout: 30), "simctl openurl")
        case .android:
            let (adb, s) = try adbArgs(device)
            // One argument for the device's shell: quoted, with any quote in it escaped.
            let quoted = "'" + url.absoluteString.replacingOccurrences(of: "'", with: "'\\''") + "'"
            _ = try checked(await Self.run(adb, s + ["shell", "am", "start", "-a", "android.intent.action.VIEW", "-d", quoted],
                                           timeout: 30), "adb open URL")
        }
    }

    /// The screen as PNG data.
    func screenshotData(_ device: DeviceInfo, timeout: TimeInterval = 30) async throws -> Data {
        switch device.platform {
        case .ios:
            // simctl takes "-" as a file name (in its working folder), not as standard output: write a private
            // temporary file and read it back.
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cmds-device-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: folder) }
            let file = folder.appendingPathComponent("screen.png")
            _ = try checked(await Self.run(Self.xcrun, ["simctl", "io", device.id, "screenshot", "--type=png", file.path], timeout: timeout),
                            "simctl screenshot")
            return try Data(contentsOf: file)
        case .android:
            let (adb, s) = try adbArgs(device)
            let out = await Self.run(adb, s + ["exec-out", "screencap", "-p"], timeout: timeout, limit: 64 << 20)
            _ = try checked(Output(status: out.status, stdout: Data(), stderr: out.stderr, timedOut: out.timedOut), "adb screencap")
            return out.stdout
        }
    }

    /// Saved in cmds' support folder (0700 folder, 0600 file) unless `out` names a file; returns its path.
    func screenshot(_ query: String, out: String?) async throws -> String {
        let device = try await running(query)
        let data = try await screenshotData(device)
        guard data.starts(with: [0x89, 0x50, 0x4E, 0x47]) else { throw Failure.tool("the device gave no picture") }
        let url: URL
        if let out {
            url = URL(fileURLWithPath: (out as NSString).expandingTildeInPath)
            // Only a picture is replaced: never a file of another kind given by mistake.
            guard url.pathExtension.lowercased() == "png" else { throw Failure.tool("--out must name a .png file") }
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
                throw Failure.tool("\(url.path) is a folder")
            }
        } else {
            let folder = Self.screenshotFolder()
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
            url = folder.appendingPathComponent("\(device.platform.rawValue)-\(stamp).png")
        }
        try data.write(to: url, options: .atomic)
        chmod(url.path, 0o600)
        return url.path
    }

    nonisolated static func screenshotFolder() -> URL {
        let folder = CmdsEnv.supportDirectoryURL().appendingPathComponent("devices", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return folder
    }

    /// Screenshots and recordings older than 7 days (at launch).
    nonisolated static func removeOldScreenshots(now: Date = Date()) {
        let folder = screenshotFolder()
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where ["png", "mov", "mp4"].contains(file.pathExtension) {
            let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? now
            if now.timeIntervalSince(date) > 7 * 86_400 { try? FileManager.default.removeItem(at: file) }
        }
    }

    /// The last `lines` lines of the device's log (at most 500), only `app`'s when named.
    func logs(_ query: String, app: String?, lines: Int) async throws -> String {
        let device = try await running(query)
        let count = max(1, min(lines, 500))
        switch device.platform {
        case .ios:
            var args = ["simctl", "spawn", device.id, "log", "show", "--last", "2m", "--style", "compact"]
            if let app {
                // The process name: the app's executable, from its bundle identifier's last part as a fallback.
                let id = try appID(app)
                args += ["--predicate", "subsystem == '\(id)' OR process == '\(id.split(separator: ".").last ?? "")'"]
            }
            let out = try checked(await Self.run(Self.xcrun, args, timeout: 60, limit: 8 << 20), "log show")
            return out.split(whereSeparator: \.isNewline).suffix(count).joined(separator: "\n")
        case .android:
            let (adb, s) = try adbArgs(device)
            var args = s + ["logcat", "-d", "-t", String(count)]
            if let app {
                let id = try appID(app)
                let pid = try checked(await Self.run(adb, s + ["shell", "pidof", id], timeout: 10), "pidof")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard let first = pid.split(separator: " ").first, Int(first) != nil else { throw Failure.tool("\(id) is not running") }
                args += ["--pid=\(first)"]
            }
            return try checked(await Self.run(adb, args, timeout: 30, limit: 8 << 20), "adb logcat")
        }
    }
}
