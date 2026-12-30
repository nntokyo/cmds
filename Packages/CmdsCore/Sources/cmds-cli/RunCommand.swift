import CmdsCore
import Darwin
import Foundation

// `cmds run`: runs a command, keeps its whole output in a file and prints a short result (#1434). For agents: what a
// command prints stays in their context and is paid for again on every later turn. It does not need the app.
extension CLI {
    static let runCommands: [Command] = [
        Command(name: "run", usage: "run [--lines N] [--match REGEX] [--timeout SECONDS] -- COMMAND [ARG…]",
                summary: "Run a command and print a short result; its whole output goes to a file.",
                details: """
                    For builds, tests and other commands that print a lot. Waits until the command ends and exits with its
                    status (128 + N after signal N, 124 after --timeout, 127 when it is not found). A command that prints more
                    than \(RunLog.maxOutputBytes / 1_000_000_000) GB is stopped (125). An output of up to
                    \(RunReport.wholeLimit) bytes is printed as it is. Of a longer one: the status, the time, the file, the first
                    \(RunReport.matchLimit) lines that look like a failure (only when the command failed) and the last \(RunReport.defaultLines) lines; about
                    \(RunReport.maxBytes) bytes at most, also with --json. Read more of it with `sed -n 120,160p FILE` or `grep`.

                    --lines N          last lines to print (0 to \(RunReport.maxLines))
                    --match REGEX      print the lines that match instead, also when the command succeeds
                                       (of each line the first \(OutputDigest.maxSearchedLineBytes / 1024) KB are searched)
                    --timeout SECONDS  stop the command and what it started after this time (default: none)

                    One argument with spaces is run by sh: cmds run -- 'npm ci && npm test'. Do not pipe the output into
                    tail or tee: sh then gives the status of the last command, and a failure looks like a success. stdout
                    and stderr go to the same file, readable only by you, in ~/Library/Caches/cmds/runs; its path is also
                    printed to stderr when the command takes longer than \(Int(ChildRun.announceAfter)) seconds. The newest \(RunLog.maxFiles) are kept, for up to
                    \(RunLog.maxDays) days and \(RunLog.maxTotalBytes / 1_000_000) MB; those of the last hour stay unless they pass \(RunLog.maxRecentBytes / 1_000_000_000) GB together.
                    What the command leaves running in the background is not stopped when it ends, and is named in the result.
                    A command that asks questions needs a terminal pane instead: it gets no terminal.
                    """,
                options: ["lines", "match", "timeout"]) { ctx in
            let usage = "cmds run [--lines N] [--match REGEX] [--timeout SECONDS] -- COMMAND [ARG…]"
            guard ctx.args.positionals.isEmpty, let command = ctx.args.rest, !command.isEmpty else { throw CLIError.usage("usage: \(usage)") }
            let lines = try ctx.args.int("lines") ?? RunReport.defaultLines
            guard (0...RunReport.maxLines).contains(lines) else {
                throw CLIError.usage("--lines expects a number from 0 to \(RunReport.maxLines)")
            }
            let timeout = try ctx.args.int("timeout")
            guard timeout.map({ (1...86400).contains($0) }) ?? true else {
                throw CLIError.usage("--timeout expects seconds from 1 to 86400")
            }
            let pattern = try ctx.args[option: "match"].map { text in
                do { return try NSRegularExpression(pattern: text) } catch { throw CLIError.usage("--match is not a valid regular expression") }
            }
            let log = try RunLog.create()
            let started = Date()
            var leftRunning = false
            let end = ChildRun.run(command, output: log.handle, timeout: timeout, onLeftRunning: { leftRunning = true }) {
                // An agent's tool may give up before the command ends: then this is the only way to the output.
                FileHandle.standardError.write(Data("cmds run: still running, output in \(log.path)\n".utf8))
            }
            let report = try RunReport(end: end, seconds: Date().timeIntervalSince(started), log: log, lines: lines, pattern: pattern,
                                       leftRunning: leftRunning)
            if ctx.json { ctx.printJSON(report.json) } else { print(report.text, terminator: "") }
            fflush(stdout)
            // The status is the command's, whatever it is: CLIError has only cmds' own.
            exit(end.exitCode)
        },
    ]
}

/// The file with the whole output of one run.
struct RunLog {
    static let maxFiles = 50
    static let maxDays = 7
    /// All kept logs together: they must not fill the disk.
    static let maxTotalBytes = 500_000_000
    /// Those of the last hour together: a runaway command tried again and again must not fill the disk either.
    static let maxRecentBytes = 5_000_000_000
    /// The most one command may print before it is stopped: a runaway one writes a gigabyte a second.
    static let maxOutputBytes = 1_000_000_000

