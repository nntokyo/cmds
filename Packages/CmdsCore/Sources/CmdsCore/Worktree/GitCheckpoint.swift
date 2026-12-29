#if os(macOS)
import Foundation

/// Checkpoints of a git work tree, taken when an agent's turn starts (#1096): return to the files as they were before
/// a turn.
///
/// A checkpoint is a commit of the whole work tree (tracked and untracked files; ignored ones left out) built with a
/// temporary index, so the person's index, HEAD, branches and stash are never touched. It is kept as
/// `refs/worktree/cmds/checkpoints/<milliseconds>`: per work tree, so a linked worktree never lists another's. The
/// newest `keep` are kept. Blocking: call it off the main thread.
///
/// Repositories where a snapshot or restore could lose data or cost much are left out (`unsupportedReason`): Git LFS
/// or other filters, sparse checkouts, submodules. A restore writes only paths that are not ignored now and not
/// folders now, never recurses into submodules, and moves new files to the Trash only after git restored the rest.
public enum GitCheckpoint {
    public static let refPrefix = "refs/worktree/cmds/checkpoints/"
    /// Checkpoints kept per work tree.
    public static let keep = 50
    /// Files named on top of a diff that is cut.
    static let maxNames = 200
    /// Longest title kept (the first line of the prompt).
    static let maxTitle = 80
    /// No checkpoint when the untracked (not ignored) files are more than this many or this large: an unignored
    /// build or dependency folder would be copied into the repository's objects at every turn.
    public static let maxUntrackedFiles = 5_000
    public static let maxUntrackedBytes: Int64 = 50 << 20

    public struct Checkpoint: Equatable, Sendable {
        public var ref: String
        public var commit: String
        public var date: Date
        public var title: String
    }

    /// What a restore did.
    public struct Restore: Equatable, Sendable {
        /// The checkpoint of the files as they were just before (to undo the restore).
        public var before: Checkpoint?
        /// Paths git wrote or removed.
        public var restored: [String]
        /// Files new since the checkpoint (untracked, not ignored), moved away by `remove`.
        public var removed: [String]
        /// Paths left as they are: ignored now, or a folder now where the checkpoint has a file.
        public var skipped: [String]
    }

    public enum Failure: Error, LocalizedError, Equatable {
        case notAWorkTree
        case unsupported(String)
        case tooManyNewFiles
        /// git deleted the checkpoint's files (many checkpoints later, or `git gc`).
        case gone

        public var errorDescription: String? {
            switch self {
            case .notAWorkTree: "The folder is not in a git work tree."
            case .unsupported(let reason): "Checkpoints are not used in this repository: \(reason)."
            case .tooManyNewFiles: "There are too many or too large new files to save them first; commit or ignore them."
            case .gone: "git no longer has the files of that checkpoint."
            }
        }
    }

    private static let identity = ["GIT_AUTHOR_NAME": "cmds", "GIT_AUTHOR_EMAIL": "cmds@localhost",
                                   "GIT_COMMITTER_NAME": "cmds", "GIT_COMMITTER_EMAIL": "cmds@localhost"]
    /// Settings every command runs with: no submodule recursion, no split index, no fsmonitor.
    private static let safe = ["-c", "submodule.recurse=false", "-c", "core.splitIndex=false", "-c", "core.fsmonitor=false"]

    @discardableResult
    private static func git(_ arguments: [String], in top: String, timeout: TimeInterval = Git.timeout,
                            environment: [String: String] = [:]) throws -> String {
        try Git.check(safe + arguments, in: top, timeout: timeout, environment: environment)
    }

    private static func gitData(_ arguments: [String], in top: String, environment: [String: String] = [:]) throws -> Data {
        try Git.checkedOutput(safe + arguments, in: top, environment: environment).stdout
    }

    /// The top folder of the work tree `directory` is in; nil outside one (or in a bare repository).
    public static func workTree(of directory: String) -> String? {
        guard let output = try? Git.run(["rev-parse", "--show-toplevel"], in: directory), output.succeeded,
              !output.text.isEmpty else { return nil }
        return output.text
    }

    /// Why checkpoints are not used in the work tree at `top`; nil when they are.
    public static func unsupportedReason(in top: String) -> String? {
        if (try? Git.run(["config", "--bool", "core.sparseCheckout"], in: top))?.text == "true" { return "sparse checkout" }
        let attributes = (try? String(contentsOfFile: (top as NSString).appendingPathComponent(".gitattributes"),
                                      encoding: .utf8)) ?? ""
        if attributes.contains("filter=") { return "files go through a filter (Git LFS or similar)" }
        if FileManager.default.fileExists(atPath: (top as NSString).appendingPathComponent(".gitmodules")) {
            return "submodules"
        }
        return nil
    }

