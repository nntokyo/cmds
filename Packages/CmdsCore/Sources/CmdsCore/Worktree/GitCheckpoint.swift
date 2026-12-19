#if os(macOS)
import Foundation

/// Checkpoints of a git work tree, taken when an agent's turn starts (#1096): return to the files as they were before
/// a turn.
///
/// A checkpoint is a commit of the whole work tree (tracked and untracked files; ignored ones left out) built with a
/// temporary index, so the person's index, HEAD, branches and stash are never touched. It is kept as
/// `refs/cmds/checkpoints/<milliseconds>`; the newest `keep` are kept. Blocking: call it off the main thread.
public enum GitCheckpoint {
    public static let refPrefix = "refs/cmds/checkpoints/"
    /// Checkpoints kept per repository.
    public static let keep = 50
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
        /// Files written or removed by git (tracked paths).
        public var changed: [String]
        /// Files new since the checkpoint (untracked, not ignored), moved away by `remove`.
        public var removed: [String]
    }

    private static let identity = ["GIT_AUTHOR_NAME": "cmds", "GIT_AUTHOR_EMAIL": "cmds@localhost",
                                   "GIT_COMMITTER_NAME": "cmds", "GIT_COMMITTER_EMAIL": "cmds@localhost"]

    /// The top folder of the work tree `directory` is in; nil outside one (or in a bare repository).
    public static func workTree(of directory: String) -> String? {
        guard let output = try? Git.run(["rev-parse", "--show-toplevel"], in: directory), output.succeeded,
              !output.text.isEmpty else { return nil }
        return output.text
    }

    /// The tree of the work tree as it is now, written to the object store with a temporary index.
    static func snapshotTree(in top: String) throws -> String {
        let gitDir = try Git.check(["rev-parse", "--absolute-git-dir"], in: top)
        let index = (gitDir as NSString).appendingPathComponent("cmds-checkpoint-index-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(atPath: index) }
        // A copy of the real index keeps git's file stat cache: only changed files are read again.
        let real = (gitDir as NSString).appendingPathComponent("index")
        if FileManager.default.fileExists(atPath: real) { try FileManager.default.copyItem(atPath: real, toPath: index) }
        let environment = ["GIT_INDEX_FILE": index]
        try Git.check(["add", "-A", "--", "."], in: top, timeout: 60, environment: environment)
        return try Git.check(["write-tree"], in: top, environment: environment)
    }

    /// Takes a checkpoint titled `title`; nil when the files are the same as in the newest one.
    @discardableResult
    public static func take(in directory: String, title: String, now: Date = Date()) throws -> Checkpoint? {
        guard let top = workTree(of: directory), untrackedFitsLimits(in: top) else { return nil }
        let tree = try snapshotTree(in: top)
        if let newest = try list(in: top).first,
           (try? Git.check(["rev-parse", newest.commit + "^{tree}"], in: top)) == tree { return nil }
        let line = TranscriptText.firstLine(title, maxLength: maxTitle)
        let message = line.isEmpty ? "checkpoint" : line
        var arguments = ["commit-tree", tree, "-m", message]
        if let head = try? Git.check(["rev-parse", "--verify", "--quiet", "HEAD"], in: top), !head.isEmpty {
            arguments += ["-p", head]
        }
        let date = "\(Int(now.timeIntervalSince1970)) +0000"
        let commit = try Git.check(arguments, in: top,
                                   environment: identity.merging(["GIT_AUTHOR_DATE": date, "GIT_COMMITTER_DATE": date]) { $1 })
        var millis = Int(now.timeIntervalSince1970 * 1000)
        // Two checkpoints in one millisecond: the next free name.
        while try Git.run(["show-ref", "--verify", "--quiet", refPrefix + String(millis)], in: top).succeeded { millis += 1 }
        let ref = refPrefix + String(millis)
        try Git.check(["update-ref", ref, commit], in: top)
        try prune(in: top)
        return Checkpoint(ref: ref, commit: commit, date: Date(timeIntervalSince1970: TimeInterval(millis) / 1000),
                          title: message)
    }

    /// The checkpoints of the repository `directory` is in, newest first.
    public static func list(in directory: String) throws -> [Checkpoint] {
        let text = try Git.check(["for-each-ref", "--format=%(refname)%00%(objectname)%00%(subject)", refPrefix],
                                 in: directory)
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
        for old in try list(in: top).dropFirst(keep) {
            try Git.check(["update-ref", "-d", old.ref], in: top)
        }
    }

    /// Paths that differ between the work tree now and `checkpoint` (what a restore changes).
    public static func changes(to checkpoint: Checkpoint, in directory: String) throws -> [String] {
        guard let top = workTree(of: directory) else { return [] }
        let tree = try snapshotTree(in: top)
        return try paths(Git.checkedOutput(["diff-tree", "-r", "--name-only", "-z", "--no-renames", tree, checkpoint.commit],
                                           in: top).stdout)
    }

    /// Sets the work tree's files to `checkpoint`'s, after taking a checkpoint of them as they are. Files new since
    /// (untracked, not ignored, not in the checkpoint) go to `remove` (the Trash in the app). HEAD, the index and
    /// ignored files are left alone.
    public static func restore(_ checkpoint: Checkpoint, in directory: String, now: Date = Date(),
                               remove: (URL) throws -> Void) throws -> Restore {
        guard let top = workTree(of: directory) else { throw WorktreeError.gitFailed(command: "git", message: "not a git work tree") }
        // Only when the files as they are can be saved first (else the restore could not be undone).
        guard untrackedFitsLimits(in: top) else {
            throw WorktreeError.gitFailed(command: "git", message: "too many or too large new files to save them first; commit or ignore them")
        }
        let before = try take(in: top, title: "Before restoring: \(checkpoint.title)", now: now)
        let changed = try changes(to: checkpoint, in: top)
        let inCheckpoint = Set(try paths(Git.checkedOutput(["ls-tree", "-r", "--name-only", "-z", checkpoint.commit],
                                                           in: top).stdout))
        let untracked = try paths(Git.checkedOutput(["ls-files", "--others", "--exclude-standard", "-z"], in: top).stdout)
        // An untracked nested repository lists as "name/": it is never moved away (it is its own project).
        let removed = untracked.filter { !$0.hasSuffix("/") && !inCheckpoint.contains($0) }
        for path in removed { try remove(URL(fileURLWithPath: top).appendingPathComponent(path)) }
        try Git.check(["restore", "--source=\(checkpoint.commit)", "--worktree", "--", "."], in: top, timeout: 60)
        return Restore(before: before, changed: changed, removed: removed)
    }

    /// Whether the untracked, not ignored files stay under `maxUntrackedFiles` and `maxUntrackedBytes`.
    static func untrackedFitsLimits(in top: String) -> Bool {
        guard let output = try? Git.checkedOutput(["ls-files", "--others", "--exclude-standard", "-z"], in: top) else {
            return false
        }
        let untracked = paths(output.stdout)
        guard untracked.count <= maxUntrackedFiles else { return false }
        var total: Int64 = 0
        for path in untracked {
            let attributes = try? FileManager.default.attributesOfItem(atPath: (top as NSString).appendingPathComponent(path))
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
