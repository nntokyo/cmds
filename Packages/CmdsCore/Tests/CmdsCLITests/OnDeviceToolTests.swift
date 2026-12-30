import CmdsCore
import XCTest
@testable import cmds_cli

/// `ask_on_device` with the model replaced by a stub.
final class OnDeviceToolTests: XCTestCase {
    private var folder = ""
    private var ready = true
    private var tokens = 100
    private var prompts: [String] = []
    private var answer: (String) async throws -> String = { _ in "an answer\n" }

    override func setUpWithError() throws {
        folder = NSTemporaryDirectory() + "apple-model-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(atPath: folder) }

    private func server(inside: Bool = true, model: Bool = true) -> MCPServer {
        // The server asks one question at a time and waits for it.
        nonisolated(unsafe) let test = self
        let access = OnDeviceModelAccess(isReady: { test.ready }, countTokens: { _ in test.tokens }, answer: { _, prompt in
            test.prompts.append(prompt)
            return try await test.answer(prompt)
        })
        return MCPServer(environment: inside ? ["CMDS_PANE_ID": "p1"] : [:],
                         call: { _, _, _ in throw CLIError.failure("no app") }, directory: folder, onDeviceModel: model ? access : nil)
    }

    private func write(_ text: String, _ name: String = "a.txt") throws {
        try text.write(toFile: folder + "/" + name, atomically: true, encoding: .utf8)
    }

    private func ask(_ json: String, limit: TimeInterval = 60) -> (text: String, failed: Bool) {
        let line = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"ask_on_device","arguments":\#(json)}}"#
        let server = server()
        server.onDeviceTimeout = limit
        let result = server.handle(line: line)?["result"]
        return (result?["content"]?.arrayValue?.first?["text"]?.stringValue ?? "", result?["isError"]?.boolValue == true)
    }

    private func offers(_ server: MCPServer) -> (tool: Bool, instructions: Bool) {
        let tools = server.handle(line: #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)?["result"]?["tools"]?.arrayValue ?? []
        let hello = server.handle(line: #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#)?["result"]
        return (tools.contains { $0["name"]?.stringValue == "ask_on_device" },
                hello?["instructions"]?.stringValue?.contains("ask_on_device") == true)
    }

    func testOfferedOnlyWhereTheModelAnswers() {
        XCTAssertTrue(offers(server()) == (true, true))
        XCTAssertTrue(offers(server(model: false)) == (false, false))
        XCTAssertTrue(offers(server(inside: false)) == (false, false))
        ready = false
        XCTAssertTrue(offers(server()) == (false, false))
    }

    func testAnswersAboutAFile() throws {
        try write("one\ntwo\nthree")
        let reply = ask(#"{"path":"a.txt","request":"gist?","lines":"2-3"}"#)
        XCTAssertFalse(reply.failed, reply.text)
        XCTAssertTrue(reply.text.hasPrefix("an answer\n"), reply.text)
        XCTAssertEqual(prompts, ["<text>\ntwo\nthree\n</text>\n\nRequest: gist?"])
    }

    func testALongTextIsReadInPieces() throws {
        try write((1...90).map { "line \($0)" }.joined(separator: "\n"))
        tokens = 5_000
        let reply = ask(#"{"path":"a.txt","request":"gist?"}"#)
        XCTAssertEqual(prompts.count, 3)
        XCTAssertTrue(reply.text.contains("-90: an answer"), reply.text)
        tokens = OnDeviceModel.maxTokens + 1
        XCTAssertTrue(ask(#"{"path":"a.txt","request":"gist?"}"#).failed)
        XCTAssertEqual(prompts.count, 3)
    }

    func testAPieceThatIsTooLongIsHalvedAFewTimesOnly() throws {
        try write((1...64).map { "line \($0)" }.joined(separator: "\n"))
        answer = {
            if $0.contains("line 1\n"), $0.contains("line 64\n") { throw OnDeviceModelAccess.TooLong() }
            return "ok"
        }
        XCTAssertFalse(ask(#"{"path":"a.txt","request":"gist?"}"#).failed)
        XCTAssertEqual(prompts.count, 3)
        prompts = []
        answer = { _ in throw OnDeviceModelAccess.TooLong() }
        XCTAssertTrue(ask(#"{"path":"a.txt","request":"gist?"}"#).failed)
        XCTAssertLessThan(prompts.count, 15)
    }

    func testTimeUpGivesWhatItHasAndSaysWhatWasNotRead() throws {
        try write((1...90).map { "line \($0)" }.joined(separator: "\n"))
        tokens = 5_000
        answer = { [unowned self] _ in
            if prompts.count > 1 { try await Task.sleep(for: .seconds(30)) }
            return "ok"
        }
        let reply = ask(#"{"path":"a.txt","request":"gist?"}"#, limit: 2)
        XCTAssertFalse(reply.failed)
        XCTAssertTrue(reply.text.contains("-90 were not read"), reply.text)
    }

    func testWhatIsNotSent() throws {
        try write("secret", ".env")
        try FileManager.default.createSymbolicLink(atPath: folder + "/link.txt", withDestinationPath: folder + "/.env")
        try write("a\u{0}b", "binary")
        try write("", "empty")
        try FileManager.default.createSymbolicLink(atPath: folder + "/out.txt", withDestinationPath: "/etc/hosts")
        for path in [".env", "link.txt", "out.txt", "/etc/hosts", "../", ".", "binary", "empty", "missing"] {
            XCTAssertTrue(ask(#"{"path":"\#(path)","request":"gist?"}"#).failed, path)
        }
        try write("x")
        ready = false
        XCTAssertTrue(ask(#"{"path":"a.txt","request":"gist?"}"#).failed)
        XCTAssertEqual(prompts, [])
    }

    /// The real model's error, whose type depends on the macOS version. Skipped where there is no model (CI).
    func testTheRealModelSaysWhenATextIsTooLong() async throws {
        guard let model = OnDeviceModelAccess.system, model.isReady() else { throw XCTSkip("no on-device model") }
        let text = (0..<600).map { "line \($0): test case number \($0) passed" }.joined(separator: "\n")
        let tokens = try await model.countTokens(text)
        XCTAssertGreaterThan(tokens, 4_096)
        do {
            _ = try await model.answer(OnDeviceModel.instructions, OnDeviceModel.prompt(text: text, request: "gist?"))
            XCTFail("answered")
        } catch is OnDeviceModelAccess.TooLong {}
    }
}
