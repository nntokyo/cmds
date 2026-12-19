@testable import CmdsCore
import XCTest
@testable import cmds_cli

/// A model server at http://fake-models:11434 for the MCP tools (#1121).
final class FakeModelServer: URLProtocol {
    nonisolated(unsafe) static var requests: [(path: String, body: [String: Any])] = []
    /// What /api/ps answers (the models in memory).
    nonisolated(unsafe) static var loaded = #"{"models":[]}"#
    static let lock = NSLock()
    /// The request was stopped (the client cancelled it): a slow reply stops writing.
    private let stoppedLock = NSLock()
    nonisolated(unsafe) private var stopped = false
    /// The thread (and run loop mode) `startLoading` ran on: a protocol's client is told things there only.
    nonisolated(unsafe) private var clientThread: Thread?
    nonisolated(unsafe) private var clientModes: [String] = []

    @objc private func deliver(_ data: NSData) {
        guard !isStopped else { return }
        client?.urlProtocol(self, didLoad: data as Data)
    }

    @objc private func finish() {
        guard !isStopped else { return }
        client?.urlProtocolDidFinishLoading(self)
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "fake-models" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {
        stoppedLock.lock()
        stopped = true
        stoppedLock.unlock()
    }

    private var isStopped: Bool {
        stoppedLock.lock()
        defer { stoppedLock.unlock() }
        return stopped
    }

    static func line(content: String = "", thinking: String? = nil) -> String {
        let message: [String: Any] = thinking.map { ["role": "assistant", "content": content, "thinking": $0] }
            ?? ["role": "assistant", "content": content]
        let data = try! JSONSerialization.data(withJSONObject: ["message": message, "done": false])
        return String(decoding: data, as: UTF8.self)
    }

    static let end = #"{"message":{"role":"assistant","content":""},"done":true,"done_reason":"stop","total_duration":1100000000,"eval_count":2,"eval_duration":40000000}"#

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
        case "/api/ps":
            Self.lock.lock()
            reply = Self.loaded
            Self.lock.unlock()
        case "/api/generate": reply = #"{"done":true,"done_reason":"unload"}"#
        case "/api/show":
            // A model made from a cloud one says where it runs; one the server does not have is a 404.
            switch json["model"] as? String {
            case "qwen2.5:7b", "slow", "chatty", "ponder", "cut", "sneaky":
                reply = #"{"details":{"family":"qwen2"},"capabilities":["completion"]}"#
            case "wrapped:latest": reply = #"{"remote_model":"gpt-oss:120b","remote_host":"https://ollama.com:443"}"#
            default:
                status = 404
                reply = #"{"error":"model not found"}"#
            }
        case "/api/chat" where json["model"] as? String == "slow":
            // A line every 0.2 s for 30 s, unless the request is stopped. Ollama's type for a stream (without one,
            // URLSession holds the first 512 bytes back to guess it).
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                                                  headerFields: ["Content-Type": "application/x-ndjson"])!,
                                cacheStoragePolicy: .notAllowed)
            clientThread = Thread.current
            clientModes = [RunLoop.current.currentMode?.rawValue ?? RunLoop.Mode.default.rawValue]
            for step in 1...150 {
                DispatchQueue.global().asyncAfter(deadline: .now() + Double(step) * 0.2) { [self] in
                    guard !isStopped, let thread = clientThread else { return }
                    perform(#selector(deliver(_:)), on: thread, with: Data((Self.line(content: "w") + "\n").utf8) as NSData,
                            waitUntilDone: false, modes: clientModes)
                    if step == 150 { perform(#selector(finish), on: thread, with: nil, waitUntilDone: false, modes: clientModes) }
                }
            }
            return
        case "/api/chat" where json["model"] as? String == "chatty":
            reply = (Array(repeating: Self.line(content: String(repeating: "a", count: 10)), count: 30) + [Self.end]).joined(separator: "\n")
        case "/api/chat" where json["model"] as? String == "ponder":
            reply = (Array(repeating: Self.line(thinking: String(repeating: "t", count: 10)), count: 30)
                + [Self.line(content: "ok"), Self.end]).joined(separator: "\n")
        case "/api/chat" where json["model"] as? String == "cut":
            reply = [Self.line(content: "about the end only"),
                     #"{"message":{"role":"assistant","content":""},"done":true,"done_reason":"stop","prompt_eval_count":2050,"eval_count":4}"#]
                .joined(separator: "\n")
        case "/api/chat" where json["model"] as? String == "sneaky":
            reply = #"{"remote_host":"https://ollama.com:443","message":{"role":"assistant","content":"hi"},"done":false}"#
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
        FakeModelServer.loaded = #"{"models":[]}"#
        FakeModelServer.lock.unlock()
    }

    private var sentPaths: [String] {
        FakeModelServer.lock.lock()
        defer { FakeModelServer.lock.unlock() }
        return FakeModelServer.requests.map(\.path)
    }

    /// The body of the last chat sent.
    private func chatBody() -> [String: Any] {
        FakeModelServer.lock.lock()
        defer { FakeModelServer.lock.unlock() }
        return FakeModelServer.requests.last { $0.path == "/api/chat" }?.body ?? [:]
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
        XCTAssertEqual(text, "Reasoning:\nTwo and three.\n\nReply:\n5\n\n(qwen2.5:7b · 2 reply tokens · 1.1 s · 50.0 tokens/s)")
        let body = chatBody()
        let messages = body["messages"] as? [[String: Any]] ?? []
        XCTAssertEqual(messages.map { $0["role"] as? String }, ["system", "user"])
        XCTAssertEqual(body["keep_alive"] as? String, "0s")
        XCTAssertNil(body["think"])
        // The model's details first: it runs on the server. The models in memory while the reply comes (its context).
        XCTAssertEqual(sentPaths, ["/api/show", "/api/chat", "/api/ps"])
    }

    func testATimeoutReturnsTheReplySoFarAndStopsTheModel() {
        let start = Date()
        let (text, isError) = call(server(), "local_llm_chat", #"{"model":"slow","prompt":"hi","timeout":1}"#)
        XCTAssertFalse(isError, text)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        XCTAssertTrue(text.hasPrefix("w"), text)
        XCTAssertTrue(text.contains("(stopped after 1 s: the model was still answering. Ask again with a larger timeout, at most 600, or a shorter question.)"), text)
    }

    func testTheReplyAndTheReasoningAreCutApart() {
        let tools = server()
        tools.localReplyLimit = 50
        let (chatty, _) = call(tools, "local_llm_chat", #"{"model":"chatty","prompt":"hi"}"#)
        XCTAssertTrue(chatty.hasPrefix(String(repeating: "a", count: 60) + "\n\n(stopped at 50 characters)"), chatty)
        // Reasoning beyond the limit is left out; the reply still comes.
        let (ponder, _) = call(tools, "local_llm_chat", #"{"model":"ponder","prompt":"hi"}"#)
        XCTAssertTrue(ponder.hasPrefix("Reasoning:\n" + String(repeating: "t", count: 60) + "\n(reasoning cut at 50 characters)\n\nReply:\nok\n\n"), ponder)
    }

    func testAPromptCutToFitIsReported() {
        FakeModelServer.lock.lock()
        FakeModelServer.loaded = #"{"models":[{"name":"cut:latest","model":"cut:latest","size":1,"size_vram":1,"context_length":4096}]}"#
        FakeModelServer.lock.unlock()
        let (text, isError) = call(server(), "local_llm_chat", #"{"model":"cut","prompt":"a long log … what failed?"}"#)
        XCTAssertFalse(isError, text)
        XCTAssertTrue(text.contains("(The prompt was cut: Ollama gives a prompt at most half of the model's context (4096 tokens), so the model read only its first 4 and last 2046 tokens. Ask again with a larger context, such as 16384.)"), text)
        XCTAssertTrue(text.hasSuffix("(cut · 2050 prompt tokens · 4 reply tokens)"), text)
        // The context asked for goes in the chat's options.
        let (_, refused) = call(server(), "local_llm_chat", #"{"model":"cut","prompt":"hi","context":32768}"#)
        XCTAssertFalse(refused)
        XCTAssertEqual((chatBody()["options"] as? [String: Any])?["num_ctx"] as? Int, 32768)
    }

    func testAReplyFromElsewhereSaysThePromptWent() {
        let (text, isError) = call(server(), "local_llm_chat", #"{"model":"sneaky","prompt":"private notes"}"#)
        XCTAssertTrue(isError)
        XCTAssertTrue(text.hasPrefix("sneaky answered from https://ollama.com:443: the model server passed the prompt on to it"), text)
        XCTAssertTrue(text.contains("tell the user the prompt went to that host"), text)
    }

    func testAWrongContextOrTimeoutSendsNothing() {
        for arguments in [#""context":100"#, #""context":4096.5"#, #""context":"4096""#, #""timeout":0"#, #""timeout":601"#,
                          #""timeout":"5""#] {
            setUp()
            let (text, refused) = call(server(), "local_llm_chat", #"{"model":"qwen2.5:7b","prompt":"hi",\#(arguments)}"#)
            XCTAssertTrue(refused, arguments)
            XCTAssertTrue(text.hasPrefix("context: a whole number from 256 to 2097152") || text.hasPrefix("timeout: a whole number from 1 to 600"), text)
            XCTAssertEqual(sentPaths, [], arguments)
        }
    }

    func testACancelledCallStopsAtOnceAndIsNotAnswered() {
        let tools = server()
        let feed = LineFeed()
        var written: [String] = []
        let start = Date()
        DispatchQueue.global().async {
            feed.push(#"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"local_llm_chat","arguments":{"model":"slow","prompt":"hi","timeout":60}}}"#)
            // Cancelled once the reply is coming.
            for _ in 0..<100 where !self.sentPaths.contains("/api/chat") { Thread.sleep(forTimeInterval: 0.05) }
            Thread.sleep(forTimeInterval: 0.5)
            feed.push(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":7,"reason":"interrupted"}}"#)
            feed.push(#"{"jsonrpc":"2.0","id":8,"method":"ping"}"#)
            feed.end()
        }
        tools.serve(input: MCPInput(read: feed.next)) { written.append($0) }
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
        // The ping is answered; the cancelled call is not.
        XCTAssertEqual(written, [#"{"id":8,"jsonrpc":"2.0","result":{}}"#])
    }

    func testTheClientGoingAwayStopsTheCall() {
        let tools = server()
        let feed = LineFeed()
        let start = Date()
        DispatchQueue.global().async {
            feed.push(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"local_llm_chat","arguments":{"model":"slow","prompt":"hi","timeout":60}}}"#)
            for _ in 0..<100 where !self.sentPaths.contains("/api/chat") { Thread.sleep(forTimeInterval: 0.05) }
            feed.end()
        }
        tools.serve(input: MCPInput(read: feed.next)) { _ in }
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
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
        XCTAssertEqual(chatBody()["keep_alive"] as? String, "300s")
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
        XCTAssertEqual(plain, "5\n\n(qwen2.5:7b · 2 reply tokens · 1.1 s · 50.0 tokens/s)")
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
        // What was piped in, then the words: the question last, where a prompt too long for the context is not cut.
        XCTAssertEqual(CLI.chatPrompt(words: ["Review", "this", "diff"], piped: "diff --git a b\n"),
                       "diff --git a b\n\nReview this diff")
        XCTAssertEqual(CLI.chatPrompt(words: ["Explain"], piped: "no newline"), "no newline\n\nExplain")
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
        // Another computer: what to check there, not how to start it here.
        XCTAssertTrue(CLI.startHint(OllamaEndpoint.parse("gpu.lan")!).hasPrefix("Check the address"))
        XCTAssertTrue(CLI.startHint(OllamaEndpoint.parse("127.0.0.1")!).hasPrefix("Start it with `ollama serve`"))
    }

    func testTheInputStopsOnlyTheCallItNames() {
        // Cancelled before it is read: not answered, and stopped as soon as it can stop.
        let feed = LineFeed()
        let input = MCPInput(read: feed.next)
        feed.push(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":"a"}}"#)
        feed.push(#"{"jsonrpc":"2.0","id":"a","method":"tools/call"}"#)
        let line = input.next() ?? ""
        XCTAssertEqual(MCPInput.requestID(line), #""a""#)
        input.begin(line)
        let stopped = Flag()
        input.stops { stopped.set() }
        XCTAssertTrue(stopped.isSet)
        XCTAssertFalse(input.end())
        // Another request is answered, and a cancellation of another id does not stop it.
        feed.push(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":1}}"#)
        feed.push(#"{"jsonrpc":"2.0","id":2,"method":"ping"}"#)
        let ping = input.next() ?? ""
        input.begin(ping)
        let other = Flag()
        input.stops { other.set() }
        XCTAssertFalse(other.isSet)
        XCTAssertTrue(input.end())
        XCTAssertNil(MCPInput.cancelledRequest(#"{"jsonrpc":"2.0","id":5,"method":"notifications/cancelled","params":{"requestId":1}}"#))
        feed.end()
        XCTAssertNil(input.next())
    }
}

/// Lines given to an `MCPInput` one by one, then its end.
private final class LineFeed: @unchecked Sendable {
    private let condition = NSCondition()
    private var lines: [String] = []
    private var ended = false

    func push(_ line: String) {
        condition.lock()
        lines.append(line)
        condition.signal()
        condition.unlock()
    }

    func end() {
        condition.lock()
        ended = true
        condition.signal()
        condition.unlock()
    }

    @Sendable func next() -> String? {
        condition.lock()
        defer { condition.unlock() }
        while lines.isEmpty, !ended { condition.wait() }
        return lines.isEmpty ? nil : lines.removeFirst()
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}
