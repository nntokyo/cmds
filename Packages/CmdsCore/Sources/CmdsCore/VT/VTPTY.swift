import Darwin

// The process side of the own terminal engine (#1047, docs/internals/terminal-engine.md stage 3): a pseudo-terminal
// with the program on it, set up as libghostty sets it up on macOS (pty.zig, Command.zig, termio/Exec.zig): IUTF8 on,
// the master kept from the child, a new session with the tty as its controlling terminal, the usual signals back to
// their defaults, and the shell started through login(1). posix_spawn does it all, so no Swift code runs after a fork.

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

    /// The signals libghostty resets in the child before exec (pty.zig `childPreExec`).
    static let defaultSignals: [Int32] = [SIGABRT, SIGALRM, SIGBUS, SIGCHLD, SIGFPE, SIGHUP, SIGILL, SIGINT, SIGPIPE,
                                          SIGSEGV, SIGTRAP, SIGTERM, SIGQUIT]

    public let masterFD: Int32
    public let pid: pid_t
    private let lock = VTLock()
    private var status: ExitStatus?

    /// Starts `arguments[0]` at `executable` on a new pty of `size`. `environment` is the whole environment
    /// ("NAME=value"); `workingDirectory` nil keeps the caller's.
    public init(executable: String, arguments: [String], environment: [String], workingDirectory: String?,
                size: VTPTYSize) throws {
        var master: Int32 = -1, slave: Int32 = -1
        var window = size.winsize
        guard openpty(&master, &slave, nil, nil, &window) == 0 else { throw Failure(call: "openpty", code: errno) }
        defer { close(slave) } // the child opens the tty by name; this end is not needed
        var ok = false
        defer { if !ok { close(master) } }
        // Only the child's end is inherited; the master stays with us.
        _ = fcntl(master, F_SETFD, fcntl(master, F_GETFD) | FD_CLOEXEC)
        // UTF-8 input editing (erase removes a whole character); off by default on macOS.
        var attributes = termios()
        guard tcgetattr(master, &attributes) == 0 else { throw Failure(call: "tcgetattr", code: errno) }
        attributes.c_iflag |= tcflag_t(IUTF8)
        guard tcsetattr(master, TCSANOW, &attributes) == 0 else { throw Failure(call: "tcsetattr", code: errno) }
        guard let name = ptsname(master).map({ String(cString: $0) }) else {
            throw Failure(call: "ptsname", code: errno)
        }

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        // A new session; every descriptor not named below is closed in the child.
        let flags = Int32(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK)
        posix_spawnattr_setflags(&attr, Int16(flags))
        var defaults = sigset_t(), empty = sigset_t()
        sigemptyset(&defaults)
        sigemptyset(&empty)
        for signal in Self.defaultSignals { sigaddset(&defaults, signal) }
        posix_spawnattr_setsigdefault(&attr, &defaults)
        posix_spawnattr_setsigmask(&attr, &empty)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        if let workingDirectory { posix_spawn_file_actions_addchdir_np(&actions, workingDirectory) }
        // Opened by the new session's leader, the tty becomes its controlling terminal.
        posix_spawn_file_actions_addopen(&actions, 0, name, O_RDWR, 0)
        posix_spawn_file_actions_adddup2(&actions, 0, 1)
        posix_spawn_file_actions_adddup2(&actions, 0, 2)

        let argv = arguments.map { strdup($0) } + [nil]
        let envp = environment.map { strdup($0) } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var child: pid_t = 0
        let result = posix_spawn(&child, executable, &actions, &attr, argv, envp)
        guard result == 0 else { throw Failure(call: "posix_spawn", code: result) }
        masterFD = master
        pid = child
        ok = true
    }

    deinit {
        close(masterFD)
        _ = exitStatus() // reap it if it already ended
    }

    /// A new size: the program gets SIGWINCH.
    public func resize(_ size: VTPTYSize) throws {
        var window = size.winsize
        guard ioctl(masterFD, TIOCSWINSZ, &window) == 0 else { throw Failure(call: "TIOCSWINSZ", code: errno) }
    }

    /// Writes all the bytes (input for the program), waiting while the pty's buffer is full.
    public func write(_ bytes: [UInt8]) throws {
        var offset = 0
        while offset < bytes.count {
            let written = bytes[offset...].withUnsafeBytes { Darwin.write(masterFD, $0.baseAddress, $0.count) }
            if written < 0 {
                if errno == EINTR { continue }
                if errno == EAGAIN {
                    var pending = pollfd(fd: masterFD, events: Int16(POLLOUT), revents: 0)
                    _ = poll(&pending, 1, 100)
                    continue
                }
                throw Failure(call: "write", code: errno)
            }
            offset += written
        }
    }

    /// The process group in the foreground of the tty (the shell, or the command it runs); nil once it is gone.
    public var foregroundProcessGroup: pid_t? {
        let group = tcgetpgrp(masterFD)
        return group > 0 ? group : nil
    }

    /// How the program ended; nil while it runs (or, with `wait`, blocks until it ends).
    public func exitStatus(wait: Bool = false) -> ExitStatus? {
        lock.withLock {
            if let status { return status }
            var raw: Int32 = 0
            var result: pid_t
            repeat { result = waitpid(pid, &raw, wait ? 0 : WNOHANG) } while result < 0 && errno == EINTR
            guard result == pid else { return nil }
            let signal = raw & 0x7F
            status = signal == 0 ? .exited((raw >> 8) & 0xFF) : .signaled(signal)
            return status
        }
    }

    /// Sends a signal to the program's whole process group (as closing a terminal does with SIGHUP).
    public func signal(_ signal: Int32) {
        if exitStatus() == nil { _ = killpg(pid, signal) }
    }
}

/// A mutex for the exit status (CmdsCore's VT files do not use Foundation here).
final class VTLock: @unchecked Sendable {
    private var mutex = pthread_mutex_t()
    init() { pthread_mutex_init(&mutex, nil) }
    deinit { pthread_mutex_destroy(&mutex) }
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        pthread_mutex_lock(&mutex)
        defer { pthread_mutex_unlock(&mutex) }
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
        guard let entry = getpwuid(getuid()), let name = entry.pointee.pw_name.map({ String(cString: $0) }) else {
            return nil
        }
        let home = entry.pointee.pw_dir.map { String(cString: $0) }
        let hush = home.map { access($0 + "/.hushlogin", F_OK) == 0 } ?? false
        return (name, hush)
    }

    private static func prefix(_ user: String, _ hushlogin: Bool) -> [String] {
        ["/usr/bin/login"] + (hushlogin ? ["-q"] : []) + ["-flp", user]
    }
}
