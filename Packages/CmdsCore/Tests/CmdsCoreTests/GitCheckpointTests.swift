import XCTest
@testable import CmdsCore

/// Checkpoints of a work tree (#1096): taken without touching the person's index or HEAD, restored with new files
/// handed to the caller (the Trash), undoable.
final class GitCheckpointTests: XCTestCase {
    private var root: String!
    private var repo: String!

    override func setUpWithError() throws {
        try XCTSkipIf(Git.executable == nil, "git is not installed")
        root = WorktreePaths.canonical(NSTemporaryDirectory() + "cmds-checkpoint-tests-" + UUID().uuidString)
        repo = root + "/app"
        try FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: true)
        try git(["init", "--quiet", "-b", "master"])
        for (key, value) in [("core.hooksPath", "/dev/null"), ("commit.gpgsign", "false"),
                             ("user.name", "cmds test"), ("user.email", "test@example.invalid")] {
            try git(["config", key, value])
        }
        try write("a.txt", "one\n")
        try write(".gitignore", "build/\n")
        try git(["add", "-A"])
        try git(["commit", "--quiet", "-m", "first"])
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(atPath: root) }
    }

    @discardableResult
    private func git(_ arguments: [String]) throws -> String { try Git.check(arguments, in: repo) }

    private func write(_ path: String, _ text: String) throws {
        let url = URL(fileURLWithPath: repo).appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func read(_ path: String) -> String? {
        try? String(contentsOfFile: repo + "/" + path, encoding: .utf8)
    }

    /// #1366: only what changed after the prompt, committed or not, whoever did it; the index stays.
    func testChangesSinceAPrompt() throws {
        try write("a.txt", "before the prompt\n")
        try write("old.txt", "untracked before\n")
        let first = try GitCheckpoint.current(in: repo, title: "first")
        XCTAssertTrue(first.isNew)
        XCTAssertTrue(try GitCheckpoint.changes(since: first.checkpoint, named: "x", in: repo).text.hasSuffix("# No changes since then.\n"))
        let same = try GitCheckpoint.current(in: repo, title: "second")
        XCTAssertFalse(same.isNew)
        XCTAssertEqual(same.checkpoint.commit, first.checkpoint.commit)

        try write("committed.txt", "in a commit\n")
        try git(["add", "committed.txt"])
        try git(["commit", "--quiet", "-m", "between"])
        try write("new.txt", "by hand\n")
        // Another agent's prompt in the same folder makes a newer checkpoint: the first one still counts for this pane.
        try GitCheckpoint.take(in: repo, title: "another agent")
        // The person's own git settings do not change how the diff is written.
        try git(["config", "diff.noprefix", "true"])
        try write("a.txt", "after the prompt\n")
        try git(["add", "a.txt"])
        let status = try git(["status", "--porcelain"])
        let changes = try GitCheckpoint.changes(since: first.checkpoint, named: "the last prompt", in: repo)
        XCTAssertTrue(changes.text.hasPrefix("# Changes in \(repo!) (master) since the last prompt\n"), changes.text)
        for line in ["+in a commit", "+by hand", "-before the prompt", "+after the prompt", "+++ b/a.txt"] { XCTAssertTrue(changes.text.contains("\n" + line + "\n"), line) }
        XCTAssertFalse(changes.text.contains("old.txt"), "it was there before the prompt")
        XCTAssertFalse(changes.text.contains("-one"), "compared with the prompt, not with the last commit")
        XCTAssertEqual(try git(["status", "--porcelain"]), status)
    }

    /// Ignored after the prompt, but still there: not deleted.
    func testAFileIgnoredSinceIsNotShownAsDeleted() throws {
        try write("local.cfg", "same\n")
        try write("sub/日本.txt", "in a repository made later\n")
        try write("removed.cfg", "gone\n")
        let prompt = try GitCheckpoint.current(in: repo, title: "x").checkpoint
        try write(".gitignore", "build/\n*.cfg\n")
        // Grown since it is ignored: never copied into git.
        try write("local.cfg", String(repeating: "grown\n", count: 1000))
        try Git.check(["init", "--quiet"], in: repo + "/sub")
        for command in [["add", "-A"], ["-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "--quiet", "-m", "x"]] { try Git.check(command, in: repo + "/sub") }
        try FileManager.default.removeItem(atPath: repo + "/removed.cfg")
        let text = try GitCheckpoint.changes(since: prompt, named: "x", in: repo).text
        XCTAssertTrue(text.contains("# Not compared, may have changed (git ignores them now, or they are in a repository of their own):\n#   local.cfg\n#   sub/日本.txt\n\n"), text)
        XCTAssertFalse(text.contains("-same") || text.contains("grown") || text.contains("-in a repository"), text)
        XCTAssertTrue(text.contains("-gone"), text)
    }

    /// Something else is at the path now: the file is gone, and said so.
    func testAFileReplacedByAFolderOrBehindALinkIsDeleted() throws {
        try write("x", "a file\n")
        try write("d/a", "in a folder\n")
        let prompt = try GitCheckpoint.current(in: repo, title: "x").checkpoint
        try FileManager.default.removeItem(atPath: repo + "/x")
        try write("x/new", "in a folder of its name\n")
        try FileManager.default.moveItem(atPath: repo + "/d", toPath: root + "/moved")
        try FileManager.default.createSymbolicLink(atPath: repo + "/d", withDestinationPath: root + "/moved")
        let text = try GitCheckpoint.changes(since: prompt, named: "x", in: repo).text
        XCTAssertTrue(text.contains("--- a/x\n+++ /dev/null"), text)
        XCTAssertTrue(text.contains("--- a/d/a\n+++ /dev/null") || text.contains("rename from d/a"), text)
        XCTAssertFalse(text.contains("# Not compared"), text)
    }

    func testALongDiffNamesEveryFileFirst() throws {
        let prompt = try GitCheckpoint.current(in: repo, title: "x").checkpoint
        try write("a.log", String(repeating: "0123456789abcde\n", count: (Worktrees.maxDiffSize >> 4) + 1))
        try write("src/日.swift", "let z = 1\n")
        let text = try GitCheckpoint.changes(since: prompt, named: "x", in: repo).text
        XCTAssertTrue(text.contains("#   A\tsrc/日.swift\n"))
        XCTAssertTrue(text.hasSuffix("# … cut: the diff is too long.\n"))
    }

    func testACheckpointThatGitForgotIsAnError() throws {
        var prompt = try GitCheckpoint.current(in: repo, title: "x").checkpoint
        prompt.commit = String(repeating: "1", count: 40)
        XCTAssertThrowsError(try GitCheckpoint.changes(since: prompt, named: "x", in: repo)) { XCTAssertEqual($0 as? GitCheckpoint.Failure, .gone) }
    }

    func testNoFilesToCompareWithIsAnError() throws {
        XCTAssertThrowsError(try GitCheckpoint.current(in: root, title: "x")) { XCTAssertEqual($0 as? GitCheckpoint.Failure, .notAWorkTree) }
        XCTAssertNil(try GitCheckpoint.take(in: root, title: "x"))
    }

    func testTakingLeavesIndexAndHeadAloneAndSkipsAnUnchangedTree() throws {
        try write("a.txt", "two\n")
        try write("new.txt", "untracked\n")
        try write("build/out.o", "ignored\n")
        try git(["add", "a.txt"])  // a staged change of the person's own
        let statusBefore = try git(["status", "--porcelain"])
        let head = try git(["rev-parse", "HEAD"])

        let checkpoint = try XCTUnwrap(GitCheckpoint.take(in: repo + "/build", title: "Fix the bug\nmore text"))
        XCTAssertEqual(checkpoint.title, "Fix the bug")
        XCTAssertEqual(try git(["status", "--porcelain"]), statusBefore, "the index is untouched")
        XCTAssertEqual(try git(["rev-parse", "HEAD"]), head)
        XCTAssertEqual(try git(["rev-parse", checkpoint.commit + "^"]), head, "HEAD is its parent")
        let files = try git(["ls-tree", "-r", "--name-only", checkpoint.commit]).split(separator: "\n")
        XCTAssertEqual(Set(files), [".gitignore", "a.txt", "new.txt"], "untracked kept, ignored left out")

        XCTAssertNil(try GitCheckpoint.take(in: repo, title: "again"), "nothing changed")
        XCTAssertEqual(try GitCheckpoint.list(in: repo).map(\.commit), [checkpoint.commit])
    }

    func testRestoreBringsFilesBackMovesNewOnesAwayAndCanBeUndone() throws {
        try write("keep.txt", "untracked before\n")
        let start = Date(timeIntervalSince1970: 1_000)
        let checkpoint = try XCTUnwrap(GitCheckpoint.take(in: repo, title: "turn 1", now: start))

        // The agent's turn: edits a tracked file, deletes the untracked one, adds files.
        try write("a.txt", "changed\n")
        try FileManager.default.removeItem(atPath: repo + "/keep.txt")
        try write("src/added.swift", "new\n")
        try write("build/cache", "ignored\n")

        XCTAssertEqual(Set(try GitCheckpoint.changes(to: checkpoint, in: repo)), ["a.txt", "keep.txt", "src/added.swift"])
        var moved: [String] = []
        let result = try GitCheckpoint.restore(checkpoint, in: repo, now: start.addingTimeInterval(60)) { url in
            moved.append(url.lastPathComponent)
            try FileManager.default.removeItem(at: url)
        }
        XCTAssertEqual(read("a.txt"), "one\n")
        XCTAssertEqual(read("keep.txt"), "untracked before\n")
        XCTAssertNil(read("src/added.swift"))
        XCTAssertEqual(read("build/cache"), "ignored\n", "ignored files stay")
        XCTAssertEqual(moved, ["added.swift"])
        XCTAssertEqual(result.removed, ["src/added.swift"])
        XCTAssertEqual(try git(["status", "--porcelain", "--", "a.txt"]), "", "a.txt matches HEAD again")

        // Undo: the checkpoint taken before the restore.
        let before = try XCTUnwrap(result.before)
        _ = try GitCheckpoint.restore(before, in: repo, now: start.addingTimeInterval(120)) { try FileManager.default.removeItem(at: $0) }
        XCTAssertEqual(read("a.txt"), "changed\n")
        XCTAssertEqual(read("src/added.swift"), "new\n")
        XCTAssertNil(read("keep.txt"))
    }

    func testTrackedFilesAddedSinceGoAndIgnoredOnesStay() throws {
        try write("notes.txt", "untracked at the checkpoint\n")
        let checkpoint = try XCTUnwrap(GitCheckpoint.take(in: repo, title: "before", now: Date(timeIntervalSince1970: 1_000)))
        try write("committed.txt", "added and committed by the agent\n")
        try git(["add", "committed.txt"])
        try git(["commit", "--quiet", "-m", "agent"])
        // A file of the checkpoint, ignored now and edited: not saved before the restore, so never overwritten.
        try write(".gitignore", "build/\nnotes.txt\n")
        try write("notes.txt", "local edit\n")
        let result = try GitCheckpoint.restore(checkpoint, in: repo, now: Date(timeIntervalSince1970: 1_060)) { _ in }
        XCTAssertNil(read("committed.txt"), "a tracked file added since is removed")
        XCTAssertEqual(read("notes.txt"), "local edit\n")
        XCTAssertTrue(result.skipped.contains("notes.txt"))
        XCTAssertEqual(read(".gitignore"), "build/\n")
    }

    func testEachWorkTreeHasItsOwnCheckpoints() throws {
        try GitCheckpoint.take(in: repo, title: "main tree", now: Date(timeIntervalSince1970: 1_000))
        let linked = root + "/linked"
        try git(["worktree", "add", "--quiet", "-b", "other", linked])
        XCTAssertTrue(try GitCheckpoint.list(in: linked).isEmpty)
        XCTAssertEqual(try GitCheckpoint.list(in: repo).count, 1)
    }

    func testRepositoriesWithFiltersAreLeftOut() throws {
        try write(".gitattributes", "*.bin filter=lfs diff=lfs merge=lfs -text\n")
        XCTAssertThrowsError(try GitCheckpoint.take(in: repo, title: "x"))
    }

    func testANestedRepositoryIsNeverMovedAway() throws {
        let checkpoint = try XCTUnwrap(GitCheckpoint.take(in: repo, title: "before", now: Date(timeIntervalSince1970: 1_000)))
        try FileManager.default.createDirectory(atPath: repo + "/nested", withIntermediateDirectories: true)
        try Git.check(["init", "--quiet"], in: repo + "/nested")
        try write("nested/file.txt", "its own project\n")
        for (key, value) in [("user.name", "t"), ("user.email", "t@example.invalid"), ("commit.gpgsign", "false")] {
            try Git.check(["config", key, value], in: repo + "/nested")
        }
        try Git.check(["add", "-A"], in: repo + "/nested")
        try Git.check(["commit", "--quiet", "-m", "n"], in: repo + "/nested")
        var moved: [String] = []
        _ = try GitCheckpoint.restore(checkpoint, in: repo, now: Date(timeIntervalSince1970: 1_060)) { moved.append($0.path) }
        XCTAssertEqual(moved, [])
        XCTAssertEqual(read("nested/file.txt"), "its own project\n")
    }

    func testOnlyTheNewestAreKept() throws {
        for index in 0..<(GitCheckpoint.keep + 3) {
            try write("a.txt", "\(index)\n")
            try GitCheckpoint.take(in: repo, title: "t\(index)", now: Date(timeIntervalSince1970: Double(1_000 + index)))
        }
        let list = try GitCheckpoint.list(in: repo)
        XCTAssertEqual(list.count, GitCheckpoint.keep)
        XCTAssertEqual(list.first?.title, "t\(GitCheckpoint.keep + 2)")
    }

    func testTooManyUntrackedBytesSkipTheCheckpoint() throws {
        try Data(count: Int(GitCheckpoint.maxUntrackedBytes) + 1).write(to: URL(fileURLWithPath: repo + "/big.bin"))
        XCTAssertNil(try GitCheckpoint.take(in: repo, title: "x"))
        XCTAssertTrue(try GitCheckpoint.list(in: repo).isEmpty)
    }

    func testOutsideARepository() throws {
        XCTAssertNil(try GitCheckpoint.take(in: root, title: "x"))
    }
}
