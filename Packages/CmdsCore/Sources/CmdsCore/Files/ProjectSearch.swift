#if os(macOS)
import Foundation

/// Edit › Find › Find in Project (#1368): the files of a folder's git repository by name (`git ls-files`) and the lines that contain a text (`git grep`),
/// new files included, ignored ones not. Every call waits for git or goes through many names: off the main thread, and `cancellation` ends it.
public enum ProjectSearch {
    /// Files and lines listed at most.
    public static let maxFiles = 50, maxLines = 200
    /// Lines of one file listed at most, so that one file does not fill the list.
    static let maxLinesPerFile = 10
    /// What is read of git's answers. More of the names: the search goes through those that came. More of the lines: likewise.
    static let maxNameBytes = 32 << 20, maxLineBytes = 2 << 20
    static let timeout: TimeInterval = 20
    /// The names compared letter by letter: the likeliest ones of all that have the letters.
    static let maxRanked = 1_000

    /// No optional lock, no program or cache that the repository's own settings name, no submodules.
    private static let safe = ["-c", "core.fsmonitor=false", "-c", "submodule.recurse=false", "-c", "grep.fallbackToNoIndex=false"]

    public enum Failure: Error, Equatable {
        case notARepository, cancelled
        /// For people, in git's words or cmds' own.
        case failed(String)
    }

    /// The files of a repository, read once and searched for each text.
    public struct Files: Sendable {
        /// The repository's folder.
        public let top: String
        /// From `top`, in git's order.
        public let paths: [String]
        /// There are more than were read.
        public let isCut: Bool
        /// Some belong to the repository although its rules ignore them (`git add -f`): `git grep --untracked` leaves them out.
        public let hasIgnored: Bool

        public init(top: String, paths: [String], isCut: Bool = false, hasIgnored: Bool = false) {
            (self.top, self.paths, self.isCut, self.hasIgnored) = (top, paths, isCut, hasIgnored)
        }
    }

    public struct FileHit: Equatable, Sendable {
        public let path: String
        /// The matched letters of the file's name, as `Character` offsets.
        public let positions: [Int]
        public var name: String { (path as NSString).lastPathComponent }
        public var folder: String { (path as NSString).deletingLastPathComponent }
    }

    public struct LineHit: Equatable, Sendable {
        public let path: String, line: Int
        /// The line as shown: without its indent, cut around the match.
        public let text: String
        public let positions: [Int]
    }

    // MARK: Names

    public static func files(in folder: String, cancellation: CommandOutput.Cancellation? = nil) throws -> Files {
        let top: String
        switch run(["rev-parse", "--show-toplevel"], in: folder, limit: nil, cancellation) {
        case .finished(let done) where done.status == 0:
            var text = String(decoding: done.stdout, as: UTF8.self)
            if text.hasSuffix("\n") { text.removeLast() }
            // `core.worktree` of the repository's settings can name any folder, the home folder too: only one that has the repository.
            guard !text.isEmpty, FileManager.default.fileExists(atPath: text + "/.git") else { throw Failure.notARepository }
            top = text
        case .finished(let done):
            let message = Git.Output(status: done.status, stdout: Data(), stderr: String(decoding: done.stderr, as: UTF8.self)).message
            throw message.contains("not a git repository") || message.contains("must be run in a work tree") ? Failure.notARepository : Failure.failed(message)
        case let other: throw failure(other)
        }
        let (data, isCut) = try output(run(["ls-files", "-z", "--cached", "--others", "--exclude-standard"], in: top, limit: maxNameBytes, cancellation))
        var parts = data.split(separator: 0)
        if isCut, !parts.isEmpty { parts.removeLast() } // half a name
        var seen = Set<Data>() // a file with a merge conflict is named up to three times
        // `folder/`: another repository in this one, not a file.
        let paths = parts.filter { $0.last != UInt8(ascii: "/") && seen.insert($0).inserted }.map { String(decoding: $0, as: UTF8.self) }
        let ignored = try output(run(["ls-files", "-z", "--cached", "--ignored", "--exclude-standard"], in: top, limit: 4096, cancellation))
        return Files(top: top, paths: paths, isCut: isCut, hasIgnored: !ignored.0.isEmpty)
    }

