@testable import CmdsCore
import XCTest
@testable import cmds_cli

/// A model server at http://fake-models:11434 for the MCP tools (#1121).
final class FakeModelServer: URLProtocol {
    nonisolated(unsafe) static var requests: [(path: String, body: [String: Any])] = []
    static let lock = NSLock()

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "fake-models" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(buffer, count: count)
            }
            stream.close()
        }
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        Self.lock.lock()
        Self.requests.append((url.path, json))
        Self.lock.unlock()
        var status = 200
        let reply: String
        switch url.path {
        case "/api/version": reply = #"{"version":"0.40.24"}"#
        case "/api/tags":
            reply = #"{"models":[{"name":"qwen2.5:7b","size":4683087332,"details":{"parameter_size":"7.6B","quantization_level":"Q4_K_M"}},{"name":"wrapped:latest","remote_model":"gpt-oss:120b","remote_host":"https://ollama.com:443","size":384}]}"#
        case "/api/ps": reply = #"{"models":[]}"#
        case "/api/generate": reply = #"{"done":true,"done_reason":"unload"}"#
        case "/api/show":
            // A model made from a cloud one says where it runs; one the server does not have is a 404.
            switch json["model"] as? String {
            case "qwen2.5:7b": reply = #"{"details":{"family":"qwen2"},"capabilities":["completion"]}"#
            case "wrapped:latest": reply = #"{"remote_model":"gpt-oss:120b","remote_host":"https://ollama.com:443"}"#
            default:
                status = 404
                reply = #"{"error":"model not found"}"#
            }
        case "/api/chat":
            reply = [
                #"{"message":{"role":"assistant","content":"","thinking":"Two and three."},"done":false}"#,
                #"{"message":{"role":"assistant","content":"5"},"done":false}"#,
                #"{"message":{"role":"assistant","content":""},"done":true,"done_reason":"stop","total_duration":1100000000,"eval_count":2,"eval_duration":40000000}"#,
            ].joined(separator: "\n")
        default:
            status = 404
            reply = "404 page not found"
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status,
                                                              httpVersion: "HTTP/1.1", headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class LocalModelToolsTests: XCTestCase {
    private func server(models: OllamaClient? = nil) -> MCPServer {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeModelServer.self]
        // The client's own session: its configuration and its refusal of redirects.
        let client = models ?? OllamaClient(endpoint: OllamaEndpoint.parse("http://fake-models:11434")!,
                                            session: OllamaClient.makeSession(configuration: configuration))
        return MCPServer(environment: ["CMDS_PANE_ID": "p1", "CMDS_WORKSPACE_ID": "w1"],
                         call: { method, _, _ in throw CLIError.failure("no app call expected: \(method)") },
                         localModels: client)
    }

    private func call(_ server: MCPServer, _ name: String, _ arguments: String) -> (text: String, isError: Bool) {
        let line = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"\#(name)","arguments":\#(arguments)}}"#
        let result = server.handle(line: line)?["result"]
        let text = result?["content"]?.arrayValue?.first?["text"]?.stringValue ?? ""
        return (text, result?["isError"]?.boolValue == true)
    }

    override func setUp() {
        FakeModelServer.lock.lock()
        FakeModelServer.requests = []
        FakeModelServer.lock.unlock()
    }

    private var sentPaths: [String] {
        FakeModelServer.lock.lock()
        defer { FakeModelServer.lock.unlock() }
        return FakeModelServer.requests.map(\.path)
    }

    func testStatusListsTheServerAndItsModels() {
        let (text, isError) = call(server(), "local_llm", "{}")
        XCTAssertFalse(isError, text)
        XCTAssertTrue(text.hasPrefix("Ollama 0.40.24 at http://fake-models:11434 (another computer, over plain HTTP)\nIn memory: none\nInstalled:\n  qwen2.5:7b  4.7 GB  7.6B  Q4_K_M\n  wrapped:latest  cloud"), text)
    }

    func testUnloadComesFirst() {
        let (text, isError) = call(server(), "local_llm", #"{"unload":"qwen2.5:7b"}"#)
        XCTAssertFalse(isError, text)
        XCTAssertTrue(text.hasPrefix("Unloaded qwen2.5:7b.\nOllama 0.40.24"), text)
        FakeModelServer.lock.lock()
        let first = FakeModelServer.requests.first
        FakeModelServer.lock.unlock()
        XCTAssertEqual(first?.path, "/api/generate")
        XCTAssertEqual(first?.body["keep_alive"] as? Int, 0)
    }

    func testChatReturnsTheWholeReplyWithItsFigures() {
        let (text, isError) = call(server(), "local_llm_chat",
                                   #"{"model":"qwen2.5:7b","prompt":"2+3?","system":"Answer with a number.","keep_alive":"0"}"#)
        XCTAssertFalse(isError, text)
        // A thinking model's reasoning comes first unless `think` is false.
        XCTAssertEqual(text, "Reasoning:\nTwo and three.\n\nReply:\n5\n\n(qwen2.5:7b · 2 tokens · 1.1 s · 50.0 tokens/s)")
        FakeModelServer.lock.lock()
        let body = FakeModelServer.requests.last?.body ?? [:]
        FakeModelServer.lock.unlock()
        let messages = body["messages"] as? [[String: Any]] ?? []
        XCTAssertEqual(messages.map { $0["role"] as? String }, ["system", "user"])
        XCTAssertEqual(body["keep_alive"] as? String, "0s")
        XCTAssertNil(body["think"])
        // The model's details first: it runs on the server.
        XCTAssertEqual(sentPaths, ["/api/show", "/api/chat"])
    }

    func testCloudModelsAreRefusedBeforeThePromptIsSent() {
        // By its name: nothing is sent at all (Ollama would pass even its details on to its cloud).
        for model in ["gpt-oss:120b-cloud", "glm-4.6:cloud", "Qwen3:480B-Cloud"] {
            setUp()
            let (text, isError) = call(server(), "local_llm_chat", #"{"model":"\#(model)","prompt":"private notes"}"#)
            XCTAssertTrue(isError, model)
            XCTAssertTrue(text.hasPrefix("\(model) is an Ollama cloud model"), text)
            XCTAssertTrue(text.contains("choose another model from local_llm"), text)
            XCTAssertEqual(sentPaths, [], model)
        }
        // Made from a cloud model: its details say so, and the chat is never asked.
        setUp()
        let (text, isError) = call(server(), "local_llm_chat", #"{"model":"wrapped:latest","prompt":"private notes"}"#)
        XCTAssertTrue(isError)
        XCTAssertTrue(text.hasPrefix("wrapped:latest is an Ollama cloud model"), text)
        XCTAssertEqual(sentPaths, ["/api/show"])
        // The server being Ollama's cloud service itself.
        let cloud = OllamaClient(endpoint: OllamaEndpoint.parse("ollama.com")!)
        let (served, refused) = call(server(models: cloud), "local_llm_chat", #"{"model":"qwen2.5:7b","prompt":"hi"}"#)
        XCTAssertTrue(refused)
        XCTAssertTrue(served.hasPrefix("https://ollama.com:443 is Ollama's cloud service"), served)
    }

    func testArgumentsOfTheWrongTypeAreRefused() {
        let (seconds, isError) = call(server(), "local_llm_chat", #"{"model":"qwen2.5:7b","prompt":"2+3?","keep_alive":300}"#)
        XCTAssertFalse(isError, seconds)
        FakeModelServer.lock.lock()
        let body = FakeModelServer.requests.last?.body ?? [:]
        FakeModelServer.lock.unlock()
        XCTAssertEqual(body["keep_alive"] as? String, "300s")
        for arguments in [#""keep_alive":true"#, #""keep_alive":["5m"]"#, #""think":"false""#, #""think":0"#] {
            setUp()
            let (text, refused) = call(server(), "local_llm_chat", #"{"model":"qwen2.5:7b","prompt":"hi",\#(arguments)}"#)
            XCTAssertTrue(refused, arguments)
            XCTAssertTrue(text.hasPrefix("keep_alive:") || text.hasPrefix("think:"), text)
            XCTAssertEqual(sentPaths, [], arguments)
        }
    }

    func testThinkingReturnsTheReasoningFirst() {
        let (text, _) = call(server(), "local_llm_chat", #"{"model":"qwen2.5:7b","prompt":"2+3?","think":true}"#)
        XCTAssertTrue(text.hasPrefix("Reasoning:\nTwo and three.\n\nReply:\n5\n"), text)
        let (plain, _) = call(server(), "local_llm_chat", #"{"model":"qwen2.5:7b","prompt":"2+3?","think":false}"#)
        XCTAssertEqual(plain, "5\n\n(qwen2.5:7b · 2 tokens · 1.1 s · 50.0 tokens/s)")
    }

    func testAMissingArgumentOrATooLongPromptSendsNothing() {
        XCTAssertTrue(call(server(), "local_llm_chat", #"{"prompt":"hi"}"#).isError)
        let long = String(repeating: "a", count: MCPServer.maxLocalPromptBytes + 1)
        let (text, isError) = call(server(), "local_llm_chat", #"{"model":"m","prompt":"\#(long)"}"#)
        XCTAssertTrue(isError)
        XCTAssertTrue(text.contains("at most 1 MB"), text)
        // One character, megabytes of combining marks: counted in bytes.
        let marks = "a" + String(repeating: "\u{301}", count: MCPServer.maxLocalPromptBytes / 2 + 1)
        XCTAssertEqual(marks.count, 1)
        XCTAssertTrue(call(server(), "local_llm_chat", #"{"model":"m","prompt":"\#(marks)"}"#).isError)
        XCTAssertEqual(sentPaths, [])
    }

    func testCommandLineHelpers() {
        // The words, then what was piped in.
        XCTAssertEqual(CLI.chatPrompt(words: ["Review", "this", "diff"], piped: "diff --git a b\n"),
                       "Review this diff\n\ndiff --git a b\n")
        XCTAssertEqual(CLI.chatPrompt(words: [], piped: "only stdin"), "only stdin")
        XCTAssertEqual(CLI.chatPrompt(words: ["only", "words"], piped: nil), "only words")
        // On a terminal: no escape sequences (title, clipboard, links), C1 controls or carriage returns; text, newlines
        // and tabs stay.
        XCTAssertEqual(CLI.forTerminal("ok\u{1B}]52;c;cHduZWQ=\u{07} \u{1B}[31mred\u{9B}2J\tline\r\nnext ✓"),
                       "ok]52;c;cHduZWQ= [31mred2J\tline\nnext ✓")
        XCTAssertEqual(CLI.keepAliveValue("300"), "300s")
        XCTAssertEqual(CLI.keepAliveValue("0"), "0s")
        XCTAssertEqual(CLI.keepAliveValue("5m"), "5m")
        XCTAssertNil(CLI.keepAliveValue("  "))
        // A size near Int64's end does not overflow.
        let huge = OllamaLoadedModel(name: "m", size: Int64.max, sizeVRAM: Int64.max / 2)
        XCTAssertTrue(CLI.loadedLine(huge).contains("50% GPU"), CLI.loadedLine(huge))
    }

    func testNothingListeningSaysHowToStartIt() {
        let (text, isError) = call(server(models: OllamaClient(endpoint: OllamaEndpoint.parse("127.0.0.1:1")!)), "local_llm", "{}")
        XCTAssertTrue(isError)
        XCTAssertEqual(text, "No model server answers at http://127.0.0.1:1. The user can start it with `ollama serve` or the Ollama app.")
    }
}
