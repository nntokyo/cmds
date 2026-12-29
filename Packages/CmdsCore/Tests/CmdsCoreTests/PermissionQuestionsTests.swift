import XCTest
@testable import CmdsCore

/// What stops agents most (#1363).
final class PermissionQuestionsTests: XCTestCase {
    private func rule(_ command: String) -> String? { PermissionQuestion(at: Date(), tool: "Bash", command: command).rule }

    func testARuleIsTheExactCommand() {
        for command in ["git status", "git diff --stat", "npm run test", "swift test --filter SomeTests", "ls -la Sources", "git log --oneline -5", "git diff --cached -- Sources"] {
            XCTAssertEqual(rule(command), "Bash(\(command))")
        }
    }

    /// An agent can edit what a test runs, and git starts what a folder's settings name: the person is told.
    func testWhatARuleStarts() throws {
        for (command, starts) in [("ls -la Sources", nil), ("pwd", nil), ("git status", .gitPrograms), ("git diff --stat", .gitPrograms), ("git log -p", .gitPrograms),
                                  ("npm run test", .projectFiles), ("swift test --filter SomeTests", .projectFiles), ("make test", .projectFiles)] as [(String, PermissionQuestion.Starts?)] {
            XCTAssertEqual(PermissionQuestion.starts(rule: try XCTUnwrap(rule(command))), starts, command)
        }
    }

    func testNoRuleForWhatDeletesSendsPublishesOrHidesMore() {
        for command in ["rm -rf build", "git push", "git push origin main", "git commit -m x", "npm publish", "npm run deploy", "gh pr create", "curl https://site.test", "ssh host ls",
                        "sudo ls", "bash -c ls", "python3 x.py", "node x.js", "env ls", "find . -delete", "xargs rm",
                        "git status; rm x", "git status && rm x", "git status | sh", "git status > x", "git log $(rm x)", "git log `rm x`", "ls\nrm x", "git status & rm x",
                        "git diff *", "git status:*", "git diff --output=x", "git diff --output x", "git diff -ox", "git diff --ext-diff", "git log '--output=x'", "go test -exec rm", "npm run test:deploy",
                        "make test deploy", "make test clean", "make test install -f /tmp/x.mk", "yarn build deploy", "npm run build --prefix /tmp/x", "npm run test --script-shell /tmp/x",
                        "npm test --token made-up", "pytest --password made-up", "go build --toolexec /tmp/x", "go vet -vettool /tmp/x", "swift test --filter -x", "swift build --package-path /tmp/x",
                        "git diff --outpu=x", "git diff --outpu x", "git diff --ext-d", "git show --textc", "git log --config x", "ls --color",
                        "PATH=/tmp ls", "./ls", "/tmp/git status", "git -C /tmp status", "git  status", " git status", "", "git status " + String(repeating: "x", count: 300)] {
            XCTAssertNil(rule(command), command)
        }
        for tool in ["Edit", "Write", "WebFetch", "mcp__mail__send", "*", "Bash(git push:*)"] {
            XCTAssertNil(PermissionQuestion(at: Date(), tool: tool, command: "git status").rule, tool)
        }
    }

    func testOnlyTheProgramIsKept() throws {
        let question = PermissionQuestion(at: Date(timeIntervalSince1970: 0), tool: "Bash", command: "curl -H Authorization:made-up-token https://site.test/person")
        XCTAssertEqual(question.about, "curl")
        let kept = String(decoding: try JSONEncoder().encode(question), as: UTF8.self)
        for word in ["made-up-token", "site.test", "person"] { XCTAssertFalse(kept.contains(word)) }
        XCTAssertEqual(PermissionQuestion(at: Date(), tool: "Bash", command: "git push origin secret-branch").about, "git push")
        XCTAssertEqual(PermissionQuestion(at: Date(), tool: "Bash", command: "/usr/bin/rm -rf x").about, "rm")
        XCTAssertNil(PermissionQuestion(at: Date(), tool: "Bash", command: "TOKEN=made-up curl x").about)
    }

