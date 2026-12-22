import Foundation

/// Reads the current git branch straight from `.git/HEAD` (no `git` process).
public enum GitInfo {
    /// Branch name, short commit hash when detached, or nil outside a repository.
    /// Handles worktrees and submodules, where `.git` is a file containing `gitdir: <path>`.
    public static func branch(at path: String) -> String? {
        let fileManager = FileManager.default
        var directory = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        while true {
            let dotGit = directory.appendingPathComponent(".git")
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: dotGit.path, isDirectory: &isDirectory) {
                guard let gitDir = isDirectory.boolValue ? dotGit : resolveGitFile(dotGit, base: directory) else { return nil }
                return headName(gitDir: gitDir)
            }
            let parent = directory.deletingLastPathComponent()
            if parent.path == directory.path { return nil }
            directory = parent
        }
    }

    /// The project a directory belongs to: the repository's top level (a linked worktree counts as its main
    /// repository), or nil outside a repository. Reads only `.git` entries (sidebar grouping).
    public static func projectRoot(at path: String) -> String? {
        let fileManager = FileManager.default
        var directory = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        while true {
            let dotGit = directory.appendingPathComponent(".git")
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: dotGit.path, isDirectory: &isDirectory) {
                if !isDirectory.boolValue, let gitDir = resolveGitFile(dotGit, base: directory),
                   let range = gitDir.path.range(of: "/.git/worktrees/") {
                    return String(gitDir.path[..<range.lowerBound])
                }
                return directory.path
            }
            let parent = directory.deletingLastPathComponent()
            if parent.path == directory.path { return nil }
            directory = parent
        }
    }

    /// The top level of the worktree a directory is in (the directory with the `.git` entry), or nil outside one.
    public static func worktreeRoot(at path: String) -> String? {
        let fileManager = FileManager.default
        var directory = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        while true {
            if fileManager.fileExists(atPath: directory.appendingPathComponent(".git").path) { return directory.path }
            let parent = directory.deletingLastPathComponent()
            if parent.path == directory.path { return nil }
            directory = parent
        }
    }

    /// The files `branch`, `projectRoot` and `worktreeRoot` read for `path`, in the order they look at them: each
    /// `.git` entry tried from the folder up to the first one that exists, then the `HEAD` it leads to
    /// (`GitInfoCache`).
    /// The three answers depend on nothing else: while none of these files changes, neither do they.
    static func inputs(at path: String) -> [String] {
        let fileManager = FileManager.default
        var directory = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        var paths: [String] = []
        while true {
            let dotGit = directory.appendingPathComponent(".git")
            paths.append(dotGit.path)
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: dotGit.path, isDirectory: &isDirectory) {
                if let gitDir = isDirectory.boolValue ? dotGit : resolveGitFile(dotGit, base: directory) {
                    paths.append(gitDir.appendingPathComponent("HEAD").path)
                }
                return paths
            }
            let parent = directory.deletingLastPathComponent()
            if parent.path == directory.path { return paths }
            directory = parent
        }
    }

    private static func resolveGitFile(_ file: URL, base: URL) -> URL? {
        guard let contents = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        for line in contents.split(whereSeparator: \.isNewline) where line.hasPrefix("gitdir:") {
            let path = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
            return path.hasPrefix("/") ? URL(fileURLWithPath: path) : base.appendingPathComponent(path).standardizedFileURL
        }
        return nil
    }

    private static func headName(gitDir: URL) -> String? {
        guard let head = try? String(contentsOf: gitDir.appendingPathComponent("HEAD"), encoding: .utf8) else { return nil }
        let trimmed = head.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("ref:") {
            let ref = trimmed.dropFirst(4).trimmingCharacters(in: .whitespaces)
            return ref.hasPrefix("refs/heads/") ? String(ref.dropFirst("refs/heads/".count)) : ref
        }
        return trimmed.isEmpty ? nil : String(trimmed.prefix(7))
    }
}

/// `GitInfo` answers for folders read again and again (the metadata scan, every tick, #1172): a folder whose inputs
/// (`GitInfo.inputs`: the `.git` entries tried and the `HEAD` they lead to) are unchanged since the last read costs one
/// `stat` per input instead of walking up with Foundation and reading `HEAD`. A change in any input (a branch switch
/// rewrites `HEAD`, a new worktree or `git init` adds a `.git`, a deleted folder removes one) reads the folder again.
/// Not thread-safe: use it from one queue.
public final class GitInfoCache: @unchecked Sendable {
    /// What `stat` says about one input: enough to see it replaced (git rewrites `HEAD` through a rename) or edited.
    struct Signature: Equatable {
        var device: Int32
        var inode: UInt64
        var mode: UInt16
        var size: Int64
        var modified: timespec
        var changed: timespec

        static func == (a: Signature, b: Signature) -> Bool {
            a.device == b.device && a.inode == b.inode && a.mode == b.mode && a.size == b.size
                && a.modified.tv_sec == b.modified.tv_sec && a.modified.tv_nsec == b.modified.tv_nsec
                && a.changed.tv_sec == b.changed.tv_sec && a.changed.tv_nsec == b.changed.tv_nsec
        }

        /// nil when the path does not exist (or cannot be read), as `FileManager.fileExists` sees it. A directory (a
        /// `.git` folder) counts by identity only: git writes in it all the time (index, logs) without changing any
        /// answer.
        static func of(_ path: String) -> Signature? {
            var info = stat()
            guard stat(path, &info) == 0 else { return nil }
            if info.st_mode & S_IFMT == S_IFDIR {
                return Signature(device: info.st_dev, inode: info.st_ino, mode: info.st_mode, size: 0,
                                 modified: timespec(), changed: timespec())
            }
            return Signature(device: info.st_dev, inode: info.st_ino, mode: info.st_mode, size: info.st_size,
                             modified: info.st_mtimespec, changed: info.st_ctimespec)
        }
    }

    public struct Info: Equatable, Sendable {
        public var branch: String?
        public var projectRoot: String?
        public var worktreeRoot: String?
    }

    private struct Entry {
        var inputs: [(path: String, signature: Signature?)]
        var info: Info
    }

    private var entries: [String: Entry] = [:]
    /// Folders read in full (tests).
    private(set) var reads = 0

    public init() {}

    /// `GitInfo.branch`, `projectRoot` and `worktreeRoot` of `path`, read again only when one of its inputs changed.
    public func info(at path: String) -> Info {
        if let entry = entries[path], entry.inputs.allSatisfy({ Signature.of($0.path) == $0.signature }) {
            return entry.info
        }
        reads += 1
        // Inputs before answers: a change in between leaves answers newer than the signatures, and the next call reads
        // the folder again rather than keeping an answer older than what it checks.
        let inputs = GitInfo.inputs(at: path).map { ($0, Signature.of($0)) }
        let info = Info(branch: GitInfo.branch(at: path), projectRoot: GitInfo.projectRoot(at: path),
                        worktreeRoot: GitInfo.worktreeRoot(at: path))
        entries[path] = Entry(inputs: inputs, info: info)
        return info
    }

    /// Forgets folders no workspace shows any more.
    public func keep(only paths: Set<String>) {
        if entries.keys.contains(where: { !paths.contains($0) }) {
            entries = entries.filter { paths.contains($0.key) }
        }
    }
}
