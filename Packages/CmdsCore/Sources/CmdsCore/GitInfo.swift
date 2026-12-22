import Foundation

/// Reads the current git branch straight from `.git/HEAD` (no `git` process).
public enum GitInfo {
    /// What one folder's walk finds (`resolve`).
    public struct Info: Equatable, Sendable {
        /// Branch name, short commit hash when detached, or nil outside a repository.
        public var branch: String?
        /// The repository's top level (a linked worktree counts as its main repository), or nil outside one.
        public var projectRoot: String?
        /// The directory with the `.git` entry, or nil outside a repository.
        public var worktreeRoot: String?
    }

    /// A file `resolve` looked at, with what `stat` said just before it was read.
    struct Input {
        var path: String
        var signature: GitFileSignature?
    }

    /// Branch name, short commit hash when detached, or nil outside a repository.
    /// Handles worktrees and submodules, where `.git` is a file containing `gitdir: <path>`.
    public static func branch(at path: String) -> String? {
        resolve(at: path).info.branch
    }

    /// The project a directory belongs to: the repository's top level (a linked worktree counts as its main
    /// repository), or nil outside a repository (sidebar grouping).
    public static func projectRoot(at path: String) -> String? {
        resolve(at: path).info.projectRoot
    }

    /// The top level of the worktree a directory is in (the directory with the `.git` entry), or nil outside one.
    public static func worktreeRoot(at path: String) -> String? {
        resolve(at: path).info.worktreeRoot
    }

    /// One walk up from `path` to the first `.git` entry, then the `HEAD` it leads to. Each file's signature is taken
    /// before the file is read, so a change made during the walk leaves a signature older than the answer and
    /// `GitInfoCache` reads the folder again next time; the answers depend on nothing but these inputs.
    static func resolve(at path: String) -> (info: Info, inputs: [Input]) {
        var directory = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        var inputs: [Input] = []
        while true {
            let dotGit = directory.appendingPathComponent(".git")
            let signature = GitFileSignature.of(dotGit.path)
            inputs.append(Input(path: dotGit.path, signature: signature))
            if let signature {
                var info = Info(projectRoot: directory.path, worktreeRoot: directory.path)
                let gitDir = signature.isDirectory ? dotGit : resolveGitFile(dotGit, base: directory)
                if !signature.isDirectory, let gitDir, let range = gitDir.path.range(of: "/.git/worktrees/") {
                    info.projectRoot = String(gitDir.path[..<range.lowerBound])
                }
                if let gitDir {
                    let head = gitDir.appendingPathComponent("HEAD")
                    inputs.append(Input(path: head.path, signature: GitFileSignature.of(head.path)))
                    info.branch = headName(head)
                }
                return (info, inputs)
            }
            let parent = directory.deletingLastPathComponent()
            if parent.path == directory.path { return (Info(), inputs) }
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

    private static func headName(_ file: URL) -> String? {
        guard let head = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        let trimmed = head.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("ref:") {
            let ref = trimmed.dropFirst(4).trimmingCharacters(in: .whitespaces)
            return ref.hasPrefix("refs/heads/") ? String(ref.dropFirst("refs/heads/".count)) : ref
        }
        return trimmed.isEmpty ? nil : String(trimmed.prefix(7))
    }
}

/// What `stat` says about a file: enough to see it replaced (git rewrites `HEAD` through a rename) or edited.
struct GitFileSignature: Equatable {
    var device: Int32
    var inode: UInt64
    var mode: UInt16
    var size: Int64
    var modified: timespec
    var changed: timespec

    var isDirectory: Bool { mode & S_IFMT == S_IFDIR }

    static func == (a: GitFileSignature, b: GitFileSignature) -> Bool {
        a.device == b.device && a.inode == b.inode && a.mode == b.mode && a.size == b.size
            && a.modified.tv_sec == b.modified.tv_sec && a.modified.tv_nsec == b.modified.tv_nsec
            && a.changed.tv_sec == b.changed.tv_sec && a.changed.tv_nsec == b.changed.tv_nsec
    }

    /// nil when the path does not exist (or cannot be read), as `FileManager.fileExists` sees it (`stat`, following
    /// links). A directory (a `.git` folder) counts by identity only: git writes in it all the time (index, logs)
    /// without changing any answer.
    static func of(_ path: String) -> GitFileSignature? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        if info.st_mode & S_IFMT == S_IFDIR {
            return GitFileSignature(device: info.st_dev, inode: info.st_ino, mode: info.st_mode, size: 0,
                                 modified: timespec(), changed: timespec())
        }
        return GitFileSignature(device: info.st_dev, inode: info.st_ino, mode: info.st_mode, size: info.st_size,
                             modified: info.st_mtimespec, changed: info.st_ctimespec)
    }
}

/// `GitInfo` answers for folders read again and again (the metadata scan, every tick, #1172): a folder whose inputs
/// (the `.git` entries `GitInfo.resolve` tried and the `HEAD` they led to) are unchanged since the last read costs one
/// `stat` per input instead of a walk with Foundation and a read of `HEAD`. A change in any input (a branch switch
/// rewrites `HEAD`, a new worktree or `git init` adds a `.git`, a deleted folder removes one) reads the folder again.
/// Not thread-safe: use it from one queue.
public final class GitInfoCache: @unchecked Sendable {
    private struct Entry {
        var inputs: [GitInfo.Input]
        var info: GitInfo.Info
    }

    private var entries: [String: Entry] = [:]
    /// Folders read in full (tests).
    private(set) var reads = 0

    public init() {}

    /// `GitInfo.branch`, `projectRoot` and `worktreeRoot` of `path`, read again only when one of its inputs changed.
    public func info(at path: String) -> GitInfo.Info {
        if let entry = entries[path], entry.inputs.allSatisfy({ GitFileSignature.of($0.path) == $0.signature }) {
            return entry.info
        }
        reads += 1
        let (info, inputs) = GitInfo.resolve(at: path)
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