    let path: String
    let handle: FileHandle

    static var folder: String { NSHomeDirectory() + "/Library/Caches/cmds/runs" }

    static func create(in folder: String = folder, now: Date = Date()) throws -> RunLog {
        do {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            throw CLIError.failure("cannot make \(folder): \(error.localizedDescription)")
        }
        var info = stat()
        // A link in its place would send the output, which can hold secrets, somewhere else.
        guard lstat(folder, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(), chmod(folder, 0o700) == 0 else {
            throw CLIError.failure("\(folder) is not a folder of yours")
        }
        prune(folder, now: now)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let path = "\(folder)/\(formatter.string(from: now))-\(UUID().uuidString.prefix(8).lowercased()).log"
        let descriptor = open(path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_APPEND | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw CLIError.failure("cannot write \(path): \(String(cString: strerror(errno)))") }
        // Held as long as this run or something it started has the file open: `prune` leaves it alone.
        flock(descriptor, LOCK_SH | LOCK_NB)
        return RunLog(path: path, handle: FileHandle(fileDescriptor: descriptor, closeOnDealloc: true))
    }

    /// An agent was just told to read these.
    static let keptSeconds: TimeInterval = 3600

    /// Removes logs that are too old or too many, with room for the next. None in use, and none of the
    /// last hour while those are not more than `maxRecentBytes`.
    static func prune(_ folder: String, now: Date, maxTotalBytes: Int = maxTotalBytes, maxRecentBytes: Int = maxRecentBytes) {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".log") }
        let files = names.compactMap { name -> (path: String, changed: Date, size: Int)? in
            let path = "\(folder)/\(name)"
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
                  let changed = attributes[.modificationDate] as? Date else { return nil }
            return (path, changed, attributes[.size] as? Int ?? 0)
        }.sorted { $0.changed > $1.changed }
        var kept = 0
        var total = 0
        for file in files {
            let age = now.timeIntervalSince(file.changed)
            let fits = kept < maxFiles - 1 && total + file.size <= maxTotalBytes && age <= Double(maxDays) * 86400
            let isRecent = age < keptSeconds && total + file.size <= maxRecentBytes
            if fits || isRecent || !removeUnused(file.path) {
                kept += 1
                total += file.size
            }
        }
    }

    /// False when a run still has it open.
    private static func removeUnused(_ path: String) -> Bool {
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        return flock(descriptor, LOCK_EX | LOCK_NB) == 0 && unlink(path) == 0
    }
}

/// A command in its own session, so that a time limit or a signal ends what it started too.
enum ChildRun {
    enum End: Equatable {
        case exited(Int32)
        case signalled(Int32)
        case timedOut
        case tooMuchOutput

        var exitCode: Int32 {
            switch self {
            case .exited(let status): return status
            case .signalled(let signal): return 128 + signal
            case .timedOut: return 124
            case .tooMuchOutput: return 125
            }
        }
    }

    /// How long the command has to end by itself after SIGTERM.
    static let grace: TimeInterval = 5
    static let announceAfter: TimeInterval = 10

