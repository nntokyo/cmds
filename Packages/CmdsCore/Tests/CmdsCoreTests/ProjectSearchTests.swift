#if os(macOS)
@testable import CmdsCore
import XCTest

final class ProjectSearchTests: XCTestCase {
    private var folder = ""

    override func setUpWithError() throws {
        folder = NSTemporaryDirectory() + "project-search-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        folder = realpath(folder, nil).map { path in defer { free(path) }; return String(cString: path) } ?? folder // `/private/var…`, as git writes it
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: folder) }

    private func write(_ name: String, _ text: String) throws {
        let path = folder + "/" + name
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    private func names(_ query: String, _ paths: [String]) -> [String] {
        ProjectSearch.names(query, in: .init(top: "/", paths: paths)).hits.map(\.path)
    }

    func testFilesAndLinesOfARepository() throws {
        try Git.check(["init", "--quiet"], in: folder)
        try write(".gitignore", "out/\n")
        try write("Sources/Main.swift", "import A\n    let Needle = 1 // needle\r\nlast\n")
        try Git.check(["add", "."], in: folder)
        try write("新しい メモ.md", "needle here\n--flag needle\n")
        try write("out/built.txt", "needle\n")
        // Settings of the person or the repository that change what git writes, or start a program.
        for setting in ["grep.column=true", "grep.heading=true", "grep.patternType=perl", "color.ui=always", "core.fsmonitor=touch \(folder)/ran"] {
            let parts = setting.split(separator: "=", maxSplits: 1).map(String.init)
            try Git.check(["config", parts[0], parts[1]], in: folder)
        }
        // From a folder in it: the whole repository.
        let files = try ProjectSearch.files(in: folder + "/Sources")
        XCTAssertEqual(files.top, folder)
        XCTAssertEqual(Set(files.paths), [".gitignore", "Sources/Main.swift", "新しい メモ.md"], "new files are in, ignored ones not")
        XCTAssertFalse(files.isCut)

        let any = try ProjectSearch.lines("needle", in: .init(top: folder, paths: []))
        XCTAssertEqual(any.hits.map { "\($0.path):\($0.line)" }.sorted(), ["Sources/Main.swift:2", "新しい メモ.md:1", "新しい メモ.md:2"])
        XCTAssertFalse(any.isCut)
        let hit = try XCTUnwrap(any.hits.first { $0.path == "Sources/Main.swift" })
        XCTAssertEqual(hit.text, "let Needle = 1 // needle")
        XCTAssertEqual(hit.positions, Array(4..<10))
        XCTAssertEqual(try ProjectSearch.lines("Needle", in: .init(top: folder, paths: [])).hits.map(\.line), [2], "a capital letter counts")
        XCTAssertEqual(try ProjectSearch.lines("--flag", in: .init(top: folder, paths: [])).hits.map(\.line), [2], "text that looks like an option")
        XCTAssertEqual(try ProjectSearch.lines("-O", in: .init(top: folder, paths: [])).hits, [])
        XCTAssertEqual(try ProjectSearch.lines("need.e", in: .init(top: folder, paths: [])).hits, [], "text, not a pattern")
        XCTAssertEqual(try ProjectSearch.lines("n", in: .init(top: folder, paths: [])).hits, [], "one letter is not searched")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder + "/ran"), "no program of the repository's settings")
    }

    private func lines(_ query: String) throws -> (hits: [String], isCut: Bool) {
        let found = try ProjectSearch.lines(query, in: ProjectSearch.files(in: folder))
        return (found.hits.map { "\($0.path):\($0.line)" }, found.isCut)
    }

    func testIgnoredFilesOfTheRepositoryAndOtherLetters() throws {
        try Git.check(["init", "--quiet"], in: folder)
        try write(".gitignore", "ign/\n")
        try write("ign/own.txt", "needle\n")
        try write("a.txt", "needle\nÜber\n")
        try Git.check(["add", "-f", "."], in: folder)
        try write("ign/other.txt", "needle\n")
        let found = try lines("needle")
        XCTAssertEqual(found.hits, ["a.txt:1", "ign/own.txt:1"])
        XCTAssertFalse(found.isCut)
        XCTAssertEqual(try lines("über").hits, ["a.txt:2"])
        XCTAssertEqual(try lines("ÜBER").hits, [])
    }

    func testOneLongLineDoesNotHideTheRest() throws {
        try Git.check(["init", "--quiet"], in: folder)
        try write("0.min.js", "needle" + String(repeating: "-", count: 3 << 20) + "\n")
        try write("1.log", String(repeating: "needle " + String(repeating: "-", count: 1000) + "\n", count: 4000))
        try write("u.txt", "needle\n")
        let found = try lines("needle")
        XCTAssertEqual(found.hits.first, "0.min.js:1")
        XCTAssertEqual(found.hits.last, "u.txt:1")
        XCTAssertEqual(found.hits.count, 2 + ProjectSearch.maxLinesPerFile)
        XCTAssertTrue(found.isCut)
    }

    func testOnlyFilesThatOpen() throws {
        try Git.check(["init", "--quiet"], in: folder)
        try write("gone.txt", "a")
        try write("here.txt", "a")
        try Git.check(["add", "."], in: folder)
        try FileManager.default.removeItem(atPath: folder + "/gone.txt")
        try write("inner/a.txt", "a")
        try Git.check(["init", "--quiet"], in: folder + "/inner")
        try Git.check(["-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "--quiet", "--allow-empty", "-m", "t"], in: folder + "/inner")
        let files = try ProjectSearch.files(in: folder)
        XCTAssertFalse(files.paths.contains("inner/"))
        XCTAssertEqual(ProjectSearch.openable(["gone.txt", "here.txt", "inner"].map { .init(path: $0, positions: []) }, in: folder).map(\.path), ["here.txt"])
    }

    /// Settings that come with a folder's `.git` neither start a program nor move the search elsewhere.
    func testSettingsOfTheRepository() throws {
        let source = folder + "/source", copy = folder + "/copy", ran = folder + "/ran"
        try write("source/x/.gitignore", "out\n")
        try Git.check(["init", "--quiet"], in: source)
        try Git.check(["add", "."], in: source)
        try Git.check(["-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "--quiet", "-m", "t"], in: source)
        try Git.check(["config", "uploadpack.allowFilter", "true"], in: source)
        try Git.check(["clone", "--quiet", "--no-local", "--no-checkout", "--filter=blob:none", "file://" + source, copy], in: folder)
        try Git.check(["read-tree", "HEAD"], in: copy)
        try Git.check(["update-index", "--skip-worktree", "x/.gitignore"], in: copy)
        try write("copy/x/new.txt", "needle\n")
        try Git.check(["config", "remote.origin.uploadpack", "touch '\(ran)'; false"], in: copy)
        XCTAssertEqual(try ProjectSearch.files(in: copy).paths.sorted(), ["x/.gitignore", "x/new.txt"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: ran))
        try Git.check(["config", "core.worktree", folder], in: copy)
        XCTAssertThrowsError(try ProjectSearch.files(in: copy)) { XCTAssertEqual($0 as? ProjectSearch.Failure, .notARepository) }
    }

    func testAFolderThatIsNoRepository() throws {
        try write("a.txt", "needle\n")
        XCTAssertThrowsError(try ProjectSearch.files(in: folder)) { XCTAssertEqual($0 as? ProjectSearch.Failure, .notARepository) }
    }

    func testCancelledSearchThrows() throws {
        try Git.check(["init", "--quiet"], in: folder)
        let cancellation = CommandOutput.Cancellation()
        cancellation.cancel()
        XCTAssertThrowsError(try ProjectSearch.lines("needle", in: .init(top: folder, paths: []), cancellation: cancellation)) { XCTAssertEqual($0 as? ProjectSearch.Failure, .cancelled) }
        XCTAssertEqual(ProjectSearch.names("a", in: .init(top: "/", paths: ["a"]), cancellation: cancellation).hits, [])
    }

    func testNames() {
        let paths = ["notes/palette/a.md", "App/CommandPalette.swift", "App/CommandPaletteItem.swift", "palette.txt", "x/other.swift", "資料/設計メモ.md"]
        XCTAssertEqual(names("palette", paths).first, "palette.txt")
        XCTAssertEqual(names("palette", paths).last, "notes/palette/a.md", "the name counts more than its folder")
        XCTAssertEqual(names("cmdpal", paths), ["App/CommandPalette.swift", "App/CommandPaletteItem.swift"])
        XCTAssertEqual(names("item app", paths), ["App/CommandPaletteItem.swift"])
        XCTAssertEqual(names("メモ", paths), ["資料/設計メモ.md"])
        XCTAssertEqual(names("めも", paths), ["資料/設計メモ.md"])
        XCTAssertEqual(names("App/CommandPalette", paths), ["App/CommandPalette.swift", "App/CommandPaletteItem.swift"], "a path as a compiler writes it")
        XCTAssertEqual(names("notes/pal", paths), ["notes/palette/a.md"])
        XCTAssertEqual(names("ｉｔｅｍ", paths), ["App/CommandPaletteItem.swift"], "full-width letters")
        XCTAssertEqual(names("zzz", paths), [])
        XCTAssertEqual(names(" ", paths), [])
        let hit = ProjectSearch.names("pal", in: .init(top: "/", paths: ["pal/my-pal.md"])).hits.first
        XCTAssertEqual(hit?.positions, [3, 4, 5], "only letters of the name are marked")
    }

    /// 50,000 files: an answer while typing, and the best one is not lost among those that only have the letters.
    func testManyFiles() {
        var paths = (0..<50_000).map { "Sources/Module\($0 % 300)/Views/SomeLongerComponentName\($0).swift" }
        paths.append("Sources/zz/Mode.swift")
        let files = ProjectSearch.Files(top: "/", paths: paths)
        XCTAssertEqual(ProjectSearch.names("mode", in: files).hits.first?.path, "Sources/zz/Mode.swift")
        XCTAssertEqual(ProjectSearch.names("somename4711", in: files).hits.first?.name, "SomeLongerComponentName4711.swift")
        let all = ProjectSearch.names("s", in: files)
        XCTAssertEqual(all.hits.count, ProjectSearch.maxFiles)
        XCTAssertTrue(all.isCut)
        XCTAssertFalse(ProjectSearch.names("somename4711", in: files).isCut)
        // Seconds in a debug build, about 0.1 s for each in a release build.
        let start = Date()
        for query in ["s", "so", "some", "views comp", "メモ"] { _ = ProjectSearch.names(query, in: files) }
        print("names of 50,000 files, 5 searches:", Date().timeIntervalSince(start))
    }

    func testParse() {
        func parse(_ text: String) -> (hits: [ProjectSearch.LineHit], isCut: Bool) { ProjectSearch.parse(Data(text.utf8), query: "x", anyCase: true) }
        // Older versions of git write `:` after the number.
        XCTAssertEqual(parse("a b\0" + "3:x\n" + "c\0" + "4\0" + "y: x\n").hits.map { "\($0.path)|\($0.line)|\($0.text)" }, ["a b|3|x", "c|4|y: x"])
        XCTAssertEqual(parse("a\0" + "3\0x\n" + "a\0" + "4\0xx").hits.map(\.line), [3], "an unfinished record is left out")
        let same = parse((1...30).map { "a\0\($0)\0x\n" }.joined() + "b\0" + "1\0x\n")
        XCTAssertEqual(same.hits.map(\.path), Array(repeating: "a", count: ProjectSearch.maxLinesPerFile) + ["b"])
        XCTAssertTrue(same.isCut)
        let many = parse((1...300).map { "f\($0)\0" + "1\0x\n" }.joined())
        XCTAssertEqual(many.hits.count, ProjectSearch.maxLines)
        XCTAssertTrue(many.isCut)
        let long = parse("a\0" + "1\0" + String(repeating: "-", count: 5000) + "x" + String(repeating: "-", count: 5000) + "\n").hits[0]
        XCTAssertLessThan(long.text.count, 200)
        XCTAssertEqual(long.positions.map { Array(long.text)[$0] }, ["x"])
    }
}
#endif
