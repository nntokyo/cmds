import XCTest
@testable import CmdsCore

final class SlashCommandsTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("slash-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ path: String, _ text: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func testCommandsSkillsAndBuiltIns() throws {
        try write("config/commands/deploy.md", "---\ndescription: \"Deploy the site\"\n---\nRun the deploy.")
        try write("config/commands/team/review.md", "# Review the branch\n\nSteps…")
        try write("config/skills/pdf/SKILL.md", "---\nname: pdf-tools\ndescription: Work with PDFs\n---\n")
        try write("project/.claude/commands/deploy.md", "Project deploy")
        let all = SlashCommands.claude(configDir: root.appendingPathComponent("config").path,
                                       cwd: root.appendingPathComponent("project").path, home: root.path)
        let byName = Dictionary(all.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(byName["deploy"]?.source, .project) // the project's wins
        XCTAssertEqual(byName["deploy"]?.description, "Project deploy")
        XCTAssertEqual(byName["review"]?.description, "Review the branch (team)") // subfolders only label it
        XCTAssertEqual(byName["pdf-tools"]?.source, .skill)
        XCTAssertEqual(byName["pdf-tools"]?.description, "Work with PDFs")
        XCTAssertEqual(byName["compact"]?.source, .builtIn)
        XCTAssertEqual(all.map(\.name), all.map(\.name).sorted())
    }

    func testCRLFBOMBlockScalarsAndSymlinkedFolder() throws {
        try write("real/commands/a.md", "\u{FEFF}---\r\ndescription: Windows file\r\n---\r\nBody\r\n")
        try write("real/commands/b.md", "---\ndescription: >\n  Folded text\n  on two lines\nother: x\n---\n")
        try write("real/commands/with space.md", "Not typeable")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("config"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("config/commands"),
                                                   withDestinationURL: root.appendingPathComponent("real/commands"))
        let all = SlashCommands.claude(configDir: root.appendingPathComponent("config").path, cwd: nil, home: root.path)
        let byName = Dictionary(all.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(byName["a"]?.description, "Windows file")
        XCTAssertEqual(byName["b"]?.description, "Folded text on two lines")
        XCTAssertNil(byName["with space"])
    }

    func testMissingFoldersGiveBuiltIns() {
        let all = SlashCommands.claude(configDir: root.appendingPathComponent("none").path, cwd: nil, home: root.path)
        XCTAssertEqual(all.count, SlashCommands.claudeBuiltIns.count)
    }

    func testMatchingAndTypedName() {
        let all = SlashCommands.claudeBuiltIns
        let found = SlashCommands.matching("co", in: all).map(\.name)
        XCTAssertEqual(Array(found.prefix(4)), ["compact", "config", "context", "cost"]) // starting with it first
        XCTAssertTrue(found.contains("doctor") == false)
        XCTAssertEqual(SlashCommands.matching("view", in: all).map(\.name), ["review", "security-review"]) // inside
        XCTAssertEqual(SlashCommands.matching("CLE", in: all).map(\.name), ["clear"])
        XCTAssertEqual(SlashCommands.typedName(in: "/comp"), "comp")
        XCTAssertEqual(SlashCommands.typedName(in: "/"), "")
        XCTAssertNil(SlashCommands.typedName(in: "/compact now"))
        XCTAssertNil(SlashCommands.typedName(in: "hello"))
    }
}
