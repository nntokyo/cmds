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
