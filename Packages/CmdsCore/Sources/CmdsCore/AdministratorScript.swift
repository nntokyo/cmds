import Foundation

/// An AppleScript `… with administrator privileges`, run in a process of its own (#1360): macOS shows its password dialog, and cmds goes
/// on meanwhile. `NSAppleScript` runs on the main thread only, where the open dialog stopped every pane. cmds never sees the password.
public final class AdministratorScript: @unchecked Sendable {
    public enum Outcome: Equatable, Sendable {
        case done
        /// The person closed the dialog: the command did not run.
        case cancelled
        /// `cancel` ended it: whether the command ran is not known.
        case stopped
        case failed(String)
    }

    #if os(macOS)
    private let process = Process()
    private let ended = DispatchGroup()
    private let lock = NSLock()
    private var result = Outcome.cancelled

    /// Starts at once.
    public init(source: String) {
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", source]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        let errors = Pipe()
        process.standardError = errors
        do { try process.run() } catch {
            result = .failed(error.localizedDescription)
            return
        }
        ended.enter()
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let text = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            let outcome = Self.outcome(exited: process.terminationReason == .exit, status: process.terminationStatus, stderr: text)
            lock.withLock { result = outcome }
            ended.leave()
        }
    }

    /// Calls `body` on the main thread when the script has ended.
    public func whenEnded(_ body: @escaping @MainActor (Outcome) -> Void) {
        ended.notify(queue: .global(qos: .userInitiated)) { [self] in
            let outcome = lock.withLock { result }
            // Not in a block of the main queue: an alert that `body` runs would hold the queue up until it is answered.
            RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { body(outcome) } }
        }
    }

    /// Blocks until the script has ended: for the end of cmds only.
    public func wait() -> Outcome {
        ended.wait()
        return lock.withLock { result }
    }

    /// Closes the dialog. The command may have started just before, so its effect has to be looked at. False: it has not ended after 2 seconds.
    @discardableResult
    public func cancel() -> Bool {
        if process.isRunning { process.terminate() }
        return ended.wait(timeout: .now() + 2) == .success
    }
    #endif

    /// `osascript` writes `0:52: execution error: User canceled. (-128)`, with the words in the person's language.
    static func outcome(exited: Bool, status: Int32, stderr: String) -> Outcome {
        guard exited else { return .stopped }
        guard status != 0 else { return .done }
        let text = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasSuffix("(-128)") { return .cancelled }
        let message = text.replacingOccurrences(of: #"^\d+:\d+: [^:]*: "#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #" \(-?\d+\)$"#, with: "", options: .regularExpression)
        return .failed(message.isEmpty ? "osascript ended with status \(status)" : message)
    }

    /// `text` as a string of AppleScript.
    public static func literal(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