    func testTheCallATranscriptWaitsWith() {
        let call = { (id: String, name: String, command: String) in
            Data(#"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"\#(id)","name":"\#(name)","input":{"command":"\#(command)"}}]}}"#.utf8)
        }
        let result = { (id: String) in Data(#"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"\#(id)","content":"x"}]}}"#.utf8) }
        XCTAssertEqual(PermissionQuestion.waiting(in: [call("a", "Bash", "ls"), result("a"), call("b", "Bash", "git status")], at: Date())?.rule, "Bash(git status)")
        XCTAssertNil(PermissionQuestion.waiting(in: [call("a", "Bash", "ls"), result("a")], at: Date()))
        // Two at once: the first is answered.
        XCTAssertEqual(PermissionQuestion.waiting(in: [call("a", "Bash", "ls"), call("b", "Edit", "x"), result("a")], at: Date())?.tool, "Edit")
        // Two that wait: which one is asked about is not known, so no rule.
        let two = PermissionQuestion.waiting(in: [call("a", "Bash", "npm test"), call("b", "Bash", "rm -rf build")], at: Date())
        XCTAssertEqual(two?.tool, "Bash")
        XCTAssertNil(two?.rule)
        // A call given up before the person's next words does not count.
        let words = Data(#"{"type":"user","message":{"content":"go on"}}"#.utf8)
        XCTAssertEqual(PermissionQuestion.waiting(in: [call("a", "Bash", "rm x"), words, call("b", "Bash", "npm test")], at: Date())?.rule, "Bash(npm test)")
        // Words beside a result do not end the turn.
        let both = Data(#"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"a","content":"x"},{"type":"text","text":"y"}]}}"#.utf8)
        let push = PermissionQuestion.waiting(in: [call("a", "Bash", "ls"), call("b", "Bash", "git push"), both], at: Date())
        XCTAssertEqual(push?.about, "git push")
        XCTAssertNil(push?.rule)
        XCTAssertNil(PermissionQuestion.waiting(in: [call("a", "Bash", "ls"), call("b", "Bash", "git push"), both, call("c", "Bash", "npm test")], at: Date())?.rule)
        XCTAssertNil(PermissionQuestion.waiting(in: [Data("cut off".utf8), Data(#"{"message":{"content":"text"}}"#.utf8)], at: Date()))
    }

    /// The list is a file: a rule another program wrote into it is not offered.
    func testARuleFromTheFileIsLookedAtAgain() throws {
        var question = PermissionQuestion(at: Date(timeIntervalSince1970: 0), tool: "Bash", command: "git status")
        for (rule, offered) in [("Bash(git status)", true), ("Bash(*)", false), ("Bash(git push)", false), ("Bash", false), ("Read(**)", false)] {
            question.rule = rule
            var log = PermissionQuestionLog()
            log.add(question)
            XCTAssertEqual(log.rows().map(\.rule), [offered ? rule : nil], rule)
        }
    }

    func testTheAccountOfAQuestion() {
        XCTAssertEqual(PermissionQuestion.settingsFolder(transcript: "/Users/me/.claude-work/projects/-Users-me-x/a.jsonl"), "/Users/me/.claude-work")
        XCTAssertNil(PermissionQuestion.settingsFolder(transcript: "/tmp/a.jsonl"))
    }

    func testTheMostFrequentFirstForSevenDays() {
        var log = PermissionQuestionLog()
        let now = Date(timeIntervalSince1970: 10_000_000)
        log.add(PermissionQuestion(at: now.addingTimeInterval(-8 * 86_400), tool: "Bash", command: "git push"))
        for offset in [3.0, 2] { log.add(PermissionQuestion(at: now.addingTimeInterval(-offset), tool: "Bash", command: "git push origin x\(offset)")) }
        log.add(PermissionQuestion(at: now, tool: "Edit"))
        XCTAssertEqual(log.rows().map(\.count), [2, 1])
        XCTAssertEqual(log.rows().first?.about, "git push")
        for index in 0..<3_000 { log.add(PermissionQuestion(at: now.addingTimeInterval(Double(index) / 1_000), tool: "Edit")) }
        XCTAssertLessThanOrEqual(log.questions.count, PermissionQuestionLog.most)
    }

    func testARuleIsAddedOnceAndTheFileBeforeIsKept() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cmds-pq-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("settings.json"), before = Data(#"{"model":"opus","permissions":{"allow":["Bash(ls)"],"deny":["Read(~/.ssh/**)"]}}"#.utf8)
        try before.write(to: file)
        XCTAssertTrue(try SettingsKeyCopy.allow(rule: "Bash(git status)", in: folder.path))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]), permissions = try XCTUnwrap(object["permissions"] as? [String: Any])
        XCTAssertEqual(permissions["allow"] as? [String], ["Bash(ls)", "Bash(git status)"])
        XCTAssertEqual(permissions["deny"] as? [String], ["Read(~/.ssh/**)"])
        XCTAssertEqual(object["model"] as? String, "opus")
        XCTAssertFalse(try SettingsKeyCopy.allow(rule: "Bash(git status)", in: folder.path))
        let kept = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("settings.json.before-cmds") }
        XCTAssertEqual(kept.count, 1)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(XCTUnwrap(kept.first))), before)
        // Two lists of the same name: Claude Code obeys the last, and writing the file again would lose it.
        let twice = Data(#"{"permissions":{"deny":["Read(a)"],"deny":["Read(secret)"],"allow":[]}}"#.utf8)
        try twice.write(to: file)
        XCTAssertThrowsError(try SettingsKeyCopy.allow(rule: "Bash(ls)", in: folder.path))
        XCTAssertEqual(try Data(contentsOf: file), twice)
        // Not a list: left as it is.
        let odd = Data(#"{"permissions":{"allow":"all"}}"#.utf8)
        try odd.write(to: file)
        XCTAssertThrowsError(try SettingsKeyCopy.allow(rule: "Bash(ls)", in: folder.path))
        XCTAssertEqual(try Data(contentsOf: file), odd)
    }

    func testTheStoreIsForItsOwnerOnly() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cmds-pq-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let transcript = folder.appendingPathComponent("t.jsonl"), file = folder.appendingPathComponent(PermissionQuestionStore.fileName)
        try Data(#"{"message":{"content":[{"type":"tool_use","id":"a","name":"Bash","input":{"command":"git push origin made-up"}}]}}"#.utf8).write(to: transcript)
        let store = PermissionQuestionStore(url: file)
        store.note(transcript: transcript.path, at: Date())
        let rows = await store.rows(now: Date())
        XCTAssertEqual(rows.map(\.about), ["git push"])
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("made-up"))
        store.clear()
        let after = await store.rows(now: Date())
        XCTAssertTrue(after.isEmpty)
    }
}