    /// Runs `body` with a temporary index: the environment for git's commands, and the index's path (no file yet).
    private static func withIndex<T>(in top: String, _ body: ([String: String], String) throws -> T) throws -> T {
        let gitDir = try git(["rev-parse", "--absolute-git-dir"], in: top)
        let index = (gitDir as NSString).appendingPathComponent("cmds-checkpoint-index-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(atPath: index)
            try? FileManager.default.removeItem(atPath: index + ".lock")
        }
        return try body(["GIT_INDEX_FILE": index], index)
    }

    /// The tree of the work tree as it is now, written to the object store with a temporary index.
    static func snapshotTree(in top: String) throws -> String {
        try withIndex(in: top) { environment, index in
            // A copy of the real index keeps git's file stat cache: only changed files are read again.
            let real = (index as NSString).deletingLastPathComponent + "/index"
            if FileManager.default.fileExists(atPath: real) { try FileManager.default.copyItem(atPath: real, toPath: index) }
            try git(["add", "-A", "--", "."], in: top, timeout: 60, environment: environment)
            return try git(["write-tree"], in: top, environment: environment)
        }
    }

    /// The tree of `commit` without `paths`.
    private static func tree(of commit: String, without paths: [String], in top: String) throws -> String {
        try withIndex(in: top) { environment, _ in
            try git(["read-tree", commit], in: top, environment: environment)
            let list = FileManager.default.temporaryDirectory.appendingPathComponent("cmds-checkpoint-\(UUID().uuidString)")
            try Data(paths.joined(separator: "\0").utf8).write(to: list)
            defer { try? FileManager.default.removeItem(at: list) }
            try git(["--literal-pathspecs", "rm", "--cached", "-r", "-f", "-q", "--ignore-unmatch", "--pathspec-from-file=\(list.path)", "--pathspec-file-nul"],
                    in: top, timeout: 60, environment: environment)
            return try git(["write-tree"], in: top, environment: environment)
        }
    }

    /// Whether what a checkpoint has at `path` can still be there: not behind a linked folder, and a folder only for a repository.
    private static func isThere(_ path: String, repository: Bool, in top: String) -> Bool {
        let full = (top as NSString).appendingPathComponent(path), folder = (full as NSString).deletingLastPathComponent
        guard let type = (try? FileManager.default.attributesOfItem(atPath: full))?[.type] as? FileAttributeType,
              WorktreePaths.canonical(folder).lowercased() == folder.lowercased() else { return false }
        return type != .typeDirectory || (repository && FileManager.default.fileExists(atPath: (full as NSString).appendingPathComponent(".git")))
    }

    /// Takes a checkpoint titled `title`; nil when the files are the same as in the newest one, or when the
    /// untracked files are over the limits. Throws `unsupported` for repositories left out.
    @discardableResult
    public static func take(in directory: String, title: String, now: Date = Date()) throws -> Checkpoint? {
        do {
            let state = try current(in: directory, title: title, now: now)
            return state.isNew ? state.checkpoint : nil
        } catch Failure.notAWorkTree, Failure.tooManyNewFiles {
            return nil
        }
    }

    /// The checkpoint that holds the files as they are now: a new one, or the newest when nothing changed since it. Throws when there can
    /// be none.
    public static func current(in directory: String, title: String, now: Date = Date()) throws -> (checkpoint: Checkpoint, isNew: Bool) {
        guard let top = workTree(of: directory) else { throw Failure.notAWorkTree }
        if let reason = unsupportedReason(in: top) { throw Failure.unsupported(reason) }
        guard untrackedFitsLimits(in: top) else { throw Failure.tooManyNewFiles }
        let tree = try snapshotTree(in: top)
        if let newest = try list(in: top).first, (try? git(["rev-parse", newest.commit + "^{tree}"], in: top)) == tree {
            return (newest, false)
        }
        let line = TranscriptText.firstLine(title.replacingOccurrences(of: "\0", with: ""), maxLength: maxTitle)
        let message = line.isEmpty ? "checkpoint" : line
        var arguments = ["commit-tree", tree, "-m", message]
        if let head = try? git(["rev-parse", "--verify", "--quiet", "HEAD"], in: top), !head.isEmpty {
            arguments += ["-p", head]
        }
        let date = "@\(Int(now.timeIntervalSince1970)) +0000"
        let commit = try git(arguments, in: top,
                             environment: identity.merging(["GIT_AUTHOR_DATE": date, "GIT_COMMITTER_DATE": date]) { $1 })
        var millis = Int(now.timeIntervalSince1970 * 1000)
        // Two checkpoints in one millisecond: the next free name.
        while try Git.run(["show-ref", "--verify", "--quiet", refPrefix + String(millis)], in: top).succeeded { millis += 1 }
        let ref = refPrefix + String(millis)
        try git(["update-ref", ref, commit], in: top)
        try prune(in: top)
        return (Checkpoint(ref: ref, commit: commit, date: Date(timeIntervalSince1970: TimeInterval(millis) / 1000),
                           title: message), true)
    }

