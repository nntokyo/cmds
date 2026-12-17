import Foundation
import CmdsCore

/// Screen recordings of a running device (#861): a fixed length, so nothing keeps running after the call. Saved like
/// screenshots (cmds' support folder, 0700 folder and 0600 file, removed after 7 days) unless `out` names a file.
extension DeviceService {
    static let recordSeconds = 1...180

    /// Records `seconds` of the screen and returns the file's path: `.mov` for the iOS Simulator, `.mp4` for Android.
    func record(_ query: String, seconds: Int, out: String?) async throws -> String {
        guard Self.recordSeconds.contains(seconds) else {
            throw Failure.tool("seconds must be from \(Self.recordSeconds.lowerBound) to \(Self.recordSeconds.upperBound)")
        }
        let device = try await running(query)
        let fileExtension = device.platform == .ios ? "mov" : "mp4"
        let url: URL
        if let out {
            url = URL(fileURLWithPath: (out as NSString).expandingTildeInPath)
            // Only a video is replaced: never a file of another kind given by mistake.
            guard url.pathExtension.lowercased() == fileExtension else { throw Failure.tool("--out must name a .\(fileExtension) file") }
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
                throw Failure.tool("\(url.path) is a folder")
            }
        } else {
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
            // A short random part too: two devices recorded at once start in the same second.
            let unique = UUID().uuidString.prefix(8).lowercased()
            url = Self.screenshotFolder().appendingPathComponent("\(device.platform.rawValue)-\(stamp)-\(unique).\(fileExtension)")
        }
        guard recording.insert(device.id).inserted else { throw Failure.tool("\(device.name) is already being recorded") }
        defer { recording.remove(device.id) }

        // Written in a private temporary folder first, then moved, so a failed recording leaves nothing behind.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cmds-device-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("screen.\(fileExtension)")
        switch device.platform {
        case .ios:
            let output = await Self.recordUntilInterrupted(Self.xcrun, ["simctl", "io", device.id, "recordVideo", "--codec=h264", "--force", file.path],
                                                           seconds: seconds)
            _ = try checked(output, "simctl recordVideo")
        case .android:
            let (adb, s) = try adbArgs(device)
            let remote = "/sdcard/cmds-record-\(UUID().uuidString).mp4"
            let recorded = await Self.run(adb, s + ["shell", "screenrecord", "--time-limit", String(seconds), remote],
                                          timeout: TimeInterval(seconds + 30))
            let pulled = recorded.status == 0 ? await Self.run(adb, s + ["pull", remote, file.path], timeout: 120) : recorded
            // The device's copy goes in any case.
            _ = await Self.run(adb, s + ["shell", "rm", "-f", remote], timeout: 15)
            _ = try checked(recorded, "adb screenrecord")
            _ = try checked(pulled, "adb pull")
        }
        try await Self.place(file, at: url)
        return url.path
    }

    /// Moves the finished video into place off the main thread (another volume means a copy); an existing file is
    /// replaced only once the new one is there.
    nonisolated static func place(_ file: URL, at url: URL) async throws {
        try await Task.detached(priority: .userInitiated) {
            let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
            guard size > 0 else { throw Failure.tool("the device gave no video") }
            chmod(file.path, 0o600)
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: file)
            } else {
                try FileManager.default.moveItem(at: file, to: url)
            }
            chmod(url.path, 0o600)
        }.value
    }

    /// Runs a recorder for `seconds`, then sends SIGINT (simctl finishes the file on it) and waits up to 20 s more; then
    /// SIGKILL. Status 0 when it ended by itself after the interrupt.
    nonisolated static func recordUntilInterrupted(_ path: String, _ arguments: [String], seconds: Int) async -> Output {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = arguments
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = FileHandle.nullDevice
                let err = Pipe()
                process.standardError = err
                let exited = DispatchSemaphore(value: 0)
                process.terminationHandler = { _ in exited.signal() }
                do { try process.run() } catch {
                    continuation.resume(returning: Output(status: -1, stdout: Data(), stderr: "\(error)", timedOut: false))
                    return
                }
                try? err.fileHandleForWriting.close()
                let stderr = Drain(err.fileHandleForReading, limit: 16_384)
                // Ended early: it failed (no such device, no permission).
                if exited.wait(timeout: .now() + .seconds(seconds)) == .success {
                    let (data, _) = stderr.result(wait: 1)
                    let status = process.terminationStatus
                    continuation.resume(returning: Output(status: status == 0 ? -1 : status, stdout: Data(),
                                                          stderr: String(decoding: data, as: UTF8.self), timedOut: false))
                    return
                }
                kill(process.processIdentifier, SIGINT)
                var timedOut = false
                if exited.wait(timeout: .now() + 20) == .timedOut {
                    timedOut = true
                    kill(process.processIdentifier, SIGKILL)
                    _ = exited.wait(timeout: .now() + 3)
                }
                let (data, _) = stderr.result(wait: 1)
                continuation.resume(returning: Output(status: timedOut ? -1 : process.terminationStatus, stdout: Data(),
                                                      stderr: String(decoding: data, as: UTF8.self), timedOut: timedOut))
            }
        }
    }
}
