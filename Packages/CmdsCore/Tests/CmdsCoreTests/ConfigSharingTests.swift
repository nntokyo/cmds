import XCTest
@testable import CmdsCore

final class ConfigSharingTests: XCTestCase {
    private var root: String!
    private let fm = FileManager.default
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        root = (NSTemporaryDirectory() as NSString).appendingPathComponent("share-config-\(UUID().uuidString)")
        try fm.createDirectory(atPath: root, withIntermediateDirectories: true)
        root = URL(fileURLWithPath: root).resolvingSymlinksInPath().path
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(atPath: root)
    }

    private func path(_ relative: String) -> String { (root as NSString).appendingPathComponent(relative) }

    private func write(_ relative: String, _ text: String) throws {
        let full = path(relative)
        try fm.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: URL(fileURLWithPath: full))
    }

    private func read(_ relative: String) -> String? {
        (try? Data(contentsOf: URL(fileURLWithPath: path(relative)))).map { String(decoding: $0, as: UTF8.self) }
    }

    private var accounts: [(name: String, folder: String)] { [("main", path("main")), ("spare", path("spare"))] }

    private func steps(_ plan: ConfigSharing.Plan) -> [String: ConfigSharing.Step] {
        Dictionary(uniqueKeysWithValues: plan.steps.map { ("\($0.account)/\($0.item)", $0) })
    }

    func testPlanAndApplyFoldersAndImport() throws {
        try write("main/CLAUDE.md", "home rules\n")
        try write("main/agents/a.md", "A")
        try write("main/agents/x.md", "home X")
        try write("main/skills/s/SKILL.md", "skill")
        try write("spare/agents/a.md", "A")
        try write("spare/agents/b.md", "B")
        try write("spare/agents/x.md", "own X")
        try write("spare/agents/sub/c.md", "C")
        try write("spare/settings.json", "{}")
        let home = try XCTUnwrap(try ConfigSharing.home(accounts: accounts, userHome: path("nobody")))
        XCTAssertEqual(home.name, "main", "no account at ~/.claude: the first")

        let plan = ConfigSharing.plan(accounts: accounts, home: home, now: now)
        let byItem = steps(plan)
        XCTAssertEqual(plan.steps.count, 3, "commands and output-styles exist nowhere")
        XCTAssertEqual(byItem["spare/agents"]?.action, .moveAside)
        XCTAssertEqual(byItem["spare/agents"]?.copies, ["b.md", "sub"])
        XCTAssertEqual(byItem["spare/agents"]?.conflicts, ["x.md"])
        let backup = try XCTUnwrap(byItem["spare/agents"]?.backup)
        XCTAssertTrue(backup.hasPrefix("agents.before-cmds-"))
        XCTAssertEqual(byItem["spare/skills"]?.action, .link)
        XCTAssertEqual(byItem["spare/CLAUDE.md"]?.action, .addImportFile)
        XCTAssertNil(read("spare/CLAUDE.md"), "planning changes nothing")

        let outcome = ConfigSharing.apply(plan)
        XCTAssertNil(outcome.failure)
        let done = outcome.done
        XCTAssertEqual(done.first { $0.item == "agents" }?.copies, ["b.md", "sub"])
        XCTAssertEqual(done.first { $0.item == "agents" }?.conflicts, ["x.md"])
        // The own folder is kept under its backup name, untouched.
        XCTAssertEqual(read("spare/\(backup)/x.md"), "own X")
        XCTAssertEqual(read("spare/\(backup)/b.md"), "B")
        // The home got what it lacked, kept its own file, and the account sees the home's through the link.
        XCTAssertEqual(read("main/agents/b.md"), "B")
        XCTAssertEqual(read("main/agents/sub/c.md"), "C")
        XCTAssertEqual(read("main/agents/x.md"), "home X")
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: path("spare/agents")), path("main/agents"))
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: path("spare/skills")), path("main/skills"))
        XCTAssertEqual(read("spare/CLAUDE.md"), "@\(path("main/CLAUDE.md"))\n")
        XCTAssertEqual(read("spare/settings.json"), "{}", "settings are not touched")

        // The check agrees, and a second plan has nothing left to do.
        let findings = ConfigCheck.compare(accounts: accounts, all: true)
        XCTAssertEqual(findings.first { $0.item == "agents" }?.state, .shared)
        XCTAssertEqual(findings.first { $0.item == "CLAUDE.md" }?.state, .shared)
        let again = ConfigSharing.plan(accounts: accounts, home: home, now: now)
        XCTAssertTrue(again.steps.allSatisfy { $0.action == .none }, "\(again.steps)")
    }

    func testOwnClaudeMDIsKeptUnlessAsked() throws {
        try write("main/CLAUDE.md", "home rules\n")
        try write("spare/CLAUDE.md", "my rules\n")
        let home = (name: "main", folder: path("main"))
        let kept = ConfigSharing.plan(accounts: accounts, home: home, now: now)
        XCTAssertEqual(kept.steps.map(\.action), [.keep])
        ConfigSharing.apply(kept)
        XCTAssertEqual(read("spare/CLAUDE.md"), "my rules\n")

        let plan = ConfigSharing.plan(accounts: accounts, home: home, addImport: true, now: now)
        XCTAssertEqual(plan.steps.map(\.action), [.addImportLine])
        let backup = try XCTUnwrap(plan.steps.first?.backup)
        XCTAssertNil(ConfigSharing.apply(plan).failure)
        XCTAssertEqual(read("spare/\(backup)"), "my rules\n")
        XCTAssertEqual(read("spare/CLAUDE.md"), "@\(path("main/CLAUDE.md"))\n\nmy rules\n")
        XCTAssertEqual(ConfigCheck.compare(accounts: accounts).first { $0.item == "CLAUDE.md" }?.state, .ownLines)
        XCTAssertEqual(ConfigSharing.plan(accounts: accounts, home: home, addImport: true, now: now).steps.map(\.action), [.none])
    }

    func testHomeChoice() throws {
        try fm.createDirectory(atPath: path("main"), withIntermediateDirectories: true)
        try fm.createDirectory(atPath: path("u/.claude"), withIntermediateDirectories: true)
        let list = [("main", path("main")), ("std", path("u/.claude"))]
        XCTAssertEqual(try ConfigSharing.home(accounts: list, userHome: path("u"))?.name, "std", "the account at ~/.claude")
        XCTAssertEqual(try ConfigSharing.home(accounts: list, named: "main", userHome: path("u"))?.name, "main")
        XCTAssertThrowsError(try ConfigSharing.home(accounts: list, named: "nope"))
        XCTAssertThrowsError(try ConfigSharing.home(accounts: list + [("gone", path("gone"))], named: "gone"))
    }

    func testLeftAloneAndRecheckedOnApply() throws {
        try write("main/agents/a.md", "A")
        try write("main/commands/c.md", "C")
        try write("elsewhere/agents/z.md", "Z")
        try fm.createDirectory(atPath: path("spare"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: path("spare/agents"), withDestinationPath: path("elsewhere/agents"))
        let home = (name: "main", folder: path("main"))
        let plan = ConfigSharing.plan(accounts: accounts, home: home, now: now)
        let byItem = steps(plan)
        XCTAssertEqual(byItem["spare/agents"]?.action, .skip)
        XCTAssertEqual(byItem["spare/commands"]?.action, .link)
        // Something appeared where the link was to go: that step fails, nothing is replaced.
        try write("spare/commands/mine.md", "mine")
        let outcome = ConfigSharing.apply(plan)
        XCTAssertEqual(outcome.done.map(\.item), ["agents"], "the steps before the failure are reported")
        XCTAssertNotNil(outcome.failure)
        XCTAssertEqual(read("spare/commands/mine.md"), "mine")
        XCTAssertEqual(read("elsewhere/agents/z.md"), "Z")
    }

    func testHomeWithoutTheFolderGetsOne() throws {
        try write("main/CLAUDE.md", "home\n")
        try write("spare/output-styles/terse.md", "T")
        let home = (name: "main", folder: path("main"))
        let plan = ConfigSharing.plan(accounts: accounts, home: home, now: now)
        XCTAssertEqual(steps(plan)["spare/output-styles"]?.action, .moveAside)
        XCTAssertNil(ConfigSharing.apply(plan).failure)
        XCTAssertEqual(read("main/output-styles/terse.md"), "T")
        XCTAssertEqual(read("spare/output-styles/terse.md"), "T", "through the link")
    }

    func testHomeLinkedIntoAnAccountIsLeftAlone() throws {
        // Dotfiles style: the home's agents is a link to the other account's folder. Linking back would loop.
        try write("spare/agents/a.md", "A")
        try fm.createDirectory(atPath: path("main"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: path("main/agents"), withDestinationPath: path("spare/agents"))
        let plan = ConfigSharing.plan(accounts: accounts, home: (name: "main", folder: path("main")), now: now)
        XCTAssertEqual(plan.steps.map(\.action), [.skip])
        XCTAssertNil(ConfigSharing.apply(plan).failure)
        XCTAssertEqual(read("main/agents/a.md"), "A")
    }

    func testAccountsOnOneFolderArePlannedOnce() throws {
        try write("main/agents/a.md", "A")
        try write("spare/agents/b.md", "B")
        let list = accounts + [("again", path("spare")), ("home-again", path("main"))]
        let plan = ConfigSharing.plan(accounts: list, home: (name: "main", folder: path("main")), now: now)
        XCTAssertEqual(plan.steps.map(\.account), ["spare"])
        XCTAssertNil(ConfigSharing.apply(plan).failure)
    }

    func testLinksAreCopiedPointingWhereTheyPointed() throws {
        try write("main/agents/a.md", "A")
        try write("main/secret.txt", "HOME")
        try write("spare/secret.txt", "SPARE")
        try write("spare/agents/x.md", "X")
        try fm.createSymbolicLink(atPath: path("spare/agents/l.md"), withDestinationPath: "../secret.txt")
        // A link inside the home leads out of it: nothing is written through it.
        try write("outside/notes/keep.md", "K")
        try fm.createSymbolicLink(atPath: path("main/agents/notes"), withDestinationPath: path("outside/notes"))
        try write("spare/agents/notes/new.md", "N")
        let plan = ConfigSharing.plan(accounts: accounts, home: (name: "main", folder: path("main")), now: now)
        XCTAssertEqual(plan.steps.first?.conflicts, ["notes"])
        XCTAssertNil(ConfigSharing.apply(plan).failure)
        XCTAssertEqual(read("main/agents/l.md"), "SPARE", "the link points at what it pointed at")
        XCTAssertNil(read("outside/notes/new.md"))
    }

    func testImportLineIsWrittenInPlaceOnlyOverWhatWasRead() throws {
        try write("main/CLAUDE.md", "home\n")
        try write("spare/CLAUDE.md", "mine\n")
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path("spare/CLAUDE.md"))
        let home = (name: "main", folder: path("main"))
        let plan = ConfigSharing.plan(accounts: accounts, home: home, addImport: true, now: now)
        XCTAssertNil(ConfigSharing.apply(plan).failure)
        XCTAssertEqual((try fm.attributesOfItem(atPath: path("spare/CLAUDE.md"))[.posixPermissions] as? Int), 0o600)

        let changed = ConfigSharing.Plan(home: "main", homeFolder: path("main"), steps: [
            ConfigSharing.Step(account: "spare", item: "CLAUDE.md", path: path("spare/CLAUDE.md"), action: .addImportLine, backup: "b2"),
        ])
        try write("spare/CLAUDE.md", "edited\n")
        XCTAssertNil(ConfigSharing.apply(changed).failure)
        XCTAssertEqual(read("spare/b2"), "edited\n", "the copy is of what the file held when the step ran")
        XCTAssertEqual(read("spare/CLAUDE.md"), "@\(path("main/CLAUDE.md"))\n\nedited\n")
    }
}
