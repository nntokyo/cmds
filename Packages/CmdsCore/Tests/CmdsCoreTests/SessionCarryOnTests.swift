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

    func testOfferedOnlyAtTheLimit() {
        var account = ClaudeAccount(name: "a", configDir: "/h/.claude-a")
        XCTAssertFalse(SessionCarryOn.isOffered(from: account, now: now))
        XCTAssertFalse(SessionCarryOn.isOffered(from: nil, now: now))
        account.limit = .init(kind: .usageLimit, resetsAt: now + 60, detectedAt: now)
        XCTAssertTrue(SessionCarryOn.isOffered(from: account, now: now))
        XCTAssertFalse(SessionCarryOn.isOffered(from: account, now: now + 61))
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

    private var starts: URL { root.appendingPathComponent("starts", isDirectory: true) }

    private func command(_ text: String, in folder: String = "it's work", configDir: String = "/h/.claude-b", shell: String = "/bin/bash") throws -> String {
        try XCTUnwrap(SessionCarryOn.prepare(text: text, workingFolder: root.appendingPathComponent(folder).path, configDir: configDir, notStarted: "It's not found.", in: starts, shell: shell, home: "/h")).command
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
        let out = try run(command(text))
        XCTAssertTrue(out.contains("dir=/h/.claude-b in="), out)
        XCTAssertTrue(out.contains("/it's work[--][\(text)]"), out)
        XCTAssertTrue(out.hasSuffix("0\n"), "nothing is left on the disk once it runs: \(out)")
    }

    /// The standard folder is plain `claude`, whatever the pane's environment says.
    func testTheStandardAccount() throws {
        XCTAssertTrue(try run(command("x", configDir: "/h/.claude")).contains("dir= in="))
    }

    func testTheTextIsGivenOnce() throws {
        let command = try command("the text")
        XCTAssertTrue(try run(command).contains("[the text]"))
        XCTAssertFalse(try run(command).contains("the text"))
    }

    func testWhatIsWrittenIsForThisUserOnly() throws {
        _ = try command("x")
        let folder = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: starts, includingPropertiesForKeys: nil).first)
        func mode(_ path: String) throws -> Int? { try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int }
        XCTAssertEqual(try mode(folder.path), 0o700)
        for name in ["text", "start"] { XCTAssertEqual(try mode(folder.appendingPathComponent(name).path), 0o600) }
        SessionCarryOn.removeLeftovers(in: starts)
        XCTAssertFalse(FileManager.default.fileExists(atPath: starts.path))
    }

    func testWithoutClaudeCodeTheTextIsShown() throws {
        let out = try run(command("the text"), hasClaude: false)
        XCTAssertTrue(out.contains("It's not found.\n\nthe text\n"), out)
    }

    func testAFolderThatWentInTheLastMoment() throws {
        let out = try run(command("the text", in: "gone"))
        XCTAssertTrue(out.contains("It's not found.\n\nthe text\n") && !out.contains("dir="), out)
    }

    func testNoCommandForAFolderThatCannotBeWritten() {
        XCTAssertNil(SessionCarryOn.prepare(text: "x", workingFolder: "/", configDir: "/h/it's", notStarted: "", in: starts, shell: nil, home: "/h"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: starts.path), "and nothing was written")
    }

    /// Ctrl-Z as Claude Code takes it: it stops itself. In a terminal, where the shell has jobs. Before, it stayed stopped and `fg` did not know it.
    func testAStoppedClaudeCodeComesBack() throws {
        for shell in ["/bin/zsh", "/bin/bash"] {
            let command = try command("the text", shell: shell), claude = root.appendingPathComponent("bin/claude")
            try Data("#!/bin/sh\nkill -TSTP $$\nsleep 1\necho back\n".utf8).write(to: claude)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)
            // Also with a start-up file that gives `fg` and `jobs` another meaning.
            for name in [".zshrc", ".bash_profile"] { try Data("fg() { :; }\njobs() { echo x; }\nexport PATH=\"$HOME/bin:/usr/bin:/bin\"\n".utf8).write(to: root.appendingPathComponent(name)) }
            let process = Process(), out = Pipe(), keys = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/script")
            process.arguments = ["-q", "/dev/null", "/bin/bash", "--noprofile", "--norc", "-c", "exec -l \(command)"]
            process.environment = ["HOME": root.path, "PATH": "/usr/bin:/bin", "TERM": "xterm", "BASH_SILENCE_DEPRECATION_WARNING": "1"]
            (process.standardInput, process.standardOutput, process.standardError) = (keys, out, FileHandle.nullDevice)
            try process.run()
            let limit = DispatchWorkItem { process.terminate() }
            DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: limit)
            DispatchQueue.global().asyncAfter(deadline: .now() + 6) { keys.fileHandleForWriting.write(Data("echo st$((40+2)); exit\n".utf8)) }
            // A terminal ends lines with CR LF, which Swift takes for one character.
            let said = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).replacingOccurrences(of: "\r", with: "")
            process.waitUntilExit()
            limit.cancel()
            XCTAssertTrue(said.contains("\nback"), "\(shell): \(said)")
            XCTAssertTrue(said.contains("\nst42"), "a shell stays, \(shell): \(said)")
        }
    }

    /// Only to a shell known to take the command.
    func testTheShell() {
        XCTAssertEqual(SessionCarryOn.loginShell("/opt/homebrew/bin/bash"), "/opt/homebrew/bin/bash")
        for other in [nil, "", "/bin/tcsh", "/opt/homebrew/bin/fish", "zsh", "/bin/zsh -x", "/x y/zsh"] { XCTAssertEqual(SessionCarryOn.loginShell(other), "/bin/zsh") }
    }
}
