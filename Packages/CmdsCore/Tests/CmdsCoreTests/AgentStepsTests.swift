@testable import CmdsCore
import Foundation
import XCTest

/// Steps from a Claude Code transcript (#1096): tool and a short, safe target only.
final class AgentStepsTests: XCTestCase {
    func testProgramOfShellCommandsHidesArguments() {
        XCTAssertEqual(AgentStep.program(of: "swift test --filter X"), "swift")
        XCTAssertEqual(AgentStep.program(of: "cd /a/b && TOKEN=secret /usr/bin/curl -H 'x' https://h"), "curl")
        XCTAssertEqual(AgentStep.program(of: "cd dir; git status"), "git")
        XCTAssertEqual(AgentStep.program(of: "cd /app\nswift test"), "swift")
        XCTAssertEqual(AgentStep.program(of: "sudo env A=1 make"), "make")
        XCTAssertEqual(AgentStep.program(of: "cd somewhere"), "cd")
        XCTAssertNil(AgentStep.program(of: "   "))
        // Whatever the parser takes for a program is shown only when it is a known tool.
        for leaky in [#"AUTH="Bearer sk-live-1" curl https://h"#, "VAR=1;sk_live_2", "(API_KEY=sk-3 curl h)",
                      #"pbcopy<<<"sk-4""#, "</p/secret.key cat", "sudo --prompt=s5 cmd", "#secret6\nls",
                      "./deploy-with-token-7", "\"/Applications/My App/bin/tool\" x"] {
            let program = AgentStep.program(of: leaky)
            XCTAssertTrue(program == nil || AgentStep.knownPrograms.contains(program!), "\(leaky) → \(program ?? "nil")")
        }
    }

    func testTargets() {
        XCTAssertEqual(AgentStep.target(tool: "Edit", input: ["file_path": "/x/y/main.swift"]), "main.swift")
        XCTAssertEqual(AgentStep.target(tool: "WebFetch", input: ["url": "https://example.com/a?b=secret"]), "example.com")
        XCTAssertNil(AgentStep.target(tool: "WebFetch", input: ["url": "https://user:pw@example.com/"]))
        XCTAssertNil(AgentStep.target(tool: "WebFetch", input: ["url": "https://sk_live_1:#pass@api.example.com/v1"]))
        XCTAssertEqual(AgentStep.target(tool: "Task", input: ["subagent_type": "Explore"]), "Explore")
        XCTAssertNil(AgentStep.target(tool: "Grep", input: ["pattern": "password"]), "other inputs are not shown")
    }

    func testLastToolUsesOfATranscript() {
        let lines = [
            #"{"type":"user","message":{"content":"hi"}}"#,
            #"{"type":"assistant","timestamp":"2026-12-19T03:00:00.000Z","message":{"content":[{"type":"text","text":"ok"},{"type":"tool_use","name":"Read","input":{"file_path":"/p/a.swift"}},{"type":"tool_use","name":"Bash","input":{"command":"ls -la"}}]}}"#,
            #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Edit","input":{"file_path":"/p/b.swift"}}]}}"#,
        ].map { Data($0.utf8)[...] }
        let steps = AgentStep.fromClaudeTranscript(lines)
        XCTAssertEqual(steps.map(\.summary), ["Read a.swift", "Bash ls", "Edit b.swift"])
        XCTAssertNotNil(steps[0].at)
        XCTAssertEqual(AgentStep.fromClaudeTranscript(lines, limit: 2).map(\.summary), ["Bash ls", "Edit b.swift"])
    }
}
