import XCTest
@testable import CmdsCore

/// The options a resume command repeats (#919).
final class AgentLaunchFlagsTests: XCTestCase {
    private typealias F = AgentLaunchFlags

    func testClaudeKeepsListedOptionsOnly() {
        let argv = ["claude", "--dangerously-skip-permissions", "--model", "opus", "--resume", "abc", "--add-dir", "/tmp/x y",
                    "--mcp-config", "/etc/m.json", "fix the bug", "-p", "--permission-mode=plan"]
        XCTAssertEqual(F.kept(agent: .claude, arguments: argv),
                       ["--dangerously-skip-permissions", "--model", "opus", "--add-dir", "'/tmp/x y'", "--permission-mode", "plan"])
        // The npm package run by node.
        XCTAssertEqual(F.kept(agent: .claude, arguments: ["node", "/usr/lib/node_modules/@anthropic-ai/claude-code/cli.js", "--verbose"]),
                       ["--verbose"])
        // Nothing to keep.
        XCTAssertEqual(F.kept(agent: .claude, arguments: ["claude"]), [])
        XCTAssertEqual(F.kept(agent: .antigravity, arguments: ["agy", "--model", "x"]), [])
    }

    func testValuesThatAreNotSafeToTypeAreDropped() {
        let argv = ["claude", "--model", "opus;rm -rf ~", "--model", "$(id)", "--add-dir", "relative", "--add-dir", "/a'b",
                    "--agent", "-x", "--permission-mode"]
        XCTAssertEqual(F.kept(agent: .claude, arguments: argv), [])
        // Brackets (`opus[1m]`) are quoted: a glob in zsh.
        XCTAssertEqual(F.kept(agent: .claude, arguments: ["claude", "--model", "opus[1m]"]), ["--model", "'opus[1m]'"])
        // Too many words: none rather than a part.
        let many = ["claude"] + Array(repeating: ["--model", "opus"], count: 9).flatMap { $0 }
        XCTAssertEqual(F.kept(agent: .claude, arguments: many), [])
    }

    func testCodexKeepsSessionOptionsAndSkipsTheSubcommand() {
        let argv = ["node", "/opt/homebrew/lib/node_modules/@openai/codex/bin/codex.js", "resume", "019a", "--yolo", "--full-auto", "--oss", "-m", "gpt-5.5",
                    "-c", "model_reasoning_effort=high", "-c", "notify=[\"x\"]", "--sandbox=workspace-write"]
        XCTAssertEqual(F.kept(agent: .codex, arguments: argv),
                       ["--yolo", "-m", "gpt-5.5", "-c", "model_reasoning_effort=high", "--sandbox", "workspace-write"])
    }

    func testSavedFlagsAreCheckedAgain() {
        let kept = ["--dangerously-skip-permissions", "--model", "'opus[1m]'", "--add-dir", "'/tmp/x y'"]
        XCTAssertEqual(F.validated(agent: .claude, saved: kept), kept)
        XCTAssertNil(F.validated(agent: .claude, saved: ["--model", "opus; id"]))
        XCTAssertNil(F.validated(agent: .claude, saved: ["--add-dir", "/tmp/x"])) // a folder is saved quoted
        XCTAssertNil(F.validated(agent: .claude, saved: ["fix", "it"]))
        XCTAssertNil(F.validated(agent: .claude, saved: []))
        XCTAssertNil(F.validated(agent: .claude, saved: nil))
    }

    func testResumeCommandsRepeatTheOptions() throws {
        let home = "/Users/u"
        let claude = AgentSession(agent: .claude, sessionID: "abc", cwd: "/w", flags: ["--dangerously-skip-permissions", "--model", "opus"])
        XCTAssertEqual(AgentResume.command(for: claude, home: home),
                       "cd '/w' && claude --dangerously-skip-permissions --model opus --resume abc")
        let codex = AgentSession(agent: .codex, sessionID: "019a", flags: ["--yolo"])
        XCTAssertEqual(AgentResume.command(for: codex, home: home), "codex resume --yolo 019a")
        // Without options: as before.
        XCTAssertEqual(AgentResume.command(for: AgentSession(agent: .codex, sessionID: "019a"), home: home), "codex resume 019a")
        // Unsafe saved options are dropped when made, and when read back from session.json.
        XCTAssertNil(AgentSession(agent: .claude, sessionID: "abc", flags: ["--model", "x;y"]).flags)
        let json = #"{"agent":"claude","sessionID":"abc","lastSeen":1800000000,"flags":["--model","$(id)"]}"#
        let decoded = try JSONDecoder().decode(AgentSession.self, from: Data(json.utf8))
        XCTAssertNil(decoded.flags)
        // Round trip.
        let again = try JSONDecoder().decode(AgentSession.self, from: JSONEncoder().encode(claude))
        XCTAssertEqual(again.flags, claude.flags)
    }
}
