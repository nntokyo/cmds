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
        XCTAssertFalse(SessionCarryOn.isOffered(from: account, shell: "/bin/zsh", now: now))
        XCTAssertFalse(SessionCarryOn.isOffered(from: nil, shell: "/bin/zsh", now: now))
        account.limit = .init(kind: .usageLimit, resetsAt: now + 60, detectedAt: now)
        XCTAssertTrue(SessionCarryOn.isOffered(from: account, shell: "/bin/zsh", now: now))
        XCTAssertFalse(SessionCarryOn.isOffered(from: account, shell: "/bin/zsh", now: now + 61))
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

    private func command(_ text: String, in folder: String = "it's work", configDir: String = "/h/.claude-b", shell: String = "/bin/zsh") throws -> String {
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
        try Data("export PATH=\"$HOME/bin:/usr/bin:/bin\"\n".utf8).write(to: root.appendingPathComponent(".zshrc"))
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

    /// The command in a terminal, where keys make signals and the shell has jobs. The start-up file gives `fg` and `jobs` another meaning.
    private final class Terminal {
        let process = Process()
        private let keys = Pipe(), out = Pipe(), lock = NSLock()
        private var said = ""

        init(_ command: String, home: URL, claude: String) throws {
            let path = home.appendingPathComponent("bin/claude")
            try Data("#!/bin/sh\n\(claude)\n".utf8).write(to: path)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path.path)
            try Data("fg() { :; }\njobs() { echo x; }\nexport PATH=\"$HOME/bin:/usr/bin:/bin\"\n".utf8).write(to: home.appendingPathComponent(".zshrc"))
            process.executableURL = URL(fileURLWithPath: "/usr/bin/script")
            process.arguments = ["-q", "/dev/null", "/bin/bash", "--noprofile", "--norc", "-c", "exec -l \(command)"]
            process.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin", "TERM": "xterm"]
            (process.standardInput, process.standardOutput, process.standardError) = (keys, out, FileHandle.nullDevice)
            out.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                guard !data.isEmpty, let self else { return handle.readabilityHandler = nil }
                // A terminal ends lines with CR LF, which Swift takes for one character.
                self.lock.withLock { self.said += String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\r", with: "") }
            }
            try process.run()
        }

        var text: String { lock.withLock { said } }
        func type(_ text: String) { if process.isRunning { try? keys.fileHandleForWriting.write(contentsOf: Data(text.utf8)) } }
        func shows(_ text: String) -> Bool {
            let end = Date() + 10
            while !self.text.contains(text) { if Date() > end { return false }; usleep(50_000) }
            return true
        }
        func close() { process.terminate(); process.waitUntilExit() }
    }

    /// Three times: once alone would not show a loop that ends after the first (bash 3.2).
    func testCtrlZThreeTimesComesBackEachTime() throws {
        let terminal = try Terminal(command("the text"), home: root, claude: "n=0; trap 'n=$((n+1)); echo back$n' CONT; echo ready\nwhile [ $n -lt 3 ]; do sleep 0.1; done")
        defer { terminal.close() }
        XCTAssertTrue(terminal.shows("ready"), terminal.text)
        for count in 1...3 {
            terminal.type("\u{1A}")
            XCTAssertTrue(terminal.shows("\nback\(count)"), "\(count): \(terminal.text)")
            usleep(200_000)
        }
        terminal.type("echo st$((40+2))\n")
        XCTAssertTrue(terminal.shows("\nst42"), "a shell stays: \(terminal.text)")
    }

    /// The first two Claude Code takes, the third ends it.
    func testCtrlCThreeTimesLeavesAShell() throws {
        let terminal = try Terminal(command("the text"), home: root, claude: "n=0; trap 'n=$((n+1)); echo int$n' INT; echo ready\nwhile [ $n -lt 3 ]; do sleep 0.1; done\ntrap - INT; kill -INT $$")
        defer { terminal.close() }
        XCTAssertTrue(terminal.shows("ready"), terminal.text)
        for count in 1...3 {
            terminal.type("\u{3}")
            XCTAssertTrue(terminal.shows("int\(count)"), "\(count): \(terminal.text)")
            usleep(200_000)
        }
        usleep(500_000)
        terminal.type("echo st$((40+2))\n")
        XCTAssertTrue(terminal.shows("\nst42"), "a shell stays: \(terminal.text)")
    }

    /// Closed while it runs, and after one and two Ctrl-Z.
    func testThreeClosedPanesLeaveNothingRunning() throws {
        for stops in 0...2 {
            let terminal = try Terminal(command("the text"), home: root, claude: "n=0; trap 'n=$((n+1)); echo back$n' CONT; echo pid=$$.\nwhile :; do sleep 0.1; done")
            XCTAssertTrue(terminal.shows(".\n"), terminal.text)
            let pid = try XCTUnwrap(terminal.text.components(separatedBy: "pid=").last?.components(separatedBy: ".").first.flatMap { Int32($0) })
            for count in 0..<stops {
                terminal.type("\u{1A}")
                XCTAssertTrue(terminal.shows("\nback\(count + 1)"), terminal.text)
                usleep(200_000)
            }
            XCTAssertEqual(kill(pid, 0), 0)
            terminal.close()
            let end = Date() + 5
            while kill(pid, 0) == 0, Date() < end { usleep(50_000) }
            XCTAssertNotEqual(kill(pid, 0), 0, "left after \(stops) stops")
        }
    }

    /// zsh alone; with another shell there is no button, and no command.
    func testTheShell() {
        var limited = ClaudeAccount(name: "a", configDir: "/h/.claude-a")
        limited.limit = .init(kind: .usageLimit, resetsAt: now + 60, detectedAt: now)
        for shell in ["/bin/zsh", "/opt/homebrew/bin/zsh"] {
            XCTAssertEqual(SessionCarryOn.startShell(shell), shell)
            XCTAssertTrue(SessionCarryOn.isOffered(from: limited, shell: shell, now: now))
        }
        for other in [nil, "", "/bin/bash", "/opt/homebrew/bin/bash", "/bin/tcsh", "/opt/homebrew/bin/fish", "zsh", "/bin/zsh -x", "/x y/zsh", "/bin/zsh;id"] {
            XCTAssertNil(SessionCarryOn.startShell(other), other ?? "nil")
            XCTAssertFalse(SessionCarryOn.isOffered(from: limited, shell: other, now: now), other ?? "nil")
        }
        XCTAssertNil(SessionCarryOn.prepare(text: "x", workingFolder: "/", configDir: "/h/.claude-b", notStarted: "", in: starts, shell: "/bin/bash", home: "/h"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: starts.path), "nothing is written")
    }
}