    /// `onLong` is called once when the command still runs after `announceAfter`, `onLeftRunning` when the command ended by
    /// itself and something it started did not.
    @discardableResult
    static func run(_ command: [String], output: FileHandle, timeout: Int?, maxOutputBytes: Int = RunLog.maxOutputBytes,
                    onLeftRunning: () -> Void = {}, onLong: () -> Void = {}) -> End {
        // `cmds run -- 'a | b'`: one word with spaces is a shell line.
        let words = command.count == 1 && command[0].contains(where: \.isWhitespace) ? ["/bin/sh", "-c", command[0]] : command
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        // The command has no terminal (its own session): a program that asks for a password fails instead of waiting.
        if isatty(STDIN_FILENO) == 1 {
            posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        } else {
            posix_spawn_file_actions_addinherit_np(&actions, STDIN_FILENO)
        }
        posix_spawn_file_actions_adddup2(&actions, output.fileDescriptor, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&actions, output.fileDescriptor, STDERR_FILENO)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var defaults = sigset_t()
        sigemptyset(&defaults)
        let forwarded = [SIGINT, SIGTERM, SIGHUP]
        forwarded.forEach { sigaddset(&defaults, $0) }
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_CLOEXEC_DEFAULT))

        // Caught before the start: a signal in between is passed on as soon as there is a command.
        forwarded.forEach { signal($0, SIG_IGN) }
        let queue = DispatchQueue(label: "cmds.run")
        let target = Target()
        let sources = forwarded.map { number in
            let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
            source.setEventHandler { target.pass(number) }
            source.resume()
            return source
        }
        defer {
            sources.forEach { $0.cancel() }
            forwarded.forEach { signal($0, SIG_DFL) }
        }
        var arguments: [UnsafeMutablePointer<CChar>?] = words.map { strdup($0) } + [nil]
        defer { arguments.forEach { free($0) } }
        var pid: pid_t = 0
        let failure = posix_spawnp(&pid, words[0], &actions, &attributes, &arguments, environ)
        guard failure == 0 else {
            let text = "cmds: cannot run \(words[0]): \(String(cString: strerror(failure)))\n"
            output.write(Data(text.utf8))
            return .exited(failure == ENOENT ? 127 : 126)
        }

        let group = pid
        queue.sync { target.start(group) }
        let ended = DispatchSemaphore(value: 0)
        var status: Int32 = 0
        let waiter = Thread {
            while waitpid(group, &status, 0) == -1, errno == EINTR {}
            ended.signal()
        }
        waiter.start()
        func isAlive() -> Bool { kill(-group, 0) == 0 }
        func isTooMuch() -> Bool {
            var info = stat()
            return fstat(output.fileDescriptor, &info) == 0 && info.st_size > maxOutputBytes
        }
        /// Until the whole group is gone, or `limit` seconds.
        func waitForGroup(_ limit: TimeInterval) {
            let until = Date().addingTimeInterval(limit)
            while isAlive(), !isTooMuch(), Date() < until { usleep(50_000) }
        }
        let started = Date()
        var announced = false
        // Ends with the command, the time limit or the size limit.
        while ended.wait(timeout: .now() + min(0.25, timeout.map { max(0, Double($0) - Date().timeIntervalSince(started)) } ?? 0.25)) == .timedOut {
            if isTooMuch() {
                // At once: in the time to clean up it could write gigabytes more.
                kill(-group, SIGKILL)
                ended.wait()
                return .tooMuchOutput
            }
            let elapsed = Date().timeIntervalSince(started)
            if let timeout, elapsed >= Double(timeout) {
                kill(-group, SIGTERM)
                // The whole group gets the time to clean up, not only the shell that started it.
                waitForGroup(grace)
                if isAlive() { kill(-group, SIGKILL) }
                ended.wait()
                return .timedOut
            }
            if !announced, elapsed >= announceAfter {
                announced = true
                onLong()
            }
        }
        // A moment for the other programs of a pipe, which end just after the last one.
        waitForGroup(0.2)
        if isAlive() { onLeftRunning() }
        let signalNumber = status & 0x7F
        return signalNumber == 0 ? .exited((status >> 8) & 0xFF) : .signalled(signalNumber)
    }

    /// Where signals go; used on one queue only.
    private final class Target: @unchecked Sendable {
        private var group: pid_t?
        private var waiting: [Int32] = []

        func pass(_ number: Int32) {
            if let group { kill(-group, number) } else { waiting.append(number) }
        }

        func start(_ group: pid_t) {
            self.group = group
            waiting.forEach { kill(-group, $0) }
        }
    }
}

/// What `cmds run` prints.
struct RunReport {
    /// An output up to this size is printed whole: a summary would not be shorter.
    static let wholeLimit = 2000
    /// The most that is printed, about 1,000 tokens.
    static let maxBytes = 4000
    static let matchLimit = 15
    static let defaultLines = 15
    static let maxLines = 200

    let end: ChildRun.End
    let seconds: TimeInterval
    let path: String
    /// The whole output, when it is short.
    let whole: String?
    let digest: OutputDigest
    let showsMatches: Bool
    let leftRunning: Bool

