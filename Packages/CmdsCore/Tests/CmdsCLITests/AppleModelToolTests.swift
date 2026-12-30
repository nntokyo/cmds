import CmdsCore
import XCTest
@testable import cmds_cli

/// `ask_on_device` with `fm` replaced by a stub.
final class AppleModelToolTests: XCTestCase {
    private var folder = ""
    private var ready = true
    private var tokens = 100
    private var prompts: [String] = []
    private var arguments: [[String]] = []
    private var answer: (String) throws -> IssueTool.Output = { _ in .init(status: 0, out: "an answer\n", err: "") }

    override func setUpWithError() throws {
        folder = NSTemporaryDirectory() + "apple-model-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(atPath: folder) }

    private func server(inside: Bool = true, fm: Bool = true) -> MCPServer {
        let run: MCPServer.AppleModelRun = { [unowned self] arguments, input, _, _ in
            switch arguments[0] {
            case "license": return .init(status: 0, out: "Agreed to license FM1", err: "")
            case "models": return .init(status: 1, out: ready ? "  ✓ system (AFM 3 Core)\n  ✗ pcc" : "  ✗ system (off)", err: "")
            case "count-tokens": return .init(status: 0, out: "\(tokens)\n", err: "")
            default:
                self.arguments.append(arguments)
                prompts.append(input ?? "")
                return try answer(input ?? "")
            }
        }
        return MCPServer(environment: inside ? ["CMDS_PANE_ID": "p1"] : [:],
                         call: { _, _, _ in throw CLIError.failure("no app") }, directory: folder, appleModel: fm ? run : nil)
    }

    private func write(_ text: String, _ name: String = "a.txt") throws {
        try text.write(toFile: folder + "/" + name, atomically: true, encoding: .utf8)
    }

    private func ask(_ json: String) -> (text: String, failed: Bool) {
        let line = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"ask_on_device","arguments":\#(json)}}"#
        let result = server().handle(line: line)?["result"]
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
        XCTAssertTrue(offers(server(fm: false)) == (false, false))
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
        XCTAssertTrue(arguments[0].contains("system"))
    }

    func testALongTextIsReadInPieces() throws {
        try write((1...90).map { "line \($0)" }.joined(separator: "\n"))
        tokens = 5_000
        let reply = ask(#"{"path":"a.txt","request":"gist?"}"#)
        XCTAssertEqual(prompts.count, 3)
        XCTAssertTrue(reply.text.contains("-90: an answer"), reply.text)
        tokens = AppleModelCLI.maxTokens + 1
        XCTAssertTrue(ask(#"{"path":"a.txt","request":"gist?"}"#).failed)
        XCTAssertEqual(prompts.count, 3)
    }

    func testAPieceThatIsTooLongIsHalvedAFewTimesOnly() throws {
        try write((1...64).map { "line \($0)" }.joined(separator: "\n"))
        let tooLong = IssueTool.Output(status: 1, out: "", err: "Error: The session's transcript exceeded the model's context size.")
        answer = { $0.contains("line 1\n") && $0.contains("line 64\n") ? tooLong : .init(status: 0, out: "ok", err: "") }
        XCTAssertFalse(ask(#"{"path":"a.txt","request":"gist?"}"#).failed)
        XCTAssertEqual(prompts.count, 3)
        prompts = []
        answer = { _ in tooLong }
        XCTAssertTrue(ask(#"{"path":"a.txt","request":"gist?"}"#).failed)
        XCTAssertLessThan(prompts.count, 15)
    }

    func testTimeUpGivesWhatItHasAndSaysWhatWasNotRead() throws {
        try write((1...90).map { "line \($0)" }.joined(separator: "\n"))
        tokens = 5_000
        answer = { [unowned self] _ in
            if prompts.count > 1 { throw IssueTool.Failure(message: "late", timedOut: true) }
            return .init(status: 0, out: "ok", err: "")
        }
        let reply = ask(#"{"path":"a.txt","request":"gist?"}"#)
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
}