    /// Those of `hits` that can be opened: not a submodule's folder, nor a file that was deleted and is still in the index.
    public static func openable(_ hits: [FileHit], in top: String) -> [FileHit] {
        hits.filter { hit in
            var isFolder: ObjCBool = false
            return FileManager.default.fileExists(atPath: top + "/" + hit.path, isDirectory: &isFolder) && !isFolder.boolValue
        }
    }

    /// The files whose name and folder have the letters of `query` as in the command palette (`FuzzyMatch`), best first. `isCut`: there are more.
    public static func names(_ query: String, in files: Files, limit: Int = maxFiles, cancellation: CommandOutput.Cancellation? = nil) -> (hits: [FileHit], isCut: Bool) {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return ([], false) }
        let isPlain = query.utf8.allSatisfy { $0 < 0x80 }
        // Such a letter is in no plain name (a full-width one may be: `Ａ` finds `a`).
        let needsOther = !query.folding(options: .widthInsensitive, locale: nil).utf8.allSatisfy { $0 < 0x80 }
        let bytes = words.map { Array($0.utf8) }
        // Folding every letter of 50,000 names takes seconds: bytes first, and only the likeliest go on. Rank 0: a word is in the name itself, 1: in the path, 2: only its letters in order.
        var ranked: [(rank: Int, length: Int, index: Int)] = []
        for (index, path) in files.paths.enumerated() {
            if index % 512 == 0, cancellation?.isCancelled == true { return ([], false) }
            var rank = 0
            if isPlain {
                var path = path
                let isThere = path.withUTF8 { text in
                    let name = (text.lastIndex(of: UInt8(ascii: "/")) ?? -1) + 1
                    return bytes.allSatisfy { word in
                        guard let found = place(of: word, in: text, name: name) else { return false }
                        rank = max(rank, found)
                        return true
                    }
                }
                guard isThere else { continue }
            } else if needsOther, path.utf8.allSatisfy({ $0 < 0x80 }) {
                continue
            } else {
                let options: String.CompareOptions = [.caseInsensitive, .widthInsensitive]
                let name = (path as NSString).lastPathComponent
                if !words.allSatisfy({ name.range(of: $0, options: options) != nil }) {
                    // Hiragana for katakana, and letters in order, only among names that are not plain either.
                    rank = words.allSatisfy { path.range(of: $0, options: options) != nil } ? 1 : 2
                    if rank == 2, path.utf8.allSatisfy({ $0 < 0x80 }) { continue }
                }
            }
            ranked.append((rank, path.utf8.count, index))
        }
        if ranked.count > maxRanked {
            ranked.sort { ($0.rank, $0.length, $0.index) < ($1.rank, $1.length, $1.index) }
            ranked.removeSubrange(maxRanked...)
            ranked.sort { $0.index < $1.index }
        }
        if cancellation?.isCancelled == true { return ([], false) }
        // The name, then its folder: a match early in the name counts most. The path as it is only for a text with `/`, such as a compiler's.
        let isPath = query.contains("/")
        let found = FuzzyMatch.rank(ranked, query: query) { entry in
            let hit = FileHit(path: files.paths[entry.index], positions: [])
            return FuzzyMatch.Candidate(hit.folder.isEmpty ? hit.name : "\(hit.name) \(hit.folder)", alternates: isPath ? [hit.path] : [])
        }
        let hits = found.prefix(limit).map { entry in
            let path = files.paths[entry.item.index], count = (path as NSString).lastPathComponent.count
            return FileHit(path: path, positions: entry.result.positions.filter { $0 < count })
        }
        return (hits, found.count > limit)
    }

    /// 0: `word` (small letters) is in the name, which starts at `name`; 1: in the path; 2: its letters are there in order; nil: not.
    private static func place(of word: [UInt8], in text: UnsafeBufferPointer<UInt8>, name: Int) -> Int? {
        func small(_ byte: UInt8) -> UInt8 { byte >= 0x41 && byte <= 0x5A ? byte + 0x20 : byte }
        var next = 0
        for byte in text where next < word.count && small(byte) == word[next] { next += 1 }
        guard next == word.count else { return nil }
        guard text.count >= word.count else { return nil }
        var best = 2
        for start in 0...(text.count - word.count) where small(text[start]) == word[0] {
            guard (1..<word.count).allSatisfy({ small(text[start + $0]) == word[$0] }) else { continue }
            if start >= name { return 0 }
            best = 1
        }
        return best
    }

    // MARK: Text

    /// Whether `query` is long enough to look for in every file: one letter is in nearly all of them.
    public static func isSearched(_ query: String) -> Bool { query.count > 1 || query.unicodeScalars.contains { !$0.isASCII } }

    /// The lines with `query` as it is written, not as a pattern; capital letters count only when it has some. `isCut`: there are more.
    public static func lines(_ query: String, in files: Files, cancellation: CommandOutput.Cancellation? = nil) throws -> (hits: [LineHit], isCut: Bool) {
        guard isSearched(query), !query.contains(where: \.isNewline), !query.contains("\0") else { return ([], false) }
        let end = Date().addingTimeInterval(timeout)
        var found = try lines(query, in: files.top, untracked: true, until: end, cancellation)
        guard files.hasIgnored, found.hits.count < maxLines else { return found }
        let own: (hits: [LineHit], isCut: Bool)
        do { own = try lines(query, in: files.top, untracked: false, until: end, cancellation) } catch let error as Failure where error != .cancelled && !found.hits.isEmpty {
            return (found.hits, true)
        }
        let known = Set(found.hits.map(\.path))
        found.hits += own.hits.filter { !known.contains($0.path) }.prefix(maxLines - found.hits.count)
        return (found.hits, found.isCut || own.isCut)
    }

    /// Files whose long lines fill all that is read of git's answer (a minified script): the search goes on without them, so many times at most.
    static let maxLongFiles = 3

    private static func lines(_ query: String, in top: String, untracked: Bool, until end: Date, _ cancellation: CommandOutput.Cancellation?) throws -> (hits: [LineHit], isCut: Bool) {
        // What the times before found stays when a later one fails.
        var before: [LineHit] = []
        let anyCase = query == query.lowercased()
        // `-e` right before the text: it may start with a dash.
        let options = ["grep", untracked ? "--untracked" : "--no-untracked", "--full-name", "--no-color", "--no-column", "--no-heading", "--no-break", "--no-textconv",
                       "-z", "-n", "-I", "-F", anyCase ? "-i" : "--no-ignore-case"]
        // One more than is shown: `parse` then knows that there are more. git before 2.38 does not have it.
        var most = ["--max-count=\(maxLinesPerFile + 1)"]
        var long: [String] = [], ofLong: [LineHit] = []
        while true {
            let without = long.map { ":(exclude,top,literal)\($0)" }
            // Letters such as Ü match ü only in a UTF-8 locale; git's own words stay English.
            var ended = run(options + most + ["-e", query, "--"] + without, in: top, limit: maxLineBytes, locale: "en_US.UTF-8", until: end, cancellation)
            if case .finished(let done) = ended, done.status == 129, !most.isEmpty {
                most = []
                ended = run(options + ["-e", query, "--"] + without, in: top, limit: maxLineBytes, locale: "en_US.UTF-8", until: end, cancellation)
            }
            // 1: nothing found.
            if case .finished(let done) = ended, done.status == 1, done.stderr.isEmpty { return (ofLong, !long.isEmpty) }
            let data: Data, isCut: Bool
            do { (data, isCut) = try output(ended) } catch let error as Failure where error != .cancelled && !before.isEmpty { return (before, true) }
            let found = parse(data, query: query, anyCase: anyCase, isCut: isCut)
            let hits = Array((ofLong + found.hits).prefix(maxLines))
            guard isCut, hits.count < maxLines, long.count < maxLongFiles, let last = found.hits.last?.path, !long.contains(last) else {
                return (hits, isCut || found.isCut || !long.isEmpty)
            }
            before = hits
            long.append(last)
            ofLong += found.hits.filter { $0.path == last }
        }
    }

    /// `path NUL number NUL line LF`, as `git grep -z -n` writes it. A last record without its end is left out, but listed with `isCut`: it may be one
    /// line that is longer than all that was read.
    static func parse(_ data: Data, query: String, anyCase: Bool, isCut wasCut: Bool = false) -> (hits: [LineHit], isCut: Bool) {
        var hits: [LineHit] = [], isCut = false, ofFile = 0, last = Data.SubSequence()
        var rest = data[...]
        while let pathEnd = rest.firstIndex(of: 0), let numberEnd = rest[(pathEnd + 1)...].firstIndex(where: { $0 == 0 || $0 == UInt8(ascii: ":") }),
              let end = rest[(numberEnd + 1)...].firstIndex(of: 0x0A) ?? (wasCut ? rest.endIndex : nil) {
            let path = rest[..<pathEnd], number = Int(String(decoding: rest[(pathEnd + 1)..<numberEnd], as: UTF8.self)), raw = rest[(numberEnd + 1)..<end].prefix(maxShownBytes)
            rest = rest[min(end + 1, rest.endIndex)...]
            guard let number else { continue }
            if path != last { (last, ofFile) = (path, 0) }
            ofFile += 1
            guard ofFile <= maxLinesPerFile else { isCut = true; continue }
            guard hits.count < maxLines else { return (hits, true) }
            var text = String(decoding: raw, as: UTF8.self)
            if text.hasSuffix("\r") { text.removeLast() }
            let shown = AllTerminalsSearch.shown(text, match: text.range(of: query, options: anyCase ? .caseInsensitive : .literal))
            hits.append(LineHit(path: String(decoding: path, as: UTF8.self), line: number, text: shown.line, positions: shown.positions))
        }
        return (hits, isCut)
    }

    /// Of one line: enough to show the match in nearly all.
    private static let maxShownBytes = 64 << 10

    // MARK: git

    private static func run(_ arguments: [String], in folder: String, limit: Int?, locale: String = "C", until end: Date? = nil, _ cancellation: CommandOutput.Cancellation?) -> CommandOutput.Outcome {
        guard let git = Git.executable else { return .notStarted }
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GIT_NO_LAZY_FETCH"] = "1" // a partial clone's missing objects: no fetch, which would start what the repository's settings name
        environment["LC_ALL"] = locale // git's messages are read
        environment["LANGUAGE"] = nil
        return CommandOutput.outcome(git, ["-C", folder] + safe + arguments, environment: environment, timeout: end.map { max($0.timeIntervalSinceNow, 0.1) } ?? timeout, maxOutputBytes: limit, cancellation: cancellation)
    }

    private static func output(_ ended: CommandOutput.Outcome) throws -> (Data, isCut: Bool) {
        switch ended {
        case .finished(let done) where done.status == 0: return (done.stdout, false)
        case .finished(let done): throw Failure.failed(Git.Output(status: done.status, stdout: Data(), stderr: String(decoding: done.stderr, as: UTF8.self)).message)
        case .tooLarge(let start): return (start, true)
        case let other: throw failure(other)
        }
    }

    private static func failure(_ ended: CommandOutput.Outcome) -> Failure {
        switch ended {
        case .cancelled: .cancelled
        case .notStarted: .failed("git was not found")
        default: .failed("git did not finish in time")
        }
    }
}
#endif
