import XCTest
@testable import CmdsCore

/// Account folders' configuration against the first account's, read only (#858).
final class ConfigCheckTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("configcheck-\(UUID().uuidString)")
        for name in ["work", "spare", "third"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ text: String, _ path: String) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private var accounts: [(name: String, folder: String)] {
        ["work", "spare", "third"].map { ($0, root.appendingPathComponent($0).path) }
    }

    private func state(_ findings: [ConfigCheck.Finding], _ account: String, _ item: String) -> ConfigCheck.State? {
        findings.first { $0.account == account && $0.item == item }?.state
    }

    func testStates() throws {
        try write("Be brief.\n", "work/CLAUDE.md")
        try write("@\(root.appendingPathComponent("work/CLAUDE.md").path)\nAlso test.\n", "spare/CLAUDE.md")
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("third/CLAUDE.md"),
                                                   withDestinationURL: root.appendingPathComponent("work/CLAUDE.md"))
        try write("a", "work/agents/reviewer.md")
        try write("a", "spare/agents/reviewer.md")
        try write("b", "third/agents/reviewer.md")
        try write(#"{"model": "opus", "statusLine": {"command": "a"}, "env": {"X": "1"}}"#, "work/settings.json")
        try write(#"{"model": "opus", "statusLine": {"command": "b"}}"#, "spare/settings.json")
        try write("s", "spare/skills/x/SKILL.md")

        let all = ConfigCheck.compare(accounts: accounts, all: true)
        XCTAssertEqual(state(all, "spare", "CLAUDE.md"), .ownLines)
        XCTAssertEqual(state(all, "third", "CLAUDE.md"), .shared)
        XCTAssertEqual(state(all, "spare", "agents"), .same)
        XCTAssertEqual(state(all, "third", "agents"), .differs)
        let settings = try XCTUnwrap(all.first { $0.account == "spare" && $0.item == "settings.json" })
        XCTAssertEqual(settings.state, .differs)
        XCTAssertEqual(settings.keys, ["env"], "statusLine is per account by design; values never reported")
        XCTAssertEqual(state(all, "third", "settings.json"), .missing)
        XCTAssertEqual(state(all, "spare", "skills"), .extra)
        XCTAssertNil(state(all, "work", "CLAUDE.md"), "the home is not compared with itself")

        let problems = ConfigCheck.compare(accounts: accounts)
        XCTAssertNil(state(problems, "third", "CLAUDE.md"), "alike items are left out by default")
        XCTAssertEqual(state(problems, "third", "agents"), .differs)
    }

    func testImportOnlyAndElsewhereLinks() throws {
        try write("Rules.\n", "work/CLAUDE.md")
        try write("@~/nowhere/CLAUDE.md\nmore\n", "spare/CLAUDE.md")
        try write("x", "elsewhere/agents/a.md")
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("third/agents"),
                                                   withDestinationURL: root.appendingPathComponent("elsewhere/agents"))
        try write("x", "work/agents/a.md")
        let all = ConfigCheck.compare(accounts: accounts, all: true)
        XCTAssertEqual(state(all, "spare", "CLAUDE.md"), .differs, "an import of another file is not the home's")
        XCTAssertEqual(state(all, "third", "agents"), .differs, "a link elsewhere is not followed for content")
    }

    func testLimitsAndMissingHome() throws {
        let big = String(repeating: "x", count: ConfigCheck.maxFileBytes + 1)
        try write(big, "work/CLAUDE.md")
        try write("y", "spare/CLAUDE.md")
        XCTAssertEqual(state(ConfigCheck.compare(accounts: accounts), "spare", "CLAUDE.md"), .tooLarge)
        // The first folder missing: the next existing one is the home.
        let shifted = [("gone", root.appendingPathComponent("gone").path)] + accounts
        XCTAssertNil(ConfigCheck.compare(accounts: shifted).first { $0.account == "work" })
    }

    /// Review of #858: an import-only CLAUDE.md is the same instructions; a home item that is a link is compared with
    /// what it points to; Finder's .DS_Store does not make a folder differ.
    func testImportOnlyHomeLinkAndFinderFiles() throws {
        try write("Be brief.\n", "work/CLAUDE.md")
        try write("@\(root.appendingPathComponent("work/CLAUDE.md").path)\n", "spare/CLAUDE.md")
        try write("Other rules.\n", "third/CLAUDE.md")
        try write("a", "work/skills/s/SKILL.md")
        try write("a", "spare/skills/s/SKILL.md")
        try write("junk", "spare/skills/.DS_Store")
        var findings = ConfigCheck.compare(accounts: accounts, all: true)
        XCTAssertEqual(state(findings, "spare", "CLAUDE.md"), .shared)
        XCTAssertEqual(state(findings, "third", "CLAUDE.md"), .differs)
        XCTAssertEqual(state(findings, "spare", "skills"), .same)

        // The home's agents folder kept elsewhere (dotfiles) and linked in.
        let dotfiles = root.appendingPathComponent("dotfiles/agents")
        try FileManager.default.createDirectory(at: dotfiles, withIntermediateDirectories: true)
        try Data("r".utf8).write(to: dotfiles.appendingPathComponent("rev.md"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("work/agents"), withDestinationURL: dotfiles)
        try write("r", "spare/agents/rev.md")
        try write("other", "third/agents/rev.md")
        findings = ConfigCheck.compare(accounts: accounts, all: true)
        XCTAssertEqual(state(findings, "spare", "agents"), .same)
        XCTAssertEqual(state(findings, "third", "agents"), .differs)
        // Nothing was changed.
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("third/agents/rev.md"), encoding: .utf8), "other")
    }
}
