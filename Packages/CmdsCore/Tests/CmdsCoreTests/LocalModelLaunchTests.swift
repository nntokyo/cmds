@testable import CmdsCore
import XCTest

final class LocalModelLaunchTests: XCTestCase {
    func testCommandAlwaysNamesTheServer() throws {
        let launch = LocalModelLaunch(agent: .claude, model: "qwen3:8b", endpoint: .default)
        XCTAssertEqual(try launch.command(), "env 'OLLAMA_HOST=http://127.0.0.1:11434' ollama launch claude --model qwen3:8b")
        XCTAssertEqual(try launch.command(executable: "/tmp/fake-bin/ollama"),
                       "env 'OLLAMA_HOST=http://127.0.0.1:11434' /tmp/fake-bin/ollama launch claude --model qwen3:8b")
        // A stand-in path that is not plain is refused, never replaced by the real ollama.
        for path in ["/tmp/a b/ollama", "ollama", "", "/tmp/$(id)", "/tmp/x;y"] {
            XCTAssertThrowsError(try launch.command(executable: path), path) {
                XCTAssertEqual($0 as? LocalModelLaunch.LaunchError, .unsafeExecutable(path))
            }
        }
    }

    func testCommandNamesAnotherServer() throws {
        let endpoint = try XCTUnwrap(OllamaEndpoint.parse("192.168.1.20"))
        let launch = LocalModelLaunch(agent: .codex, model: "library/gpt-oss:20b", endpoint: endpoint)
        XCTAssertEqual(try launch.command(),
                       "env 'OLLAMA_HOST=http://192.168.1.20:11434' ollama launch codex --model library/gpt-oss:20b")
        let local = try XCTUnwrap(OllamaEndpoint.parse("localhost:11500"))
        XCTAssertEqual(try LocalModelLaunch(agent: .qwen, model: "m", endpoint: local).command(),
                       "env 'OLLAMA_HOST=http://localhost:11500' ollama launch qwen --model m")
        // Quoted: zsh would take the brackets of an IPv6 address as a pattern ("no matches found").
        let v6 = try XCTUnwrap(OllamaEndpoint.parse("[::1]:11434"))
        XCTAssertEqual(try LocalModelLaunch(agent: .opencode, model: "m", endpoint: v6).command(),
                       "env 'OLLAMA_HOST=http://[::1]:11434' ollama launch opencode --model m")
    }

    func testUnsafeNamesAndCloudAreRefused() throws {
        for name in ["", "-rf", "m; rm -rf ~", "m$(id)", "m`id`", "m name", "m'x", "m\"x", "m\nx", "m|x", "m&x", "m>x",
                     "ｍ", String(repeating: "a", count: 201)] {
            XCTAssertFalse(LocalModelLaunch.isSafeModelName(name), name)
            XCTAssertThrowsError(try LocalModelLaunch(agent: .claude, model: name, endpoint: .default).command(), name)
        }
        for name in ["qwen3:8b", "hf.co/user/model:Q4_K_M", "llama3.2", "a+b-c_d"] {
            XCTAssertTrue(LocalModelLaunch.isSafeModelName(name), name)
        }
        let cloud = try XCTUnwrap(OllamaEndpoint.parse("ollama.com"))
        XCTAssertThrowsError(try LocalModelLaunch(agent: .claude, model: "m", endpoint: cloud).command()) {
            XCTAssertEqual($0 as? LocalModelLaunch.LaunchError, .cloudServer)
        }
        XCTAssertFalse(LocalModelLaunch.isSafeAddress("http://a b"))
        XCTAssertFalse(LocalModelLaunch.isSafeAddress("ftp://a"))
        XCTAssertFalse(LocalModelLaunch.isSafeAddress("http://a/$(id)"))
    }

