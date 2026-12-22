import XCTest
@testable import CmdsCore

/// Branch and roots per folder, read again only when `.git`/`HEAD` change (#1172): every answer must match the uncached
/// walk and the three separate walks `GitInfo` had before (`LegacyGitInfo`).
final class GitInfoCacheTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("gitinfo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        root = URL(fileURLWithPath: CLIHandoff.resolvedPath(root.path))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func path(_ relative: String) -> String { root.appendingPathComponent(relative).path }

    /// A folder as `GitInfo` names it (standardized: `/private/var/…` is `/var/…`).
    private func folder(_ relative: String) -> String {
        URL(fileURLWithPath: path(relative), isDirectory: true).standardizedFileURL.path
    }

    private func mkdir(_ relative: String) throws {
        try FileManager.default.createDirectory(atPath: path(relative), withIntermediateDirectories: true)
    }

    /// Written like git does (a new file renamed over the old one).
    private func write(_ relative: String, _ text: String) throws {
        try Data(text.utf8).write(to: URL(fileURLWithPath: path(relative)), options: .atomic)
    }

    /// A repository with `.git/HEAD` on `branch`.
    private func repository(_ relative: String, branch: String = "main") throws {
        try mkdir("\(relative)/.git/refs/heads")
        try write("\(relative)/.git/HEAD", "ref: refs/heads/\(branch)\n")
    }

    /// A linked worktree of `repository` at `relative` on `branch`.
    private func worktree(_ relative: String, of repository: String, name: String, branch: String) throws {
        try mkdir("\(repository)/.git/worktrees/\(name)")
        try write("\(repository)/.git/worktrees/\(name)/HEAD", "ref: refs/heads/\(branch)\n")
        try mkdir(relative)
        try write("\(relative)/.git", "gitdir: \(path("\(repository)/.git/worktrees/\(name)"))\n")
    }

    /// The cache's answer, checked against the uncached functions.
    @discardableResult
    private func check(_ cache: GitInfoCache, _ relative: String, file: StaticString = #filePath,
                       line: UInt = #line) -> GitInfo.Info {
        let folder = path(relative)
        let info = cache.info(at: folder)
        // The cached answer, the uncached one and the walks from before #1172 agree.
        XCTAssertEqual(info, GitInfo.resolve(at: folder).info, file: file, line: line)
        XCTAssertEqual(info.branch, LegacyGitInfo.branch(at: folder), "branch", file: file, line: line)
        XCTAssertEqual(info.projectRoot, LegacyGitInfo.projectRoot(at: folder), "projectRoot", file: file, line: line)
        XCTAssertEqual(info.worktreeRoot, LegacyGitInfo.worktreeRoot(at: folder), "worktreeRoot", file: file,
                       line: line)
        return info
    }

    func testUnchangedFolderIsNotReadAgain() throws {
        try repository("repo")
        try mkdir("repo/sub/deep")
        try mkdir("plain")
        let cache = GitInfoCache()
        XCTAssertEqual(check(cache, "repo/sub/deep").branch, "main")
        XCTAssertNil(check(cache, "plain").branch)
        XCTAssertEqual(cache.reads, 2)
        // git writes inside .git all the time (index, logs) without changing any answer.
        try write("repo/.git/index", "x")
        try mkdir("repo/.git/logs")
        try write("repo/sub/file.txt", "y")
        for _ in 0..<3 {
            check(cache, "repo/sub/deep")
            check(cache, "plain")
        }
        XCTAssertEqual(cache.reads, 2)
    }

    func testBranchSwitchAndDetachedHead() throws {
        try repository("repo")
        let cache = GitInfoCache()
        XCTAssertEqual(check(cache, "repo").branch, "main")
        try write("repo/.git/HEAD", "ref: refs/heads/feature/x\n")
        XCTAssertEqual(check(cache, "repo").branch, "feature/x")
        try write("repo/.git/HEAD", "0123456789abcdef0123456789abcdef01234567\n")
        XCTAssertEqual(check(cache, "repo").branch, "0123456")
        XCTAssertEqual(cache.reads, 3)
    }

    func testHeadEditedInPlace() throws {
        try repository("repo")
        let cache = GitInfoCache()
        XCTAssertEqual(check(cache, "repo").branch, "main")
        // Same file (same inode), another size and modification time.
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path("repo/.git/HEAD")))
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data("ref: refs/heads/other\n".utf8))
        try handle.close()
        XCTAssertEqual(check(cache, "repo").branch, "other")
    }

    func testWorktreeBranchSwitch() throws {
        try repository("repo")
        try worktree("wt", of: "repo", name: "wt", branch: "feat")
        let cache = GitInfoCache()
        let info = check(cache, "wt")
        XCTAssertEqual(info.branch, "feat")
        XCTAssertEqual(info.projectRoot, path("repo")) // as the worktree's `.git` file names it
        XCTAssertEqual(info.worktreeRoot, folder("wt"))
        try write("repo/.git/worktrees/wt/HEAD", "ref: refs/heads/feat2\n")
        XCTAssertEqual(check(cache, "wt").branch, "feat2")
        // The main checkout's HEAD is not the worktree's.
        try write("repo/.git/HEAD", "ref: refs/heads/elsewhere\n")
        XCTAssertEqual(check(cache, "wt").branch, "feat2")
        XCTAssertEqual(cache.reads, 2)
    }

    func testNewWorktreeAndNewRepositoryBelow() throws {
        try repository("repo")
        try mkdir("repo/inner/sub")
        let cache = GitInfoCache()
        // A folder shown before the worktree exists: it belongs to the main checkout.
        XCTAssertEqual(check(cache, "repo/wt2/src").branch, "main")
        XCTAssertEqual(check(cache, "repo/inner/sub").worktreeRoot, folder("repo"))
        try worktree("repo/wt2", of: "repo", name: "wt2", branch: "feat3")
        try mkdir("repo/wt2/src")
        let worktree = check(cache, "repo/wt2/src")
        XCTAssertEqual(worktree.branch, "feat3")
        XCTAssertEqual(worktree.worktreeRoot, folder("repo/wt2"))
        // `git init` in a subfolder.
        try repository("repo/inner", branch: "nested")
        let nested = check(cache, "repo/inner/sub")
        XCTAssertEqual(nested.branch, "nested")
        XCTAssertEqual(nested.projectRoot, folder("repo/inner"))
    }

    func testWorktreeFilePointingElsewhere() throws {
        try repository("repo")
        try worktree("wt", of: "repo", name: "a", branch: "one")
        try mkdir("repo/.git/worktrees/b")
        try write("repo/.git/worktrees/b/HEAD", "ref: refs/heads/two\n")
        let cache = GitInfoCache()
        XCTAssertEqual(check(cache, "wt").branch, "one")
        try write("wt/.git", "gitdir: \(path("repo/.git/worktrees/b"))\n")
        XCTAssertEqual(check(cache, "wt").branch, "two")
        try write("wt/.git", "not a git file\n")
        let broken = check(cache, "wt")
        XCTAssertNil(broken.branch)
        XCTAssertEqual(broken.projectRoot, folder("wt"))
    }

    func testFolderDeletedAndRecreated() throws {
        try repository("repo")
        try mkdir("repo/sub")
        let cache = GitInfoCache()
        XCTAssertEqual(check(cache, "repo/sub").branch, "main")
        try FileManager.default.removeItem(atPath: path("repo"))
        let gone = check(cache, "repo/sub")
        XCTAssertNil(gone.branch)
        XCTAssertNil(gone.projectRoot)
        XCTAssertNil(gone.worktreeRoot)
        try repository("repo", branch: "again")
        XCTAssertEqual(check(cache, "repo/sub").branch, "again")
    }

    func testDotGitTurnsFromFolderIntoFile() throws {
        try repository("a")
        try worktree("b", of: "a", name: "b", branch: "wt")
        let cache = GitInfoCache()
        XCTAssertEqual(check(cache, "a").branch, "main")
        // `a/.git` becomes a gitdir file pointing at `b`'s worktree folder.
        try FileManager.default.moveItem(atPath: path("a/.git"), toPath: path("moved.git"))
        try write("a/.git", "gitdir: \(path("moved.git/worktrees/b"))\n")
        let info = check(cache, "a")
        XCTAssertEqual(info.branch, "wt")
        XCTAssertEqual(info.projectRoot, folder("a"))
    }

    func testKeepForgetsHiddenFolders() throws {
        try repository("repo")
        let cache = GitInfoCache()
        check(cache, "repo")
        cache.keep(only: [path("repo")])
        check(cache, "repo")
        XCTAssertEqual(cache.reads, 1)
        cache.keep(only: [])
        check(cache, "repo")
        XCTAssertEqual(cache.reads, 2)
    }
}

/// `GitInfo` as it was before #1172 (three walks with `FileManager`), the reference the one-walk version must match.
private enum LegacyGitInfo {
    static func branch(at path: String) -> String? {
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

    static func projectRoot(at path: String) -> String? {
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

    static func worktreeRoot(at path: String) -> String? {
        let fileManager = FileManager.default
        var directory = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        while true {
            if fileManager.fileExists(atPath: directory.appendingPathComponent(".git").path) { return directory.path }
            let parent = directory.deletingLastPathComponent()
            if parent.path == directory.path { return nil }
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