    /// What changed in the work tree of `directory` since `checkpoint`, whoever changed it: committed or not, untracked files too (#1366).
    /// `named`: that moment, for the first line. No file and no index is changed; git only gets objects that nothing refers to.
    public static func changes(since checkpoint: Checkpoint, named since: String, in directory: String) throws -> Worktrees.Changes {
        guard let top = workTree(of: directory) else { throw Failure.notAWorkTree }
        if let reason = unsupportedReason(in: top) { throw Failure.unsupported(reason) }
        guard untrackedFitsLimits(in: top) else { throw Failure.tooManyNewFiles }
        guard try Git.isCommit(checkpoint.commit, in: top) else { throw Failure.gone }
        let now = try snapshotTree(in: top)
        // In the checkpoint and still on the disk, but not in the tree of now: ignored since then, or in a repository made since. Not deleted,
        // and not copied into git to be compared: an ignored file may be of any size.
        let there = Set(try paths(gitData(["ls-tree", "-r", "--name-only", "-z", now], in: top)).map { $0.lowercased() })
        // "<mode> <type> <object>\t<path>"; mode 160000 is a repository in this one.
        let left = try paths(gitData(["ls-tree", "-r", "-z", checkpoint.commit], in: top)).compactMap { entry -> String? in
            guard let tab = entry.firstIndex(of: "\t") else { return nil }
            let path = String(entry[entry.index(after: tab)...])
            return !there.contains(path.lowercased()) && isThere(path, repository: entry.hasPrefix("160000 "), in: top) ? path : nil
        }
        let before = left.isEmpty ? checkpoint.commit : try tree(of: checkpoint.commit, without: left, in: top)
        let branch = try Git.currentBranch(in: top)
        let compare = ["--no-color", "--no-ext-diff", "--no-textconv", "--find-renames", before, now, "--"]
        let diff = try gitData(["-c", "core.quotePath=false", "diff", "--src-prefix=a/", "--dst-prefix=b/"] + compare, in: top)
        func named(_ lines: [String]) -> String { lines.prefix(maxNames).map { "#   \($0)\n" }.joined() + (lines.count > maxNames ? "#   …\n" : "") }
        var text = "# Changes in \(top)" + (branch.map { " (\($0))" } ?? "") + " since \(since)\n"
            + "# Whoever made them: this agent, another one or a person. Commits made since, and a switch of branches, are included.\n"
        if !left.isEmpty { text += "# Not compared, may have changed (git ignores them now, or they are in a repository of their own):\n" + named(left) }
        if diff.count > Worktrees.maxDiffSize { // cut below: every file by name first
            let files = try git(["-c", "core.quotePath=false", "diff", "--name-status"] + compare, in: top).split(separator: "\n").map(String.init)
            text += "# The diff is too long and is cut below. \(files.count > maxNames ? "The first \(maxNames)" : "All") changed files:\n" + named(files)
        }
        return Worktrees.Changes(text: text + "\n" + (diff.isEmpty ? (left.isEmpty ? "# No changes since then.\n" : "# No changes in the other files.\n") : Worktrees.cut(String(decoding: diff, as: UTF8.self))),
                                 base: checkpoint.commit, branch: branch, root: top)
    }

    /// The checkpoints of the work tree `directory` is in, newest first.
    public static func list(in directory: String) throws -> [Checkpoint] {
        let text = try git(["for-each-ref", "--format=%(refname)%00%(objectname)%00%(subject)", refPrefix], in: directory)
        return text.split(separator: "\n").compactMap { line -> Checkpoint? in
            let parts = line.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 3, let millis = Double(parts[0].dropFirst(refPrefix.count)) else { return nil }
            return Checkpoint(ref: parts[0], commit: parts[1], date: Date(timeIntervalSince1970: millis / 1000),
                              title: parts[2])
        }
        .sorted { $0.date > $1.date }
    }

    /// Deletes all but the newest `keep` checkpoints.
    static func prune(in top: String) throws {
        for old in try list(in: top).dropFirst(keep) { try git(["update-ref", "-d", old.ref], in: top) }
    }

