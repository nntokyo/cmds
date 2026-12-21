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

    /// #712: commands and skills of enabled plugins, as `plugin:name`; project installs only in their project.
    func testPluginCommands() throws {
        let cache = root.appendingPathComponent("config/plugins/cache")
        try write("config/plugins/cache/tools/.claude-plugin/plugin.json", #"{"name": "devtools"}"#)
        try write("config/plugins/cache/tools/commands/lint.md", "---\ndescription: Lint the code\n---\n")
        try write("config/plugins/cache/tools/skills/fmt/SKILL.md", "---\nname: format\ndescription: Format files\n---\n")
        try write("config/plugins/cache/off/commands/hidden.md", "Hidden")
        try write("config/plugins/cache/local/commands/here.md", "Only in the project")
        try write("config/plugins/cache/elsewhere/commands/there.md", "Another project")
        let project = root.appendingPathComponent("project").path
        let installed: [String: Any] = ["version": 2, "plugins": [
            "tools@market": [["scope": "user", "installPath": cache.appendingPathComponent("tools").path]],
            "off@market": [["scope": "user", "installPath": cache.appendingPathComponent("off").path]],
            "local@market": [["scope": "project", "projectPath": project, "installPath": cache.appendingPathComponent("local").path]],
            "elsewhere@market": [["scope": "local", "projectPath": root.appendingPathComponent("other").path,
                                  "installPath": cache.appendingPathComponent("elsewhere").path]],
        ]]
        try write("config/plugins/installed_plugins.json",
                  String(decoding: try JSONSerialization.data(withJSONObject: installed), as: UTF8.self))
        try write("config/settings.json", #"{"enabledPlugins": {"tools@market": true, "off@market": true}}"#)
        try write("project/.claude/settings.local.json", #"{"enabledPlugins": {"off@market": false}}"#)
        try FileManager.default.createDirectory(atPath: project + "/sub", withIntermediateDirectories: true)
        let all = SlashCommands.claude(configDir: root.appendingPathComponent("config").path, cwd: project, home: root.path)
        let byName = Dictionary(all.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(byName["devtools:lint"]?.description, "Lint the code")
        XCTAssertEqual(byName["devtools:lint"]?.source, .plugin)
        XCTAssertEqual(byName["devtools:format"]?.description, "Format files")
        XCTAssertEqual(byName["local:here"]?.description, "Only in the project")
        XCTAssertNil(byName["off:hidden"]) // turned off by the project's local settings
        XCTAssertNil(byName["elsewhere:there"]) // installed for another project
        let below = SlashCommands.claude(configDir: root.appendingPathComponent("config").path, cwd: project + "/sub", home: root.path)
        XCTAssertTrue(below.contains { $0.name == "local:here" })
        XCTAssertTrue(below.contains { $0.name == "off:hidden" }) // the subfolder has no settings of its own
        let outside = SlashCommands.claude(configDir: root.appendingPathComponent("config").path, cwd: nil, home: root.path)
        XCTAssertFalse(outside.contains { $0.name == "local:here" })
        XCTAssertTrue(outside.contains { $0.name == "devtools:lint" })
    }

    /// Review of #712: nested names, manifest paths, root skill, defaultEnabled, non-Bool entries.
    func testPluginLayouts() throws {
        let cache = root.appendingPathComponent("config/plugins/cache")
        try write("config/plugins/cache/a/commands/db/migrate.md", "Migrate")
        try write("config/plugins/cache/a/commands/x.md", "Top")
        try write("config/plugins/cache/b/.claude-plugin/plugin.json",
                  #"{"name": "b", "commands": ["./extra/go.md", "./more", "../a/commands/x.md"], "skills": "./kits"}"#)
        try write("config/plugins/cache/b/commands/ghost.md", "Replaced by the manifest")
        try write("config/plugins/cache/b/extra/go.md", "Go")
        try write("config/plugins/cache/b/more/sub/deep.md", "Deep")
        try write("config/plugins/cache/b/kits/k1/SKILL.md", "---\nname: kit-one\n---\nKit")
        try write("config/plugins/cache/c/.claude-plugin/plugin.json",
                  #"{"name": "c", "commands": {"hello": {"description": "Say hello"}}}"#)
        try write("config/plugins/cache/c/SKILL.md", "---\nname: solo\ndescription: Root skill\n---\n")
        try write("config/plugins/cache/d/.claude-plugin/plugin.json", #"{"name": "d", "defaultEnabled": false}"#)
        try write("config/plugins/cache/d/commands/off.md", "Off by default")
        try write("config/plugins/cache/e/commands/listed.md", "Version list entry")
        let plugins = ["a", "b", "c", "d", "e"].reduce(into: [String: Any]()) {
            $0[$1 + "@m"] = [["scope": "user", "installPath": cache.appendingPathComponent($1).path]]
        }
        try write("config/plugins/installed_plugins.json",
                  String(decoding: try JSONSerialization.data(withJSONObject: ["version": 2, "plugins": plugins]), as: UTF8.self))
        try write("config/settings.json", #"{"enabledPlugins": {"e@m": ["1.0.0"]}}"#)
        let names = Set(SlashCommands.claude(configDir: root.appendingPathComponent("config").path, cwd: nil, home: root.path).map(\.name))
        XCTAssertTrue(names.isSuperset(of: ["a:db:migrate", "a:x", "b:go", "b:sub:deep", "b:kit-one", "c:hello", "c:solo"]), "\(names)")
        XCTAssertFalse(names.contains("b:ghost")) // the manifest's commands replace commands/
        XCTAssertFalse(names.contains("b:x")) // a path outside the plugin
        XCTAssertFalse(names.contains("d:off")) // defaultEnabled: false
        XCTAssertFalse(names.contains("e:listed")) // only true enables
    }

    func testFullWidthSlash() {
        XCTAssertEqual(SlashCommands.typedName(in: "\u{FF0F}"), "")
        XCTAssertEqual(SlashCommands.typedName(in: "\u{FF0F}comp"), "comp")
        XCTAssertEqual(SlashCommands.typedName(in: "\u{FF0F}\u{FF43}\u{FF4F}"), "co") // full-width letters
        XCTAssertNil(SlashCommands.typedName(in: "\u{FF0F}comp\u{3000}x")) // an ideographic space ends the name
        XCTAssertEqual(SlashCommands.typedName(in: "/レビュー"), "レビュー") // katakana stays full width
        XCTAssertEqual(SlashCommands.typedName(in: "\u{FF0F}レビュー"), "レビュー")
        let known = SlashCommands.claudeBuiltIns
        XCTAssertEqual(SlashCommands.asciiCommand("\u{FF0F}compact", known: known), "/compact")
        XCTAssertEqual(SlashCommands.asciiCommand("\u{FF0F}\u{FF43}ompact keep the API\nnotes", known: known), "/compact keep the API\nnotes")
        XCTAssertEqual(SlashCommands.asciiCommand("\u{FF0F}nothing here", known: known), "\u{FF0F}nothing here")
        XCTAssertEqual(SlashCommands.asciiCommand("a \u{FF0F}compact", known: known), "a \u{FF0F}compact")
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

    func testPastedCommandProblem() {
        let max = SlashCommands.maxPastedCommandLength
        func problem(_ text: String) -> String? { SlashCommands.pastedCommandProblem(text, commands: { ["my-skill"] }) }
        // Not a slash command: any length.
        XCTAssertNil(problem(String(repeating: "a", count: 2000)))
        // Text that starts with a path, or a word that is no command, goes as text.
        XCTAssertNil(problem("/tmp is full " + String(repeating: "a", count: 900)))
        XCTAssertNil(problem("/usr/bin/env is a path " + String(repeating: "a", count: 900)))
        // At the limit it is typed; one more character and it collapses.
        let atLimit = "/compact " + String(repeating: "k", count: max - 9)
        XCTAssertEqual(atLimit.utf16.count, max)
        XCTAssertNil(problem(atLimit))
        XCTAssertEqual(problem(atLimit + "k")?.hasPrefix("/compact with its text is 801 characters"), true)
        XCTAssertNotNil(problem("/my-skill " + String(repeating: "k", count: max)), "the user's own commands and skills")
        // Counted in UTF-16 units, as Claude Code counts: an emoji is two.
        XCTAssertNotNil(problem("/compact " + String(repeating: "k", count: max - 10) + "😀"))
        XCTAssertNil(problem("/compact " + String(repeating: "あ", count: max - 9)))
        // Leading spaces are pasted and count; line breaks are fine below the limit.
        XCTAssertNotNil(problem("     /compact " + String(repeating: "k", count: max - 10)))
        XCTAssertNil(problem("/compact keep\nthe task"))
        XCTAssertNil(problem("/"))
    }

    /// Commands that open a screen of their own in Claude Code: the chat shows the CLI for them (#1028).
    func testOpensClaudeScreen() {
        for message in ["/model", "/resume", " /config\n", "/MCP"] {
            XCTAssertTrue(SlashCommands.opensClaudeScreen(message), message)
        }
        for message in ["/model sonnet", "/export notes.md", "/compact", "/clear", "model", "/modelx", "hi /model", "",
                        "\u{FF0F}theme"] {
            XCTAssertFalse(SlashCommands.opensClaudeScreen(message), message)
        }
        XCTAssertTrue(Set(SlashCommands.claudeBuiltIns.map(\.name)).isSuperset(of: ["model", "resume", "config", "status"]))
    }
}
