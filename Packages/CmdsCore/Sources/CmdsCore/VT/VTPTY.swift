import CVTPTY
import Darwin
import Dispatch
#if os(macOS)
// macOS only: the iOS app runs no local programs.

// The process side of the own terminal engine (#1047, docs/internals/terminal-engine.md stage 3): a pseudo-terminal
// with the program on it, set up as libghostty sets it up on macOS (pty.zig, Command.zig, termio/Exec.zig): IUTF8 on,
// the master kept from the child, a new session with the tty as its controlling terminal, the usual signals back to
// their defaults, and the shell started through login(1). The fork and what the child does before exec are C (CVTPTY),
// so no Swift code runs after a fork.

/// A size for the pty: cells and pixels.
public struct VTPTYSize: Sendable, Equatable {
    public var rows: UInt16, columns: UInt16, pixelWidth: UInt16, pixelHeight: UInt16

    public init(rows: UInt16, columns: UInt16, pixelWidth: UInt16 = 0, pixelHeight: UInt16 = 0) {
        self.rows = rows
        self.columns = columns
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }

    var winsize: Darwin.winsize {
        Darwin.winsize(ws_row: rows, ws_col: columns, ws_xpixel: pixelWidth, ws_ypixel: pixelHeight)
    }
}

/// A program running on a pseudo-terminal. The owner reads `masterFD` (output) and writes input with `write`.
/// `masterFD` is closed when the VTPTY is released: whoever reads it must hold the VTPTY (as VTSession does).
public final class VTPTY: @unchecked Sendable {
    /// How the program ended.
    public enum ExitStatus: Sendable, Equatable {
        case exited(Int32)
        case signaled(Int32)
    }

    /// A system call that failed, with its errno.
    public struct Failure: Error, CustomStringConvertible, Equatable {
        public let call: String
        public let code: Int32
        public var description: String { "\(call): \(String(cString: strerror(code)))" }
    }

    public let masterFD: Int32
    public let pid: pid_t
    private let lock = VTLock()
    /// Keeps writes whole: keys and the terminal's replies come from different threads.
    private let writeLock = VTLock()
    private var status: ExitStatus?

    /// Starts `arguments[0]` at `executable` on a new pty of `size`. `environment` is the whole environment
    /// ("NAME=value"); `workingDirectory` nil keeps the caller's.
    public init(executable: String, arguments: [String], environment: [String], workingDirectory: String?,
                size: VTPTYSize) throws {
        guard !arguments.isEmpty else { throw Failure(call: "spawn", code: EINVAL) }
        // Both ends are opened close-on-exec and never as our controlling terminal, so no other program this app
        // starts can inherit them; the child opens the tty again by name.
        let master = posix_openpt(O_RDWR | O_NOCTTY | O_CLOEXEC)
        guard master >= 0 else { throw Failure(call: "posix_openpt", code: errno) }
        var ok = false
        defer { if !ok { close(master) } }
        guard grantpt(master) == 0 else { throw Failure(call: "grantpt", code: errno) }
        guard unlockpt(master) == 0 else { throw Failure(call: "unlockpt", code: errno) }
        var nameBuffer = [CChar](repeating: 0, count: 128)
        let named = ptsname_r(master, &nameBuffer, nameBuffer.count) // thread-safe, unlike ptsname
        guard named == 0 else { throw Failure(call: "ptsname_r", code: errno) }
        let name = String(cString: nameBuffer)
        // The size and modes are set on the tty (macOS refuses them on a master whose tty was never opened); it
        // stays open until the child has its own.
        let slave = open(name, O_RDWR | O_NOCTTY | O_CLOEXEC)
        guard slave >= 0 else { throw Failure(call: "open tty", code: errno) }
        defer { close(slave) }
        var window = size.winsize
        guard ioctl(slave, TIOCSWINSZ, &window) == 0 else { throw Failure(call: "TIOCSWINSZ", code: errno) }
        // UTF-8 input editing (erase removes a whole character); off by default on macOS.
        var attributes = termios()
        guard tcgetattr(slave, &attributes) == 0 else { throw Failure(call: "tcgetattr", code: errno) }
        attributes.c_iflag |= tcflag_t(IUTF8)
        guard tcsetattr(slave, TCSANOW, &attributes) == 0 else { throw Failure(call: "tcsetattr", code: errno) }

        let argv = arguments.map { strdup($0) } + [nil]
        let envp = environment.map { strdup($0) } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        guard !argv.dropLast().contains(nil), !envp.dropLast().contains(nil) else {
            throw Failure(call: "strdup", code: ENOMEM)
        }
        // fork, a new session with the tty as its controlling terminal, exec (CVTPTY: posix_spawn cannot make a
        // controlling terminal on macOS, and without one the program gets no SIGWINCH, no ^C and no job control).
        var child: pid_t = 0
        let result = cmds_vt_spawn(executable, argv, envp, name, workingDirectory, &child)
        guard result == 0 else { throw Failure(call: "spawn", code: result) }
        masterFD = master
        pid = child
        ok = true
    }

