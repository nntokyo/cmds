#if os(macOS)
import Foundation

/// Runs a short command off the main thread and returns its stdout (files pane: `git status`, GitStatusReader;
/// worktrees: `Git`).
///
/// stdout and stderr are read while the command runs (a full pipe would block it), in chunks collected under a lock.
/// After the command exits, the rest of the pipes is read for at most `drainTimeout`: a child that inherited them and
/// keeps them open (a daemon it started) then neither hangs the caller nor a reader thread. Everything the command
/// itself wrote is in the pipes by the time it exits, so the output is complete.
public enum CommandOutput {
    /// What a finished run wrote and how it ended.
    public struct Completion: Sendable {
        public var status: Int32
        public var stdout: Data
        public var stderr: Data
    }

    /// stdout of a run that exits with status 0 within `timeout` seconds; nil when it cannot start, fails or is too
    /// slow (it is then terminated). stdin and stderr are /dev/null.
    public static func run(_ executable: String, _ arguments: [String], environment: [String: String]? = nil,
                           timeout: TimeInterval, drainTimeout: TimeInterval = 2) -> Data? {
        guard let completion = complete(executable, arguments, environment: environment, timeout: timeout,
                                        drainTimeout: drainTimeout, captureStderr: false),
              completion.status == 0 else { return nil }
        return completion.stdout
    }