    /// Paths that differ between the work tree now and `checkpoint` (what a restore changes, before the paths it
    /// leaves alone).
    public static func changes(to checkpoint: Checkpoint, in directory: String) throws -> [String] {
        guard let top = workTree(of: directory) else { throw Failure.notAWorkTree }
        if let reason = unsupportedReason(in: top) { throw Failure.unsupported(reason) }
        let tree = try snapshotTree(in: top)
        return try paths(gitData(["diff-tree", "-r", "--name-only", "-z", "--no-renames", tree, checkpoint.commit], in: top))
    }

    /// Sets the work tree's files to `checkpoint`'s, after taking a checkpoint of them as they are. Files new since
    /// (untracked, not ignored, not in the checkpoint) go to `remove` (the Trash in the app) after git restored the
    /// rest. HEAD, the index, ignored files and untracked nested repositories are left alone.
    public static func restore(_ checkpoint: Checkpoint, in directory: String, now: Date = Date(),
                               remove: (URL) throws -> Void) throws -> Restore {
        guard let top = workTree(of: directory) else { throw Failure.notAWorkTree }
        if let reason = unsupportedReason(in: top) { throw Failure.unsupported(reason) }
        // Only when the files as they are can be saved first (else the restore could not be undone).
        guard untrackedFitsLimits(in: top) else { throw Failure.tooManyNewFiles }
        let before = try take(in: top, title: "Before restoring: \(checkpoint.title)", now: now)
            ?? list(in: top).first  // unchanged since the newest: that one is the state before
        guard let before else { throw Failure.tooManyNewFiles }
        let current = try git(["rev-parse", before.commit + "^{tree}"], in: top)
        let changed = try paths(gitData(["diff-tree", "-r", "--name-only", "-z", "--no-renames", current, checkpoint.commit],
                                        in: top))
        // Case-insensitive, as the Mac's file system is.
        let inCheckpoint = Set(try paths(gitData(["ls-tree", "-r", "--name-only", "-z", checkpoint.commit], in: top))
            .map { $0.lowercased() })
        let untracked = try paths(gitData(["ls-files", "--others", "--exclude-standard", "-z"], in: top))
        let newFiles = untracked.filter { !$0.hasSuffix("/") && !inCheckpoint.contains($0.lowercased()) }
        let newSet = Set(newFiles)

        // Paths git writes: only ones the checkpoint just taken holds or that are not on disk (a file there but not
        // in it, an ignored one, could not be brought back by undoing), and not a folder now (its ignored contents
        // would go with it). New files are moved away below instead.
        let saved = Set(try paths(gitData(["ls-tree", "-r", "--name-only", "-z", before.commit], in: top)))
        var restored: [String] = [], skipped: [String] = []
        for path in changed where !newSet.contains(path) {
            var isFolder: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: (top as NSString).appendingPathComponent(path),
                                                        isDirectory: &isFolder)
            if exists && (isFolder.boolValue || !saved.contains(path)) { skipped.append(path) } else { restored.append(path) }
        }
        if !restored.isEmpty {
            let list = FileManager.default.temporaryDirectory.appendingPathComponent("cmds-checkpoint-\(UUID().uuidString)")
            try Data(restored.joined(separator: "\0").utf8).write(to: list)
            defer { try? FileManager.default.removeItem(at: list) }
            try git(["restore", "--source=\(checkpoint.commit)", "--worktree", "--no-recurse-submodules",
                     "--pathspec-from-file=\(list.path)", "--pathspec-file-nul"], in: top, timeout: 60)
        }
        // Then the files new since (an untracked nested repository, "name/", is its own project and stays).
        for path in newFiles { try remove(URL(fileURLWithPath: top).appendingPathComponent(path)) }
        return Restore(before: before, restored: restored, removed: newFiles, skipped: skipped)
    }

    /// Whether the untracked, not ignored files stay under `maxUntrackedFiles` and `maxUntrackedBytes`, and every
    /// untracked nested repository (listed as "name/", saved as a link) has a commit (else `git add` fails).
    static func untrackedFitsLimits(in top: String) -> Bool {
        guard let data = try? gitData(["ls-files", "--others", "--exclude-standard", "-z"], in: top) else { return false }
        let untracked = paths(data)
        guard untracked.count <= maxUntrackedFiles else { return false }
        var total: Int64 = 0
        for path in untracked {
            let full = (top as NSString).appendingPathComponent(path)
            if path.hasSuffix("/") {
                guard (try? Git.run(["rev-parse", "--verify", "--quiet", "HEAD"], in: full))?.succeeded == true else {
                    return false
                }
                continue
            }
            let attributes = try? FileManager.default.attributesOfItem(atPath: full)
            total += (attributes?[.size] as? NSNumber)?.int64Value ?? 0
            if total > maxUntrackedBytes { return false }
        }
        return true
    }

    private static func paths(_ data: Data) -> [String] {
        data.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
    }
}
#endif