    deinit {
        close(masterFD)
        // A program still running (it may take a moment to end after the hangup, or ignore it) is reaped when it
        // ends, so it does not stay a zombie.
        let ended = lock.withLock { status ?? Self.reap(pid, block: false) }
        if ended == nil { Self.reapWhenEnded(pid) }
    }

    /// A new size: the program gets SIGWINCH.
    public func resize(_ size: VTPTYSize) throws {
        var window = size.winsize
        guard ioctl(masterFD, TIOCSWINSZ, &window) == 0 else { throw Failure(call: "TIOCSWINSZ", code: errno) }
    }

    /// Writes all the bytes (input for the program), waiting while the pty's buffer is full.
    public func write(_ bytes: [UInt8]) throws {
        try writeLock.withLock {
            var offset = 0
            while offset < bytes.count {
                let written = bytes[offset...].withUnsafeBytes { Darwin.write(masterFD, $0.baseAddress, $0.count) }
                if written < 0 {
                    if errno == EINTR { continue }
                    guard errno == EAGAIN else { throw Failure(call: "write", code: errno) }
                    // Only if someone made the master non-blocking: wait until it takes more.
                    var pending = pollfd(fd: masterFD, events: Int16(POLLOUT), revents: 0)
                    let ready = poll(&pending, 1, 100)
                    if ready < 0, errno != EINTR { throw Failure(call: "poll", code: errno) }
                    if pending.revents & Int16(POLLERR | POLLHUP | POLLNVAL) != 0 { throw Failure(call: "write", code: EIO) }
                    continue
                }
                guard written > 0 else { throw Failure(call: "write", code: EIO) }
                offset += written
            }
        }
    }

    /// Whether the program reads a line without showing it, most likely a password (`termio/Exec.zig`).
    var readsPassword: Bool {
        var attributes = termios()
        guard tcgetattr(masterFD, &attributes) == 0 else { return false }
        return attributes.c_lflag & tcflag_t(ICANON) != 0 && attributes.c_lflag & tcflag_t(ECHO) == 0
    }

    /// The process group in the foreground of the tty (the shell, or the command it runs); nil once it is gone.
    public var foregroundProcessGroup: pid_t? {
        let group = tcgetpgrp(masterFD)
        return group > 0 ? group : nil
    }