    init(end: ChildRun.End, seconds: TimeInterval, log: RunLog, lines: Int, pattern: NSRegularExpression?,
         leftRunning: Bool = false) throws {
        self.leftRunning = leftRunning
        self.end = end
        self.seconds = seconds
        path = log.path
        showsMatches = pattern != nil || end != .exited(0)
        let matcher: (String) -> Bool = pattern.map { regex in
            { regex.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }
        } ?? OutputDigest.looksLikeFailure
        var digest = OutputDigest(tailLimit: lines, matchLimit: Self.matchLimit, isMatch: showsMatches ? matcher : nil)
        // The open file, not its path, and only up to its size now: something left running may write on for ever.
        var info = stat()
        let descriptor = log.handle.fileDescriptor
        guard fstat(descriptor, &info) == 0 else { throw CLIError.failure("cannot read \(path)") }
        var start = Data()
        var buffer = Data(count: 1 << 20)
        var offset: off_t = 0
        while offset < info.st_size {
            let wanted = min(buffer.count, Int(info.st_size - offset))
            let count = buffer.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress, wanted, offset) }
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }
            autoreleasepool {
                let chunk = buffer.prefix(count)
                if start.count <= Self.wholeLimit { start.append(chunk.prefix(Self.wholeLimit + 1)) }
                digest.append(chunk)
            }
            offset += off_t(count)
        }
        digest.finish()
        self.digest = digest
        whole = pattern == nil && digest.byteCount <= Self.wholeLimit ? String(decoding: start, as: UTF8.self) : nil
    }

    var statusText: String {
        switch end {
        case .exited(let status): return "exit \(status)"
        case .signalled(let number): return "ended by signal \(number)"
        case .timedOut: return "stopped at the time limit"
        case .tooMuchOutput: return "stopped: it printed too much (exit 125)"
        }
    }

    /// The lines that fit into `bytes`: first the matches, then as many of the last lines as there is room for. A match
    /// that is left out of the last lines for want of room is among the matches.
    private func shown(bytes: Int) -> (matches: [OutputDigest.Line], tail: [OutputDigest.Line]) {
        let all = showsMatches ? digest.matches : []
        let reserved = Self.fitted(all, bytes: bytes / 2, fromEnd: false)
        let tail = Self.fitted(digest.tail, bytes: bytes - Self.size(reserved), fromEnd: true)
        let firstOfTail = tail.first?.number ?? .max
        return (reserved.filter { $0.number < firstOfTail }, tail)
    }

    var text: String {
        let head = "\(statusText) · \(String(format: "%.1f", seconds)) s"
        let left = leftRunning ? "something it started is still running and can write on to \(path)\n" : ""
        if let whole {
            return whole + (whole.isEmpty || whole.hasSuffix("\n") ? "" : "\n") + head + "\n" + left
        }
        var text = "\(head) · \(digest.lineCount) lines, \(digest.byteCount) bytes in \(path)\n" + left
        // 100: the two headings.
        let (matches, tail) = shown(bytes: Self.maxBytes - text.utf8.count - 100)
        if showsMatches, digest.matchCount > 0 {
            text += "matching lines: \(digest.matchCount)" + (matches.isEmpty ? ", among the last lines\n" : ", the first:\n")
            text += matches.map(Self.printed).joined()
        } else if showsMatches {
            text += "no matching lines\n"
        }
        if !tail.isEmpty { text += "last \(tail.count) lines:\n" + tail.map(Self.printed).joined() }
        return text
    }

    private static func printed(_ line: OutputDigest.Line) -> String { "\(line.number): \(line.text)\n" }

    private static func size(_ lines: [OutputDigest.Line]) -> Int { lines.reduce(0) { $0 + printed($1).utf8.count } }

    /// As many lines as fit in `bytes`, from the start or the end.
    private static func fitted(_ lines: [OutputDigest.Line], bytes: Int, fromEnd: Bool) -> [OutputDigest.Line] {
        var room = bytes
        let kept = (fromEnd ? lines.reversed() : lines).prefix { line in
            room -= printed(line).utf8.count
            return room >= 0
        }
        return fromEnd ? kept.reversed() : Array(kept)
    }

    var json: JSONValue {
        func list(_ lines: [OutputDigest.Line]) -> JSONValue {
            .array(lines.map { .object(["line": .number(Double($0.number)), "text": .string($0.text)]) })
        }
        func object(room: Int) -> JSONValue {
            let (matches, tail) = shown(bytes: room)
            return .object([
                "exitCode": .number(Double(end.exitCode)), "timedOut": .bool(end == .timedOut), "seconds": .number((seconds * 10).rounded() / 10),
                "path": .string(path), "leftRunning": .bool(leftRunning), "lines": .number(Double(digest.lineCount)), "bytes": .number(Double(digest.byteCount)),
                "matchCount": .number(Double(digest.matchCount)), "matches": list(matches), "tail": list(tail),
            ])
        }
        // Names and escapes around each line take room too, for short lines more than the lines: measured, not guessed.
        var room = Self.maxBytes
        var result = object(room: room)
        while room > 100, encodeJSON(result, pretty: true).utf8.count > Self.maxBytes {
            room = room * 3 / 4
            result = object(room: room)
        }
        return result
    }
}
