import CmdsCore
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
        let reply: String
        switch url.path {
        case "/api/version": reply = #"{"version":"0.40.24"}"#
        case "/api/tags":
            reply = #"{"models":[{"name":"qwen2.5:7b","size":4683087332,"details":{"parameter_size":"7.6B","quantization_level":"Q4_K_M"}}]}"#
        case "/api/ps": reply = #"{"models":[]}"#
        case "/api/generate": reply = #"{"done":true,"done_reason":"unload"}"#
        case "/api/chat":
            reply = [
                #"{"message":{"role":"assistant","content":"","thinking":"Two and three."},"done":false}"#,
                #"{"message":{"role":"assistant","content":"5"},"done":false}"#,
                #"{"message":{"role":"assistant","content":""},"done":true,"done_reason":"stop","total_duration":1100000000,"eval_count":2,"eval_duration":40000000}"#,
            ].joined(separator: "\n")
        default: reply = "404 page not found"
        }
        let known = ["/api/version", "/api/tags", "/api/ps", "/api/generate", "/api/chat"].contains(url.path)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: known ? 200 : 404,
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
        let client = models ?? OllamaClient(endpoint: OllamaEndpoint.parse("http://fake-models:11434")!,
                                            session: URLSession(configuration: configuration))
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

    func testStatusListsTheServerAndItsModels() {
        let (text, isError) = call(server(), "local_llm", "{}")
        XCTAssertFalse(isError, text)
        XCTAssertTrue(text.hasPrefix("Ollama 0.40.24 at http://fake-models:11434\nIn memory: none\nInstalled:\n  qwen2.5:7b  4.7 GB  7.6B  Q4_K_M"), text)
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
        XCTAssertEqual(body["keep_alive"] as? String, "0")
        XCTAssertNil(body["think"])
    }

    func testThinkingReturnsTheReasoningFirst() {
        let (text, _) = call(server(), "local_llm_chat", #"{"model":"qwen2.5:7b","prompt":"2+3?","think":true}"#)
        XCTAssertTrue(text.hasPrefix("Reasoning:\nTwo and three.\n\nReply:\n5\n"), text)
        let (plain, _) = call(server(), "local_llm_chat", #"{"model":"qwen2.5:7b","prompt":"2+3?","think":false}"#)
        XCTAssertEqual(plain, "5\n\n(qwen2.5:7b · 2 tokens · 1.1 s · 50.0 tokens/s)")
    }

    func testAMissingArgumentOrATooLongPromptSendsNothing() {
        XCTAssertTrue(call(server(), "local_llm_chat", #"{"prompt":"hi"}"#).isError)
        let long = String(repeating: "a", count: MCPServer.maxLocalPromptChars + 1)
        let (text, isError) = call(server(), "local_llm_chat", #"{"model":"m","prompt":"\#(long)"}"#)
        XCTAssertTrue(isError)
        XCTAssertTrue(text.contains("at most"), text)
        FakeModelServer.lock.lock()
        let sent = FakeModelServer.requests.count
        FakeModelServer.lock.unlock()
        XCTAssertEqual(sent, 0)
    }

    func testNothingListeningSaysHowToStartIt() {
        let (text, isError) = call(server(models: OllamaClient(endpoint: OllamaEndpoint.parse("127.0.0.1:1")!)), "local_llm", "{}")
        XCTAssertTrue(isError)
        XCTAssertEqual(text, "No model server answers at http://127.0.0.1:1. The user can start it with `ollama serve` or the Ollama app.")
    }
}