    /// How the program ended; nil while it runs (or, with `wait`, blocks until it ends).
    public func exitStatus(wait: Bool = false) -> ExitStatus? {
        if wait, lock.withLock({ status == nil }) {
            // Waits for the end without reaping and without the lock, so `signal` and other callers never block
            // behind it; the reaping below happens under the lock.
            var info = siginfo_t()
            while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) < 0 {
                if errno != EINTR { break }
            }
        }
        return lock.withLock {
            if status == nil { status = Self.reap(pid, block: false) }
            return status
        }
    }

    /// It is no child of this process any more: something else reaped it, or a debugger has it for now. False while it
    /// runs, while it is ending and once it can be reaped.
    var isLost: Bool {
        lock.withLock {
            var info = siginfo_t()
            return status == nil && waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT | WNOHANG) < 0 && errno == ECHILD
        }
    }

    /// Sends a signal to the program's process group, as libghostty's killPid does with SIGHUP when a terminal
    /// closes. Checked and sent under the lock, so the pid cannot be reaped (and reused) in between.
    public func signal(_ signal: Int32) {
        lock.withLock {
            if status == nil { status = Self.reap(pid, block: false) }
            if status == nil { _ = killpg(pid, signal) }
        }
    }

    /// Reaps `pid` once it exits, without a thread waiting for it (the source keeps itself alive until then).
    static func reapWhenEnded(_ pid: pid_t) {
        // One after the other, and never again once reaped: the pid may be another program's by then.
        let queue = DispatchQueue(label: "cmds.vt.pty.reap", target: .global(qos: .utility))
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        source.setEventHandler {
            guard !source.isCancelled else { return }
            // macOS tells the end a moment before the program can be reaped, and only once, so this waits for it
            // (#1213). The tty is closed already: the program does not wait for its output to be read.
            _ = reap(pid, block: true)
            source.cancel()
        }
        source.resume()
        // It may have ended before the source was watching.
        queue.async { if !source.isCancelled, reap(pid, block: false) != nil { source.cancel() } }
    }

    /// waitpid for an ended program: its status, or nil while it runs (or is only stopped).
    static func reap(_ pid: pid_t, block: Bool) -> ExitStatus? {
        var raw: Int32 = 0
        while true {
            let result = waitpid(pid, &raw, block ? 0 : WNOHANG)
            if result < 0, errno == EINTR { continue }
            guard result == pid else { return nil }
            return decode(raw)
        }
    }

    /// A wait status: exited or killed; nil when it only reports a stop (0x7F in the low bits).
    static func decode(_ raw: Int32) -> ExitStatus? {
        let low = raw & 0x7F
        if low == 0 { return .exited((raw >> 8) & 0xFF) }
        if low == 0x7F { return nil }
        return .signaled(low)
    }
}

/// A mutex (CmdsCore's VT files do not use Foundation here). The pthread mutex lives at a fixed address of its own,
/// outside Swift's exclusive-access rules for stored properties.
final class VTLock: @unchecked Sendable {
    private let mutex: UnsafeMutablePointer<pthread_mutex_t>
    init() {
        mutex = .allocate(capacity: 1)
        mutex.initialize(to: pthread_mutex_t())
        pthread_mutex_init(mutex, nil)
    }
    deinit {
        pthread_mutex_destroy(mutex)
        mutex.deinitialize(count: 1)
        mutex.deallocate()
    }
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        pthread_mutex_lock(mutex)
        defer { pthread_mutex_unlock(mutex) }
        return try body()
    }
}

/// The command line libghostty runs on macOS (termio/Exec.zig `execCommand`): login(1) without a password (`-f`),
/// keeping the environment (`-p`) and without changing to the home folder (`-l`), quiet (`-q`) when ~/.hushlogin
/// exists. A shell command goes through bash's `exec -l`, so the shell is a login shell.
public enum VTShellCommand {
    public static func login(user: String, hushlogin: Bool, shell command: String) -> [String] {
        prefix(user, hushlogin) + ["/bin/bash", "--noprofile", "--norc", "-c", "exec -l \(command)"]
    }

    public static func login(user: String, hushlogin: Bool, direct arguments: [String]) -> [String] {
        prefix(user, hushlogin) + arguments
    }

    /// For the user running this process: their name and whether their home folder has a .hushlogin; nil when the
    /// account cannot be read (libghostty then runs the command without login).
    public static func currentUser() -> (name: String, hushlogin: Bool)? {
        // getpwuid_r: getpwuid's buffer is shared by every thread.
        var entry = passwd(), found: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: 1024)
        while true {
            let code = getpwuid_r(getuid(), &entry, &buffer, buffer.count, &found)
            if code == ERANGE, buffer.count < 1 << 20 { buffer = [CChar](repeating: 0, count: buffer.count * 4); continue }
            guard code == 0, found != nil else { return nil }
            break
        }
        guard let name = entry.pw_name.map({ String(cString: $0) }) else { return nil }
        let home = entry.pw_dir.map { String(cString: $0) }
        let hush = home.map { access($0 + "/.hushlogin", F_OK) == 0 } ?? false
        return (name, hush)
    }

    private static func prefix(_ user: String, _ hushlogin: Bool) -> [String] {
        ["/usr/bin/login"] + (hushlogin ? ["-q"] : []) + ["-flp", user]
    }
}
#endif