    func testInstalledAgentsAndSearchFolders() {
        let folders = LocalModelLaunch.searchFolders(home: "/Users/u", path: "/usr/local/bin:relative:/custom/bin")
        XCTAssertEqual(folders.filter { $0 == "/usr/local/bin" }.count, 1)
        XCTAssertTrue(folders.contains("/custom/bin"))
        XCTAssertFalse(folders.contains("relative"))
        XCTAssertTrue(folders.contains("/Users/u/.claude/local"))
        XCTAssertEqual(CLISearchPath.folders(home: "/Users/u", user: "u", path: nil).filter { $0 == "/etc/profiles/per-user/u/bin" }.count, 1)
        let present: Set<String> = ["/Users/u/.local/bin/claude", "/custom/bin/qwen", "/opt/homebrew/bin/ollama"]
        let agents = LocalModelLaunch.installedAgents(in: folders) { present.contains($0) }
        XCTAssertEqual(agents, [.claude, .qwen])
        XCTAssertEqual(LocalModelLaunch.find("ollama", in: folders) { present.contains($0) }, "/opt/homebrew/bin/ollama")
        XCTAssertNil(LocalModelLaunch.find("codex", in: folders) { present.contains($0) })
    }

    func testLocalModelsLeaveOutCloudOnes() {
        let models = [OllamaModel(name: "qwen3:8b", size: 1), OllamaModel(name: "gpt-oss:120b-cloud", size: 1),
                      OllamaModel(name: "remote:1b", size: 1, remoteHost: "https://ollama.com:443"),
                      OllamaModel(name: "bad name", size: 1), OllamaModel(name: "a:1b", size: 1)]
        XCTAssertEqual(LocalModelLaunch.localModels(models), ["a:1b", "qwen3:8b"])
    }

    func testReportsLoseCostAndLimits() {
        let usage = AgentUsage(agent: .claude, model: nil, costUSD: 1.25,
                               limits: [UsageLimit(id: UsageLimit.fiveHour, usedPercent: 40)], plan: "max")
        let scrubbed = LocalModelLaunch.scrubbed(usage, model: "qwen3:8b")
        XCTAssertNil(scrubbed.costUSD)
        XCTAssertTrue(scrubbed.limits.isEmpty)
        XCTAssertNil(scrubbed.plan)
        XCTAssertEqual(scrubbed.model, "qwen3:8b")
        XCTAssertEqual(LocalModelLaunch.scrubbed(AgentUsage(agent: .claude, model: "named"), model: "x").model, "named")
    }

    func testLaunchEnded() {
        let since = Date(timeIntervalSince1970: 1000)
        XCTAssertTrue(LocalModelLaunch.launchEnded(since: since, commandFinishedAt: since.addingTimeInterval(600), duration: 590))
        XCTAssertTrue(LocalModelLaunch.launchEnded(since: since, commandFinishedAt: since.addingTimeInterval(1), duration: 1.5))
        XCTAssertFalse(LocalModelLaunch.launchEnded(since: since, commandFinishedAt: since.addingTimeInterval(5), duration: 10))
    }

    func testNameOfTypedLine() throws {
        let launch = LocalModelLaunch(agent: .claude, model: "qwen3:8b", endpoint: .default)
        XCTAssertEqual(LocalModelLaunch.name(ofTypedLine: try launch.command()), "Claude Code · qwen3:8b")
        let codex = LocalModelLaunch(agent: .codex, model: "gpt-oss:20b", endpoint: .default)
        XCTAssertEqual(LocalModelLaunch.name(ofTypedLine: try codex.command(executable: "/tmp/fake/ollama")),
                       "Codex · gpt-oss:20b")
        XCTAssertNil(LocalModelLaunch.name(ofTypedLine: "✳ Fix login"))
        XCTAssertNil(LocalModelLaunch.name(ofTypedLine: "ollama launch claude --model qwen3:8b"))
        XCTAssertNil(LocalModelLaunch.name(ofTypedLine: "env 'OLLAMA_HOST=http://h:1' ollama launch vim --model m"))
        XCTAssertNil(LocalModelLaunch.name(ofTypedLine: "env 'OLLAMA_HOST=http://h:1' ollama launch claude --model m extra"))
        XCTAssertNil(LocalModelLaunch.name(ofTypedLine: ""))
        XCTAssertNil(LocalModelLaunch.name(ofTypedLine: "env 'OLLAMA_HOST=x' echo launch claude --model m"))
        XCTAssertNil(LocalModelLaunch.name(ofTypedLine: "env 'OLLAMA_HOST=x' FOO=1 ollama launch claude --model m"))
        let v6 = LocalModelLaunch(agent: .qwen, model: "m", endpoint: try XCTUnwrap(OllamaEndpoint.parse("[::1]:11434")))
        XCTAssertEqual(LocalModelLaunch.name(ofTypedLine: try v6.command()), "Qwen Code · m")
    }
}
