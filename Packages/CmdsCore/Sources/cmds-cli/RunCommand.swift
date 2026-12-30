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
                    status (128 + N after signal N, 124 after --timeout, 127 when it is not found). An output of up to
                    \(RunReport.wholeLimit) bytes is printed as it is. Of a longer one: the status, the time, the file, the first
                    \(RunReport.matchLimit) lines that look like a failure (only when the command failed) and the last \(RunReport.defaultLines) lines; about
                    \(RunReport.maxBytes) bytes at most. Read more of it with `sed -n 120,160p FILE` or `grep`.

                    --lines N          last lines to print (0 to \(RunReport.maxLines))
                    --match REGEX      print the lines that match instead, also when the command succeeds
                    --timeout SECONDS  stop the command and what it started after this time (default: none)

                    One argument with spaces is run by sh: cmds run -- 'make 2>&1 | tee log'. stdout and stderr go to the
                    same file, readable only by you, in ~/Library/Caches/cmds/runs. The newest \(RunLog.maxFiles) are kept, for up to
                    \(RunLog.maxDays) days and \(RunLog.maxTotalBytes / 1_000_000) MB. A command that asks questions needs a terminal pane instead: it gets no terminal.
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
            let end = try ChildRun.run(command, output: log.handle, timeout: timeout)
            let report = try RunReport(end: end, seconds: Date().timeIntervalSince(started), path: log.path, lines: lines, pattern: pattern)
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
        return RunLog(path: path, handle: FileHandle(fileDescriptor: descriptor, closeOnDealloc: true))
    }

    /// Removes logs that are too old or too many, with room for the next. A run that still writes keeps its open file.
    static func prune(_ folder: String, now: Date, maxTotalBytes: Int = maxTotalBytes) {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".log") }
        let files = names.compactMap { name -> (path: String, changed: Date, size: Int)? in
            let path = "\(folder)/\(name)"
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
                  let changed = attributes[.modificationDate] as? Date else { return nil }
            return (path, changed, attributes[.size] as? Int ?? 0)
        }.sorted { $0.changed > $1.changed }
        var total = 0
        for (index, file) in files.enumerated() {
            total += file.size
            if index >= maxFiles - 1 || total > maxTotalBytes || now.timeIntervalSince(file.changed) > Double(maxDays) * 86400 {
                unlink(file.path)
            }
        }
    }
}

/// A command in its own process group, so that a time limit or a signal ends what it started too.
enum ChildRun {
    enum End: Equatable {
        case exited(Int32)
        case signalled(Int32)
        case timedOut

        var exitCode: Int32 {
            switch self {
            case .exited(let status): return status
            case .signalled(let signal): return 128 + signal
            case .timedOut: return 124
            }
        }
    }

    /// How long the command has to end by itself after SIGTERM.
    static let grace: TimeInterval = 5