    /// stdout, stderr and the exit status of a run that ends within `timeout` seconds, whatever the status; nil when
    /// it cannot start or is too slow (it is then terminated). stdin is /dev/null; `directory` is its working
    /// directory (default: inherited).
    public static func complete(_ executable: String, _ arguments: [String], environment: [String: String]? = nil,
                                directory: String? = nil, timeout: TimeInterval, drainTimeout: TimeInterval = 2,
                                captureStderr: Bool = true) -> Completion? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let environment { process.environment = environment }
        if let directory { process.currentDirectoryURL = URL(fileURLWithPath: directory, isDirectory: true) }
        process.standardInput = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }

        let stdout = Stream()
        process.standardOutput = stdout.pipe
        let stderr = captureStderr ? Stream() : nil
        process.standardError = stderr?.pipe ?? FileHandle.nullDevice
        defer {
            stdout.stop()
            stderr?.stop()
        }
        do {
            try process.run()
        } catch {
            return nil
        }
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            _ = exited.wait(timeout: .now() + 1)
            return nil
        }
        let deadline = DispatchTime.now() + drainTimeout
        _ = stdout.endOfFile.wait(timeout: deadline)
        _ = stderr?.endOfFile.wait(timeout: deadline)
        return Completion(status: process.terminationStatus, stdout: stdout.data, stderr: stderr?.data ?? Data())
    }

    /// How a run of `outcome(_:_:environment:timeout:maxOutputBytes:cancellation:drainTimeout:)` ended.
    public enum Outcome: Sendable {
        /// It exited (with any status) in time.
        case finished(Completion)
        /// It could not be started (no such file, not executable).
        case notStarted
        /// Still running at the time limit: terminated.
        case timedOut
        /// It wrote more than its limit to stdout: terminated. What came up to the limit.
        case tooLarge(Data)
        /// `Cancellation.cancel()` was called while it ran: terminated.
        case cancelled
    }

    /// Stops a run of `outcome(…)` from another thread (a newer read replaces it; what asked for it is gone).
    public final class Cancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        private var wake: DispatchSemaphore?

        public init() {}

        public var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }

        public func cancel() {
            lock.lock()
            cancelled = true
            let wake = wake
            lock.unlock()
            wake?.signal()
        }

        /// The run's semaphore, signalled on a cancel; false when cancelled already.
        fileprivate func attach(_ semaphore: DispatchSemaphore) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            wake = semaphore
            return !cancelled
        }
    }

    /// The most of stderr kept by `outcome(…)` (what a failing command says is in its first lines).
    static let maxStderrBytes = 1 << 20

    /// Runs a command with stdout, stderr and its exit status, like `complete`, and says how it ended otherwise: not
    /// started, too slow, more than `maxOutputBytes` on stdout (nil: no limit), or cancelled. In the last three it is
    /// terminated at once (so a command whose answer is no longer wanted stops using the network and a thread). stdin
    /// is /dev/null; stderr is kept up to `maxStderrBytes`.
    public static func outcome(_ executable: String, _ arguments: [String], environment: [String: String]? = nil,
                               timeout: TimeInterval, maxOutputBytes: Int? = nil, cancellation: Cancellation? = nil,
                               drainTimeout: TimeInterval = 2) -> Outcome {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let environment { process.environment = environment }
        process.standardInput = FileHandle.nullDevice
        // Woken by the exit, by stdout passing its limit, or by a cancel.
        let wake = DispatchSemaphore(value: 0)
        let exited = Flag()
        process.terminationHandler = { _ in
            exited.set()
            wake.signal()
        }
        let stdout = Stream(limit: maxOutputBytes) { wake.signal() }
        let stderr = Stream(limit: maxStderrBytes)
        process.standardOutput = stdout.pipe
        process.standardError = stderr.pipe
        defer {
            stdout.stop()
            stderr.stop()
        }
        guard cancellation?.attach(wake) ?? true else { return .cancelled }
        do {
            try process.run()
        } catch {
            return .notStarted
        }
        func stop() {
            process.terminate()
            let until = DispatchTime.now() + 1
            while !exited.isSet, wake.wait(timeout: until) == .success {}
        }
        let deadline = DispatchTime.now() + timeout
        while !exited.isSet {
            if wake.wait(timeout: deadline) == .timedOut {
                stop()
                return .timedOut
            }
            if stdout.overflowed {
                stop()
                return .tooLarge(stdout.data)
            }
            if cancellation?.isCancelled == true {
                stop()
                return .cancelled
            }
        }
        let drained = DispatchTime.now() + drainTimeout
        _ = stdout.endOfFile.wait(timeout: drained)
        _ = stderr.endOfFile.wait(timeout: drained)
        // The last chunks may pass the limit after the exit.
        if stdout.overflowed { return .tooLarge(stdout.data) }
        return .finished(Completion(status: process.terminationStatus, stdout: stdout.data, stderr: stderr.data))
    }

    /// Set once, read from any thread.
    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false

        func set() {
            lock.lock()
            value = true
            lock.unlock()
        }

        var isSet: Bool {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }

    /// One output pipe, read in chunks on the file handle's queue and collected for the caller. With a `limit`, what
    /// comes after it is read and dropped (the pipe never fills) and `onOverflow` is called once.
    private final class Stream: @unchecked Sendable {
        let pipe = Pipe()
        let endOfFile = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var collected = Data()
        private let limit: Int?
        private let onOverflow: (@Sendable () -> Void)?
        private var passedLimit = false

        init(limit: Int? = nil, onOverflow: (@Sendable () -> Void)? = nil) {
            self.limit = limit
            self.onOverflow = onOverflow
            pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                    self?.endOfFile.signal()
                } else {
                    self?.append(chunk)
                }
            }
        }

        /// No explicit close: a handler may still be running; the handle closes when the last reference goes.
        func stop() { pipe.fileHandleForReading.readabilityHandler = nil }

        private func append(_ chunk: Data) {
            lock.lock()
            guard !passedLimit else { return lock.unlock() }
            if let limit, collected.count + chunk.count > limit {
                passedLimit = true
                collected.append(chunk.prefix(limit - collected.count))
                lock.unlock()
                onOverflow?()
                return
            }
            collected.append(chunk)
            lock.unlock()
        }

        /// More than `limit` came.
        var overflowed: Bool {
            lock.lock()
            defer { lock.unlock() }
            return passedLimit
        }

        var data: Data {
            lock.lock()
            defer { lock.unlock() }
            return collected
        }
    }
}
#endif
