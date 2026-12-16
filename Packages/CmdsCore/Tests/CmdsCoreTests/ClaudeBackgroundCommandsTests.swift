import XCTest
@testable import CmdsCore

/// Background commands an account switch waits for (#858, account-switch-detail.md section 6).
final class ClaudeBackgroundCommandsTests: XCTestCase {
    private func bash(_ command: String) -> [String] {
        let quoted = command.replacingOccurrences(of: "'", with: "'\"'\"'")
        return ["/bin/zsh", "-c",
                "source /Users/u/.claude/shell-snapshots/snapshot-zsh-1-abc.sh 2>/dev/null || true && { \\builtin unalias -- 'which'; } "
                + "&& eval '\(quoted)' < /dev/null && pwd -P >| /tmp/claude-1-cwd"]
    }

    func testOnlyBashToolShellsCount() {
        XCTAssertTrue(ClaudeBackgroundCommands.isBashTool(bash("sleep 60")))
        XCTAssertTrue(ClaudeBackgroundCommands.isBashTool(["bash", "-c", "source ~/.claude/shell-snapshots/snapshot-bash-2.sh && eval 'x'"]))
        XCTAssertFalse(ClaudeBackgroundCommands.isBashTool(["/Applications/cmds.app/Contents/Resources/bin/cmds", "mcp"]), "an MCP server")
        XCTAssertFalse(ClaudeBackgroundCommands.isBashTool(["/bin/sh", "-c", "exec 3<&0; \"$@\" & watcher=$!", "sh", "/opt/homebrew/bin/git"]),
                       "an MCP wrapper shell")
        XCTAssertFalse(ClaudeBackgroundCommands.isBashTool(["caffeinate", "-i", "-t", "300"]))
        XCTAssertFalse(ClaudeBackgroundCommands.isBashTool(["sourcekit-lsp"]))
        XCTAssertFalse(ClaudeBackgroundCommands.isBashTool(["/bin/zsh", "-c"]), "no script")
        XCTAssertFalse(ClaudeBackgroundCommands.isBashTool([]))
    }

    func testBashToolShellWithoutASnapshot() {
        let script = "eval 'npm run dev' < /dev/null && pwd -P >| /tmp/claude-1a2b-cwd"
        XCTAssertTrue(ClaudeBackgroundCommands.isBashTool(["/bin/bash", "-c", script]))
        XCTAssertEqual(ClaudeBackgroundCommands.summary(["/bin/bash", "-c", script]), "npm run dev")
        XCTAssertFalse(ClaudeBackgroundCommands.isBashTool(["/bin/bash", "-c", "eval 'npm run dev'"]), "no cwd file")
        XCTAssertFalse(ClaudeBackgroundCommands.isBashTool(["/bin/bash", "-c", "x < /dev/null && pwd -P >| /tmp/f"]), "no eval")
    }

    func testAnEvalInsideTheCommandIsKept() {
        XCTAssertEqual(ClaudeBackgroundCommands.summary(bash("eval 'echo hi' && npm run dev")), "eval 'echo hi' && npm run dev")
        XCTAssertEqual(ClaudeBackgroundCommands.summary(bash("make && eval 'echo hi'")), "make && eval 'echo hi'")
    }

    func testSummaryIsTheCommandUnquotedAndCut() {
        XCTAssertEqual(ClaudeBackgroundCommands.summary(bash("npm run dev")), "npm run dev")
        XCTAssertEqual(ClaudeBackgroundCommands.summary(bash("sed -i '' 's/a/b/' f && echo 'it''s'")), "sed -i '' 's/a/b/' f && echo 'it''s'")
        XCTAssertEqual(ClaudeBackgroundCommands.summary(["bash", "-c", "source shell-snapshots/snapshot-1 && eval 'echo '\\''hi'\\'''"]), "echo 'hi'")
        let long = ClaudeBackgroundCommands.summary(bash(String(repeating: "x", count: 100)))
        XCTAssertEqual(long.count, ClaudeBackgroundCommands.summaryLimit)
        XCTAssertTrue(long.hasSuffix("…"))
        XCTAssertEqual(ClaudeBackgroundCommands.summary(bash("a\nb")), "a b", "one line")
        XCTAssertEqual(ClaudeBackgroundCommands.summary(["zsh", "-c", "source shell-snapshots/snapshot-1"]), "a shell command")
        XCTAssertEqual(ClaudeBackgroundCommands.summary(["zsh", "-c", "eval 'never closed"]), "a shell command")
    }

    func testTheNoteNamesStoppedCommands() throws {
        let note = try XCTUnwrap(ResumeNote.prompt(reason: .accountSwitch(from: "work", to: "spare"), cutOff: true, jobs: [],
                                                   stopped: ["npm run dev", "make test"]))
        XCTAssertTrue(note.contains("so they may have been stopped (`npm run dev`; `make test`): check whether they still run (processes, ports) before starting them again"), note)
        let ticked = try XCTUnwrap(ResumeNote.prompt(reason: .accountSwitch(from: "w", to: "s"), cutOff: true, jobs: [],
                                                     stopped: ["echo `date`"]))
        XCTAssertTrue(ticked.contains("(`echo 'date'`)"), ticked)
        let many = try XCTUnwrap(ResumeNote.prompt(reason: .accountSwitch(from: "w", to: "s"), cutOff: true, jobs: [],
                                                   stopped: (1...7).map { "c\($0)" }))
        XCTAssertTrue(many.contains("`c5`; …)"), many)
        let restart = ResumeNote.prompt(reason: .restart, cutOff: true, jobs: [], stopped: ["x"])
        XCTAssertFalse(restart?.contains("background") == true, "only a switch stops them")
        let none = try XCTUnwrap(ResumeNote.prompt(reason: .accountSwitch(from: "w", to: "s"), cutOff: true, jobs: []))
        XCTAssertFalse(none.contains("background"))
    }
}