    static func run(_ command: [String], output: FileHandle, timeout: Int?) throws -> End {
        // `cmds run -- 'a | b'`: one word with spaces is a shell line.
        let words = command.count == 1 && command[0].contains(where: \.isWhitespace) ? ["/bin/sh", "-c", command[0]] : command
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        // In a group of its own the command cannot read the terminal: it would be stopped for good.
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
        posix_spawnattr_setpgroup(&attributes, 0)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_CLOEXEC_DEFAULT))

        // Caught before the start: a signal in between must not leave the command behind.
        forwarded.forEach { signal($0, SIG_IGN) }
        defer { forwarded.forEach { signal($0, SIG_DFL) } }
        var arguments: [UnsafeMutablePointer<CChar>?] = words.map { strdup($0) } + [nil]
        defer { arguments.forEach { free($0) } }
        var pid: pid_t = 0
        let failure = posix_spawnp(&pid, words[0], &actions, &attributes, &arguments, environ)
        guard failure == 0 else {
            let text = "cmds: cannot run \(words[0]): \(String(cString: strerror(failure)))\n"
            output.write(Data(text.utf8))
            return .exited(failure == ENOENT ? 127 : 126)
        }

        let queue = DispatchQueue(label: "cmds.run")
        let group = pid
        let sources = forwarded.map { number in
            let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
            source.setEventHandler { kill(-group, number) }
            source.resume()
            return source
        }
        defer { sources.forEach { $0.cancel() } }
        let ended = DispatchSemaphore(value: 0)
        var status: Int32 = 0
        let waiter = Thread {
            while waitpid(group, &status, 0) == -1, errno == EINTR {}
            ended.signal()
        }
        waiter.start()
        if let timeout, ended.wait(timeout: .now() + .seconds(timeout)) == .timedOut {
            kill(-group, SIGTERM)
            let endedItself = ended.wait(timeout: .now() + grace) == .success
            // Also what the command started and left behind.
            kill(-group, SIGKILL)
            if !endedItself { ended.wait() }
            return .timedOut
        } else if timeout == nil {
            ended.wait()
        }
        let signalNumber = status & 0x7F
        return signalNumber == 0 ? .exited((status >> 8) & 0xFF) : .signalled(signalNumber)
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

    init(end: ChildRun.End, seconds: TimeInterval, path: String, lines: Int, pattern: NSRegularExpression?) throws {
        self.end = end
        self.seconds = seconds
        self.path = path
        showsMatches = pattern != nil || end != .exited(0)
        guard let file = FileHandle(forReadingAtPath: path) else { throw CLIError.failure("cannot read \(path)") }
        let matcher: (String) -> Bool = pattern.map { regex in
            { regex.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }
        } ?? OutputDigest.looksLikeFailure
        var digest = OutputDigest(tailLimit: lines, matchLimit: Self.matchLimit, isMatch: showsMatches ? matcher : nil)
        var start = Data()
        while true {
            let isEnd = try autoreleasepool {
                guard let chunk = try file.read(upToCount: 1 << 20), !chunk.isEmpty else { return true }
                if start.count <= Self.wholeLimit { start.append(chunk.prefix(Self.wholeLimit + 1)) }
                digest.append(chunk)
                return false
            }
            if isEnd { break }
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
        }
    }

    /// Matching lines that the last lines do not show already.
    private var shownMatches: [OutputDigest.Line] {
        guard showsMatches else { return [] }
        let firstOfTail = digest.tail.first?.number ?? .max
        return digest.matches.filter { $0.number < firstOfTail }
    }

    var text: String {
        let head = "\(statusText) · \(String(format: "%.1f", seconds)) s"
        if let whole {
            return whole + (whole.isEmpty || whole.hasSuffix("\n") ? "" : "\n") + head + "\n"
        }
        let title = "\(head) · \(digest.lineCount) lines, \(digest.byteCount) bytes in \(path)\n"
        // Each part has its own room, so that long lines of one cannot push the other out.
        var text = title
        let matches = shownMatches
        if !matches.isEmpty {
            let (body, shown) = Self.fitted(matches, bytes: Self.maxBytes / 2, fromEnd: false)
            text += "matching lines (\(shown) of \(digest.matchCount)):\n" + body
        }
        if !digest.tail.isEmpty {
            let (body, shown) = Self.fitted(digest.tail, bytes: Self.maxBytes - text.utf8.count, fromEnd: true)
            text += "last \(shown) lines:\n" + body
        }
        return text
    }

    /// As many lines as fit in `bytes`, from the start or the end.
    static func fitted(_ lines: [OutputDigest.Line], bytes: Int, fromEnd: Bool) -> (String, Int) {
        var room = bytes
        var kept: [String] = []
        for line in fromEnd ? Array(lines.reversed()) : lines {
            let text = "\(line.number): \(line.text)\n"
            room -= text.utf8.count
            if room < 0 { break }
            kept.append(text)
        }
        return ((fromEnd ? kept.reversed() : kept).joined(), kept.count)
    }

    var json: JSONValue {
        func list(_ lines: [OutputDigest.Line]) -> JSONValue {
            .array(lines.map { .object(["line": .number(Double($0.number)), "text": .string($0.text)]) })
        }
        return .object([
            "exitCode": .number(Double(end.exitCode)), "timedOut": .bool(end == .timedOut), "seconds": .number((seconds * 10).rounded() / 10),
            "path": .string(path), "lines": .number(Double(digest.lineCount)), "bytes": .number(Double(digest.byteCount)),
            "matchCount": .number(Double(digest.matchCount)), "matches": list(digest.matches), "tail": list(digest.tail),
        ])
    }
}
