import XCTest
@testable import CmdsCore

/// One test for each row of the table in docs/internals/account-switch-detail.md, "A new session in a pane of its own".
final class SessionCarryOnTests: XCTestCase {
    private var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("carry on's \(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("it's work"), withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private let now = Date(timeIntervalSince1970: 1_000_000)
    private func moment(_ change: (inout SessionCarryOn.Moment) -> Void = { _ in }) -> SessionCarryOn.Refusal? {
        var moment = SessionCarryOn.Moment(text: "go on", hasPane: true, account: ClaudeAccount(name: "b", configDir: "/h/.claude-b"), hasConfigDir: true, hasFolder: true)
        change(&moment)
        return SessionCarryOn.refusal(moment, now: now)
    }

    func testStartIsRefusedWithAReason() {
        XCTAssertNil(moment())
        XCTAssertEqual(moment { $0.text = " \n" }, .emptyText)
        XCTAssertEqual(moment { $0.text = String(repeating: "あ", count: ScheduleLimits.maxPromptBytes) }, .tooLong)
        XCTAssertEqual(moment { $0.hasPane = false }, .paneGone)
        XCTAssertEqual(moment { $0.account = nil }, .accountGone)
        XCTAssertEqual(moment { $0.account?.limit = .init(kind: .usageLimit, resetsAt: self.now + 60, detectedAt: self.now) }, .accountLimited)
        XCTAssertNil(moment { $0.account?.limit = .init(kind: .usageLimit, resetsAt: self.now - 60, detectedAt: self.now - 600) }, "over by now")
        XCTAssertEqual(moment { $0.hasConfigDir = false }, .notSignedIn)
        XCTAssertEqual(moment { $0.hasFolder = false }, .folderGone)
    }

    private func session(_ folder: String = "it's work", flags: [String]? = nil) -> AgentSession {
        AgentSession(agent: .claude, sessionID: "old", cwd: root.appendingPathComponent(folder).path, configDir: "/h/.claude-a", flags: flags)
    }

    private var starts: URL { root.appendingPathComponent("starts", isDirectory: true) }

    private func command(_ text: String, _ session: AgentSession, configDir: String = "/h/.claude-b") throws -> String {
        try XCTUnwrap(SessionCarryOn.prepare(text: text, session: session, configDir: configDir, notStarted: "It's not found.", in: starts, shell: "/bin/bash", home: "/h")).command
    }

    /// As libghostty runs a command, with a `claude` that says what it was given.
    private func run(_ command: String, hasClaude: Bool = true) throws -> String {
        let claude = root.appendingPathComponent("bin/claude")
        try? FileManager.default.removeItem(at: claude)
        if hasClaude {
            try Data("#!/bin/sh\nprintf 'dir=%s in=%s' \"$CLAUDE_CONFIG_DIR\" \"$(pwd)\"\nfor a; do printf '[%s]' \"$a\"; done\nls '\(starts.path.replacingOccurrences(of: "'", with: "'\\''"))' | wc -l\n".utf8).write(to: claude)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)
        }
        // The shell that stays would read the start-up files of whoever runs the tests: an empty home.
        let process = Process(), out = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["--noprofile", "--norc", "-c", "exec -l \(command)"]
        process.environment = ["HOME": root.path, "PATH": "\(root.path)/bin:/usr/bin:/bin", "BASH_SILENCE_DEPRECATION_WARNING": "1", "CLAUDE_CONFIG_DIR": "/wrong"]
        try Data("export PATH=\"$HOME/bin:/usr/bin:/bin\"\n".utf8).write(to: root.appendingPathComponent(".bash_profile"))
        process.standardInput = Pipe().fileHandleForReading
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    func testClaudeCodeGetsTheTextAsItsFirstPrompt() throws {
        let text = "--help \"quoted\" 'single' $HOME `id` $(id) \\n !!\n## 依頼\n続き"
        let out = try run(command(text, session(flags: ["--model", "opus"])))
        XCTAssertTrue(out.contains("dir=/h/.claude-b in="), out)
        XCTAssertTrue(out.contains("/it's work[--model][opus][--][\(text)]"), out)
        XCTAssertTrue(out.hasSuffix("0\n"), "nothing is left on the disk once it runs: \(out)")
    }

    /// The standard folder is plain `claude`, whatever the pane's environment says.
    func testTheStandardAccount() throws {
        XCTAssertTrue(try run(command("x", session(), configDir: "/h/.claude")).contains("dir= in="))
    }

    func testTheTextIsGivenOnce() throws {
        let command = try command("the text", session())
        XCTAssertTrue(try run(command).contains("[the text]"))
        XCTAssertFalse(try run(command).contains("the text"))
    }

    func testWhatIsWrittenIsForThisUserOnly() throws {
        _ = try command("x", session())
        let folder = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: starts, includingPropertiesForKeys: nil).first)
        func mode(_ path: String) throws -> Int? { try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int }
        XCTAssertEqual(try mode(folder.path), 0o700)
        for name in ["text", "start"] { XCTAssertEqual(try mode(folder.appendingPathComponent(name).path), 0o600) }
        SessionCarryOn.removeLeftovers(in: starts)
        XCTAssertFalse(FileManager.default.fileExists(atPath: starts.path))
    }

    func testWithoutClaudeCodeTheTextIsShown() throws {
        let out = try run(command("the text", session()), hasClaude: false)
        XCTAssertTrue(out.contains("It's not found.\n\nthe text\n"), out)
    }

    func testAFolderThatWentInTheLastMoment() throws {
        let out = try run(command("the text", session("gone")))
        XCTAssertTrue(out.contains("It's not found.\n\nthe text\n") && !out.contains("dir="), out)
    }

    func testNoCommandForAFolderThatCannotBeWritten() {
        XCTAssertNil(SessionCarryOn.prepare(text: "x", session: session(), configDir: "/h/it's", notStarted: "", in: starts, shell: nil, home: "/h"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: starts.path), "and nothing was written")
    }

    /// Only to a shell known to take the command.
    func testTheShell() {
        XCTAssertEqual(SessionCarryOn.loginShell("/opt/homebrew/bin/fish"), "/opt/homebrew/bin/fish")
        for other in [nil, "", "/bin/tcsh", "zsh", "/bin/zsh -x", "/x y/zsh"] { XCTAssertEqual(SessionCarryOn.loginShell(other), "/bin/zsh") }
    }
}
