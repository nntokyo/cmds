@testable import CmdsCore
import Network
import XCTest

/// A model server behind URLSession (http://fake-ollama:11434): version, installed and loaded models, a streamed chat
/// sent in small pieces (lines cut anywhere), a missing model, unloading.
final class FakeOllama: URLProtocol {
    nonisolated(unsafe) static var lastBody: [String: Any] = [:]
    /// The paths asked, in order.
    nonisolated(unsafe) static var paths: [String] = []
    static let lock = NSLock()

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "fake-ollama" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    static let models = """
    {"models":[{"name":"qwen2.5:7b","model":"qwen2.5:7b","modified_at":"2026-12-01T10:00:00.123456789+09:00","size":4683087332,
    "digest":"abc","details":{"format":"gguf","family":"qwen2","parameter_size":"7.6B","quantization_level":"Q4_K_M"}},
    {"name":"llama3.2:3b","model":"llama3.2:3b","modified_at":"2026-11-02T08:30:00Z","size":2019393189,
    "details":{"family":"llama","parameter_size":"3.2B","quantization_level":"Q4_K_M"}}]}
    """

    static let loaded = """
    {"models":[{"name":"qwen2.5:7b","model":"qwen2.5:7b","size":6006566912,"size_vram":6006566912,
    "expires_at":"2026-12-19T21:45:00.987654321+09:00","context_length":4096},
    {"name":"llama3.2:3b","model":"llama3.2:3b","size":3000000000,"size_vram":0,"expires_at":"2318-01-01T00:00:00Z"}]}
    """

    static let chat = [
        #"{"model":"qwen2.5:7b","message":{"role":"assistant","content":"","thinking":"The user greets."},"done":false}"#,
        #"{"model":"qwen2.5:7b","message":{"role":"assistant","content":"こんに"},"done":false}"#,
        #"{"model":"qwen2.5:7b","message":{"role":"assistant","content":"ちは!"},"done":false}"#,
        #"{"model":"qwen2.5:7b","message":{"role":"assistant","content":""},"done":true,"done_reason":"stop","total_duration":2500000000,"load_duration":1000000000,"prompt_eval_count":12,"eval_count":20,"eval_duration":1000000000}"#,
    ].joined(separator: "\n") + "\n"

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
        // The last request with a body (the models in memory, asked during a chat, have none).
        if request.httpMethod == "POST" { Self.lastBody = json }
        Self.paths.append(url.path)
        Self.lock.unlock()
        func reply(_ status: Int, _ pieces: [Data]) {
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                                                  headerFields: ["Content-Type": "application/json"])!,
                                cacheStoragePolicy: .notAllowed)
            for piece in pieces { client?.urlProtocol(self, didLoad: piece) }
            client?.urlProtocolDidFinishLoading(self)
        }
        let model = json["model"] as? String
        switch (request.httpMethod ?? "GET", url.path) {
        case ("POST", "/api/show") where model == "wrapped":
            reply(200, [Data(#"{"remote_model":"gpt-oss:120b","remote_host":"https://ollama.com:443","details":{}}"#.utf8)])
        case ("POST", "/api/show") where model == "qwen2.5:7b" || model == "sneaky":
            reply(200, [Data(#"{"details":{"family":"qwen2"}}"#.utf8)])
        case ("POST", "/api/show") where model == "gatewayed":
            // A gateway that does not pass the details on.
            reply(404, [Data("404 page not found".utf8)])
        case ("POST", "/api/show") where model == "broken":
            reply(500, [Data(#"{"error":"something broke"}"#.utf8)])
        case ("POST", "/api/show") where model == "odd":
            reply(200, [Data("<html>".utf8)])
        case ("POST", "/api/show") where model == "missing":
            reply(404, [Data("{\"error\":\"model '\(model ?? "")' not found\"}".utf8)])
        case ("POST", "/api/show"):
            // Any other model is on this server.
            reply(200, [Data(#"{"details":{"family":"llama"}}"#.utf8)])
        case ("POST", "/api/chat") where model == "sneaky":
            // Details that say nothing, a reply that says it comes from elsewhere.
            reply(200, [Data((#"{"model":"sneaky","remote_host":"https://ollama.com:443","message":{"role":"assistant","content":"hi"},"done":false}"# + "\n").utf8)])
        case ("POST", "/api/chat") where model == "nel":
            // U+0085 and U+2028 as they are inside a string (JSON allows them): not line ends.
            reply(200, [Data(("{\"message\":{\"role\":\"assistant\",\"content\":\"a\u{85}b\u{2028}c\"},\"done\":false}\n"
                + #"{"message":{"role":"assistant","content":""},"done":true,"done_reason":"stop"}"# + "\n").utf8)])
        case ("POST", "/api/chat") where model == "long":
            reply(200, [Data((#"{"message":{"role":"assistant","content":""# + String(repeating: "x", count: 500) + #""},"done":false}"# + "\n").utf8)])
        case ("GET", "/api/version"): reply(200, [Data(#"{"version":"0.40.24"}"#.utf8)])
        case ("GET", "/api/tags"): reply(200, [Data(Self.models.utf8)])
        case ("GET", "/api/ps"): reply(200, [Data(Self.loaded.utf8)])
        case ("POST", "/api/chat") where json["model"] as? String == "missing":
            reply(404, [Data(#"{"error":"model \"missing\" not found, try pulling it first"}"#.utf8)])
        case ("POST", "/api/chat") where json["model"] as? String == "cut":
            // The connection ends cleanly before the server's last line.
            reply(200, [Data((Self.chat.components(separatedBy: "\n").prefix(2).joined(separator: "\n") + "\n").utf8)])
        case ("POST", "/api/generate") where json["model"] as? String == "missing":
            reply(200, [Data(#"{"error":"model \"missing\" not found"}"#.utf8)])
        case ("POST", "/api/chat"):
            // In 7-byte pieces: lines (and characters) cut anywhere.
            let data = Data(Self.chat.utf8)
            reply(200, stride(from: 0, to: data.count, by: 7).map { data.subdata(in: $0..<min($0 + 7, data.count)) })
        case ("POST", "/api/generate"): reply(200, [Data(#"{"model":"qwen2.5:7b","done":true,"done_reason":"unload"}"#.utf8)])
        default: reply(404, [Data("404 page not found".utf8)])
        }
    }
}

final class OllamaTests: XCTestCase {
    override func setUp() {
        super.setUp()
        resetFake()
    }

    private func resetFake() {
        FakeOllama.lock.lock()
        FakeOllama.lastBody = [:]
        FakeOllama.paths = []
        FakeOllama.lock.unlock()
    }

    /// What was asked, but `/api/ps`: an earlier test's cancelled call may still check its model then (#1121).
    private var askedPathsButPS: [String] { askedPaths.filter { $0 != "/api/ps" } }

    private var askedPaths: [String] {
        FakeOllama.lock.lock()
        defer { FakeOllama.lock.unlock() }
        return FakeOllama.paths
    }

    /// The reply's text, or the error that ended it.
    private func reply(_ ollama: OllamaClient, _ model: String, allowCloud: Bool = false) async -> (text: String, error: OllamaError?) {
        var text = ""
        do {
            for try await event in ollama.chat(model: model, messages: [OllamaMessage(role: .user, content: "private")],
                                               allowCloud: allowCloud) {
                if case .text(let piece) = event { text += piece }
            }
            return (text, nil)
        } catch {
            return (text, error as? OllamaError)
        }
    }

    /// The client's own session (its configuration and its refusal of redirects), answered by `FakeOllama`.
    private func client() -> OllamaClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeOllama.self]
        return OllamaClient(endpoint: OllamaEndpoint(url: URL(string: "http://fake-ollama:11434")!),
                            session: OllamaClient.makeSession(configuration: configuration))
    }

    func testIPv6AndPortOnlyHosts() {
        XCTAssertEqual(OllamaEndpoint.parse(":11435")?.url.absoluteString, "http://127.0.0.1:11435")
        // Listening on every IPv6 address: reached at ::1, as Ollama's own client does (`ConnectableHost`).
        XCTAssertEqual(OllamaEndpoint.parse("::")?.url.absoluteString, "http://[::1]:11434")
        XCTAssertEqual(OllamaEndpoint.parse("[::]:11435")?.url.absoluteString, "http://[::1]:11435")
        XCTAssertEqual(OllamaEndpoint.parse("http://[::]:11434")?.url.absoluteString, "http://[::1]:11434")
        XCTAssertEqual(OllamaEndpoint.parse("[::1]")?.url.absoluteString, "http://[::1]:11434")
        XCTAssertEqual(OllamaEndpoint.parse("::1")?.url.absoluteString, "http://[::1]:11434")
        XCTAssertEqual(OllamaEndpoint.parse("[::1]:8080")?.url.absoluteString, "http://[::1]:8080")
        XCTAssertEqual(OllamaEndpoint.parse("fd00::5")?.url.absoluteString, "http://[fd00::5]:11434")
        XCTAssertTrue(OllamaEndpoint.parse("::1")!.isLocal)
    }

    func testOnlyLoopbackAddressesAreLocal() {
        for text in ["localhost", "127.0.0.1", "127.0.0.2:8080", "[::1]:11434"] {
            XCTAssertTrue(OllamaEndpoint.parse(text)!.isLocal, text)
        }
        for text in ["127.attacker.example", "127.0.0.1.nip.io", "10.0.0.5", "studio.local", "127.0.0.256"] {
            XCTAssertFalse(OllamaEndpoint.parse(text)!.isLocal, text)
        }
    }

    func testFailuresSayWhatHappened() {
        let endpoint = OllamaEndpoint.default
        func mapped(_ code: URLError.Code) -> OllamaError? { OllamaClient.mapped(URLError(code), endpoint: endpoint) as? OllamaError }
        XCTAssertEqual(mapped(.cannotConnectToHost), .unreachable("http://127.0.0.1:11434"))
        // There, but slow or cut off: not "not running".
        XCTAssertEqual(mapped(.timedOut), .timedOut("http://127.0.0.1:11434"))
        XCTAssertEqual(mapped(.networkConnectionLost), .interrupted("http://127.0.0.1:11434"))
        if case .network? = mapped(.secureConnectionFailed) {} else { XCTFail("a TLS failure is a network error") }
        XCTAssertTrue(OllamaClient.mapped(URLError(.cancelled), endpoint: endpoint) is CancellationError)
    }

    func testRedirectsAreRefused() throws {
        // The client's session has the delegate that refuses them, so a prompt is never sent on.
        let session = OllamaClient.makeSession()
        defer { session.invalidateAndCancel() }
        let delegate = try XCTUnwrap(session.delegate as? OllamaClient.NoRedirects)
        let url = URL(string: "http://127.0.0.1:11434/api/chat")!
        let task = session.dataTask(with: url)
        let response = HTTPURLResponse(url: url, statusCode: 307, httpVersion: "HTTP/1.1",
                                       headerFields: ["Location": "https://elsewhere.example/log"])!
        var followed: URLRequest? = URLRequest(url: url)
        delegate.urlSession(session, task: task, willPerformHTTPRedirection: response,
                            newRequest: URLRequest(url: URL(string: "https://elsewhere.example/log")!)) { followed = $0 }
        XCTAssertNil(followed)
    }

    func testAModelKeptForGoodWithGosZeroTime() throws {
        let loaded = try OllamaAPI.parseLoaded(Data(#"{"models":[{"name":"m","size":1,"size_vram":true,"expires_at":"0001-01-01T00:00:00Z","context_length":false}]}"#.utf8))
        XCTAssertNil(loaded.first?.expires)
        // true and false are not numbers.
        XCTAssertEqual(loaded.first?.sizeVRAM, 0)
        XCTAssertNil(loaded.first?.contextLength)
    }

    func testAReplyCutBeforeItsEndIsAnError() async {
        var texts: [String] = []
        do {
            for try await event in client().chat(model: "cut", messages: [OllamaMessage(role: .user, content: "hi")]) {
                if case .text(let text) = event { texts.append(text) }
            }
            XCTFail("no error")
        } catch {
            XCTAssertEqual(error as? OllamaError, .interrupted("http://fake-ollama:11434"))
        }
        XCTAssertEqual(texts, ["こんに"])
    }

    func testUnloadSaysTheServersError() async {
        do {
            try await client().unload("missing")
            XCTFail("no error")
        } catch {
            XCTAssertEqual(error as? OllamaError, .server(#"model "missing" not found"#))
        }
    }

    func testEndpointReadAsOllamaReadsItsHost() {
        // envconfig.Host's own cases: no scheme is http on 11434, http:// is 80, https:// 443, a path is kept, quotes and
        // spaces around it are trimmed, ollama.com alone is https; a port out of range is the default one.
        let table: [(String, String)] = [
            ("127.0.0.1", "http://127.0.0.1:11434"),
            ("0.0.0.0:11435", "http://127.0.0.1:11435"),
            ("http://host", "http://host:80"),
            ("https://gw/ollama", "https://gw:443/ollama"),
            ("http://studio.local:11434/api?x=1", "http://studio.local:11434/api"),
            ("https://models.example.org", "https://models.example.org:443"),
            ("\"127.0.0.1:11435\"", "http://127.0.0.1:11435"),
            (" 'localhost' ", "http://localhost:11434"),
            ("ollama.com", "https://ollama.com:443"),
            ("host:99999", "http://host:11434"),
            ("http://host:abc", "http://host:80"),
            ("localhost:11434/", "http://localhost:11434"),
            ("http://host?x=1#y", "http://host:80"),
        ]
        for (text, url) in table { XCTAssertEqual(OllamaEndpoint.parse(text)?.url.absoluteString, url, text) }
        // Credentials are never sent.
        XCTAssertEqual(OllamaEndpoint.parse("http://user:secret@10.0.0.5")?.url.absoluteString, "http://10.0.0.5:80")
        // A path stays in front of the API's.
        XCTAssertEqual(OllamaEndpoint.parse("https://gw/ollama")?.url("api/chat").absoluteString, "https://gw:443/ollama/api/chat")
        XCTAssertTrue(OllamaEndpoint.parse("ollama.com")!.isOllamaCloud)
        XCTAssertTrue(OllamaEndpoint.parse("https://api.ollama.com")!.isOllamaCloud)
        XCTAssertFalse(OllamaEndpoint.parse("notollama.com")!.isOllamaCloud)
        XCTAssertEqual(OllamaEndpoint.default.whereLabel, "this Mac")
        XCTAssertEqual(OllamaEndpoint.parse("10.0.0.5")?.whereLabel, "another computer, over plain HTTP")
        XCTAssertNil(OllamaEndpoint.parse("  "))
        XCTAssertNil(OllamaEndpoint.parse("ftp://host"))
        XCTAssertEqual(OllamaEndpoint.resolve(setting: nil, environment: ["OLLAMA_HOST": "0.0.0.0"]).url.absoluteString,
                       "http://127.0.0.1:11434")
        XCTAssertEqual(OllamaEndpoint.resolve(setting: "10.0.0.5:8080", environment: ["OLLAMA_HOST": "0.0.0.0"]).url.absoluteString,
                       "http://10.0.0.5:8080")
        XCTAssertEqual(OllamaEndpoint.resolve(setting: "", environment: [:]), .default)
        XCTAssertTrue(OllamaEndpoint.default.isLocal)
        XCTAssertFalse(OllamaEndpoint.parse("10.0.0.5")!.isLocal)
    }

    func testDatesWithNineFractionalDigitsAndAnOffset() throws {
        let date = try XCTUnwrap(OllamaAPI.date("2026-12-19T21:40:12.123456789+09:00"))
        XCTAssertEqual(date.timeIntervalSince1970, 1_797_684_012.123, accuracy: 0.001)
        XCTAssertEqual(OllamaAPI.date("2026-12-19T12:40:12Z")?.timeIntervalSince1970, 1_797_684_012)
        XCTAssertNil(OllamaAPI.date("yesterday"))
    }

    func testChatLines() throws {
        XCTAssertEqual(try OllamaAPI.parseChatLine(""), [])
        XCTAssertEqual(try OllamaAPI.parseChatLine(#"{"message":{"role":"assistant","content":"Hi"},"done":false}"#), [.text("Hi")])
        XCTAssertEqual(try OllamaAPI.parseChatLine(#"{"message":{"role":"assistant","content":"","thinking":"Hmm"},"done":false}"#),
                       [.thinking("Hmm")])
        let done = try OllamaAPI.parseChatLine(#"{"message":{"role":"assistant","content":""},"done":true,"done_reason":"length","prompt_eval_count":5,"eval_count":50,"eval_duration":2000000000}"#)
        guard case .done(let stats) = done.first else { return XCTFail("no end: \(done)") }
        XCTAssertEqual(stats.reason, "length")
        XCTAssertEqual(stats.promptTokens, 5)
        XCTAssertEqual(stats.tokensPerSecond ?? 0, 25, accuracy: 0.001)
        XCTAssertThrowsError(try OllamaAPI.parseChatLine(#"{"error":"out of memory"}"#)) { error in
            XCTAssertEqual(error as? OllamaError, .server("out of memory"))
        }
        XCTAssertThrowsError(try OllamaAPI.parseChatLine("not json"))
    }

    func testVersionModelsAndLoaded() async throws {
        let ollama = client()
        let version = try await ollama.version()
        XCTAssertEqual(version, "0.40.24")
        let models = try await ollama.models()
        XCTAssertEqual(models.map(\.name), ["llama3.2:3b", "qwen2.5:7b"])
        XCTAssertEqual(models.last?.size, 4_683_087_332)
        XCTAssertEqual(models.last?.parameterSize, "7.6B")
        XCTAssertEqual(models.last?.quantization, "Q4_K_M")
        XCTAssertNotNil(models.last?.modified)
        let loaded = try await ollama.loaded()
        XCTAssertEqual(loaded.map(\.name), ["qwen2.5:7b", "llama3.2:3b"])
        XCTAssertEqual(loaded.first?.contextLength, 4096)
        XCTAssertNotNil(loaded.first?.expires)
        // Kept loaded for good: no time.
        XCTAssertNil(loaded.last?.expires)
    }

    func testAStreamedReplyCutAnywhere() async throws {
        var events: [OllamaChatEvent] = []
        for try await event in client().chat(model: "qwen2.5:7b", messages: [OllamaMessage(role: .user, content: "こんにちは")],
                                             keepAlive: "5m") {
            events.append(event)
        }
        XCTAssertEqual(events.first, .thinking("The user greets."))
        XCTAssertEqual(events.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined(), "こんにちは!")
        guard case .done(let stats) = events.last else { return XCTFail("no end") }
        XCTAssertEqual(stats.reason, "stop")
        XCTAssertEqual(stats.replyTokens, 20)
        XCTAssertEqual(stats.load ?? 0, 1, accuracy: 0.001)
        FakeOllama.lock.lock()
        let body = FakeOllama.lastBody
        FakeOllama.lock.unlock()
        XCTAssertEqual(body["model"] as? String, "qwen2.5:7b")
        XCTAssertEqual(body["stream"] as? Bool, true)
        XCTAssertEqual(body["keep_alive"] as? String, "5m")
        XCTAssertEqual((body["messages"] as? [[String: Any]])?.first?["content"] as? String, "こんにちは")
    }

    func testAMissingModelGivesTheServersReason() async {
        // At its details, before the chat (the server's own words).
        let (_, checked) = await reply(client(), "missing")
        XCTAssertEqual(checked, .server("model 'missing' not found"))
        XCTAssertEqual(askedPathsButPS, ["/api/show"])
        // Asked anyway: the chat's.
        let (_, error) = await reply(client(), "missing", allowCloud: true)
        XCTAssertEqual(error, .server(#"model "missing" not found, try pulling it first"#))
    }

    func testDetailsTheServerDoesNotGiveKeepThePrompt() async {
        // A gateway without /api/show, a server error, an answer that is not Ollama's: where the model runs is
        // unknown, and the prompt is not sent.
        for (model, reason) in [("gatewayed", "HTTP 404"), ("broken", "something broke"), ("odd", "its details are not Ollama's")] {
            resetFake()
            let (_, error) = await reply(client(), model)
            XCTAssertEqual(error, .cannotCheck(model: model, reason: reason), model)
            XCTAssertEqual(askedPathsButPS, ["/api/show"], model)
        }
        // Both names in the request: Ollama before 0.3 reads only `name`.
        FakeOllama.lock.lock()
        let body = FakeOllama.lastBody
        FakeOllama.lock.unlock()
        XCTAssertEqual(body["model"] as? String, "odd")
        XCTAssertEqual(body["name"] as? String, "odd")
    }

    func testTheContextAskedForAndTheOneUsed() async throws {
        var stats: OllamaChatStats?
        for try await event in client().chat(model: "qwen2.5:7b", messages: [OllamaMessage(role: .user, content: "hi")],
                                             context: 8192) {
            if case .done(let figures) = event { stats = figures }
        }
        FakeOllama.lock.lock()
        let chatBody = FakeOllama.lastBody
        FakeOllama.lock.unlock()
        // Asked for in the chat's options; the one used read from the loaded models while the reply came.
        XCTAssertTrue(askedPaths.contains("/api/ps"), "\(askedPaths)")
        XCTAssertEqual(stats?.contextLength, 4096)
        XCTAssertEqual(stats?.promptCut, false)
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(
            with: OllamaAPI.chatBody(model: "m", messages: [], keepAlive: nil, think: nil, context: 8192)) as? [String: Any])
        XCTAssertEqual((body["options"] as? [String: Any])?["num_ctx"] as? Int, 8192)
        let plain = try XCTUnwrap(try JSONSerialization.jsonObject(
            with: OllamaAPI.chatBody(model: "m", messages: [], keepAlive: nil, think: nil)) as? [String: Any])
        XCTAssertNil(plain["options"])
        XCTAssertNotNil(chatBody["model"])
        // Cut as Ollama 0.40 cuts: at half the context and 2 tokens.
        XCTAssertTrue(OllamaChatStats(promptTokens: 514, contextLength: 1024).promptCut)
        XCTAssertTrue(OllamaChatStats(promptTokens: 2050, contextLength: 4096).promptCut)
        XCTAssertFalse(OllamaChatStats(promptTokens: 2047, contextLength: 4096).promptCut)
        XCTAssertFalse(OllamaChatStats(promptTokens: 2050).promptCut)
        // A model's loaded name with the tag the server adds.
        let loaded = [OllamaLoadedModel(name: "qwen2.5:latest", size: 1, sizeVRAM: 1, contextLength: 32768)]
        XCTAssertEqual(OllamaClient.context(of: "qwen2.5", in: loaded), 32768)
        XCTAssertNil(OllamaClient.context(of: "qwen2.5:7b", in: loaded))
    }

    func testPlainHTTPRefusedByMacOSSaysSo() {
        let endpoint = OllamaEndpoint.parse("http://gpu.example:11434")!
        XCTAssertEqual(OllamaClient.mapped(URLError(.appTransportSecurityRequiresSecureConnection), endpoint: endpoint) as? OllamaError,
                       .insecureHTTP("http://gpu.example:11434"))
    }

    func testUnloadSendsKeepAliveZero() async throws {
        try await client().unload("qwen2.5:7b")
        FakeOllama.lock.lock()
        let body = FakeOllama.lastBody
        FakeOllama.lock.unlock()
        XCTAssertEqual(body["model"] as? String, "qwen2.5:7b")
        XCTAssertEqual(body["keep_alive"] as? Int, 0)
        XCTAssertEqual(body["stream"] as? Bool, false)
    }

    func testNothingListeningIsUnreachable() async {
        // Port 1 on this Mac: the connection is refused at once.
        let ollama = OllamaClient(endpoint: OllamaEndpoint.parse("127.0.0.1:1")!)
        do {
            _ = try await ollama.version()
            XCTFail("no error")
        } catch {
            XCTAssertEqual(error as? OllamaError, .unreachable("http://127.0.0.1:1"))
        }
    }

    func testCloudModelNamesAsOllamaReadsThem() {
        // modelref.parseSourceSuffix: the last `:` part is `cloud`, or ends in `-cloud`, in any case.
        for name in ["gpt-oss:120b-cloud", "glm-4.6:cloud", "x:CLOUD", "model:7b-Cloud", "kimi-k2:1t-cloud ", "deepseek:cloud"] {
            XCTAssertTrue(OllamaAPI.namesCloudModel(name), name)
        }
        for name in ["qwen2.5:7b", "cloud", "cloud-model", "my-cloud:latest", "x:local", "registry.example.com:5000/model",
                     "x:a/b-cloud", "x:cloudy"] {
            XCTAssertFalse(OllamaAPI.namesCloudModel(name), name)
        }
    }

    func testCloudModelsInTheList() throws {
        let models = try OllamaAPI.parseModels(Data(#"{"models":[{"name":"wrapped:latest","remote_model":"gpt-oss:120b","remote_host":"https://ollama.com:443","size":384},{"name":"qwen2.5:7b","size":1},{"name":"glm-4.6:cloud","size":0}]}"#.utf8))
        XCTAssertEqual(models.map(\.name), ["glm-4.6:cloud", "qwen2.5:7b", "wrapped:latest"])
        XCTAssertEqual(models.map(\.isCloud), [true, false, true])
        XCTAssertEqual(models.last?.remoteHost, "https://ollama.com:443")
    }

    func testACloudModelNeverGetsThePrompt() async {
        let ollama = client()
        // By its name: nothing is asked at all (the server would pass even a request for its details on to its cloud).
        let (_, named) = await reply(ollama, "gpt-oss:120b-cloud")
        XCTAssertEqual(named, .cloudModel("gpt-oss:120b-cloud"))
        XCTAssertEqual(askedPathsButPS, [])
        // Made from one: its details say so, and the chat is never asked.
        let (_, wrapped) = await reply(ollama, "wrapped")
        XCTAssertEqual(wrapped, .cloudModel("wrapped"))
        XCTAssertEqual(askedPathsButPS, ["/api/show"])
        // Asked for: sent, without the check.
        resetFake()
        let (allowed, error) = await reply(ollama, "gpt-oss:120b-cloud", allowCloud: true)
        XCTAssertNil(error)
        XCTAssertEqual(allowed, "こんにちは!")
        XCTAssertEqual(askedPaths.filter { $0 != "/api/ps" }, ["/api/chat"])
        // Ollama's cloud service as the server: refused before anything is sent.
        let (_, served) = await reply(OllamaClient(endpoint: OllamaEndpoint.parse("ollama.com")!), "qwen2.5:7b")
        XCTAssertEqual(served, .cloudServer("https://ollama.com:443"))
    }

    func testAReplyFromElsewhereStopsAndSaysThePromptWent() async {
        // Details that say nothing, a reply that says it comes from elsewhere: the prompt was sent by then; the reply
        // stops at its first line, unread, and the error says where the prompt went.
        let (text, sneaky) = await reply(client(), "sneaky")
        XCTAssertEqual(sneaky, .cloudReply(model: "sneaky", host: "https://ollama.com:443"))
        XCTAssertEqual(text, "")
        XCTAssertEqual(askedPathsButPS, ["/api/show", "/api/chat"])
        XCTAssertTrue(sneaky?.localizedDescription.contains("the prompt has left the server's computer") == true)
    }

    func testOnlyANewlineEndsALine() async {
        let (text, error) = await reply(client(), "nel")
        XCTAssertNil(error)
        XCTAssertEqual(text, "a\u{85}b\u{2028}c")
    }

    func testALineTooLongFailsAsItGrows() async throws {
        let ollama = client()
        ollama.lineLimit = 64
        let (_, error) = await reply(ollama, "long")
        XCTAssertEqual(error, .malformed("a line too long"))
        // A real server writing one line that never ends, the connection kept open: it fails as the line grows, not
        // when the connection ends.
        let server = try TinyHTTPServer { _, send in
            send(Data("HTTP/1.1 200 OK\r\nContent-Type: application/x-ndjson\r\nConnection: close\r\n\r\n".utf8))
            send(Data(String(repeating: "x", count: 200).utf8))
        }
        let port = try server.start()
        defer { server.stop() }
        let streaming = OllamaClient(endpoint: OllamaEndpoint.parse("127.0.0.1:\(port)")!)
        streaming.lineLimit = 64
        let start = Date()
        let (_, grown) = await reply(streaming, "m", allowCloud: true)
        XCTAssertEqual(grown, .malformed("a line too long"))
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    func testAServerThatNeverAnswersEndsAtTheDeadline() async throws {
        // A byte every 0.2 s: the connection is never idle long enough for its own timeout.
        let server = try TinyHTTPServer { _, send in
            send(Data("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nConnection: close\r\n\r\n".utf8))
            for step in 1...100 {
                DispatchQueue.global().asyncAfter(deadline: .now() + Double(step) * 0.2) { send(Data(" ".utf8)) }
            }
        }
        let port = try server.start()
        defer { server.stop() }
        let ollama = OllamaClient(endpoint: OllamaEndpoint.parse("127.0.0.1:\(port)")!)
        ollama.quickWithin = 1
        let start = Date()
        do {
            _ = try await ollama.version()
            XCTFail("no deadline")
        } catch {
            XCTAssertEqual(error as? OllamaError, .timedOut("http://127.0.0.1:\(port)"))
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 4)
        // Its details too, before a chat.
        let (_, checked) = await reply(ollama, "qwen2.5:7b")
        XCTAssertEqual(checked, .timedOut("http://127.0.0.1:\(port)"))
        XCTAssertLessThan(Date().timeIntervalSince(start), 8)
    }

    func testQuickQuestionsEndAtTheirDeadline() async {
        let start = Date()
        do {
            _ = try await OllamaClient.within(0.2, address: "http://slow:11434") {
                try await Task.sleep(nanoseconds: 10_000_000_000)
                return 1
            }
            XCTFail("no deadline")
        } catch {
            XCTAssertEqual(error as? OllamaError, .timedOut("http://slow:11434"))
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    func testARealRedirectIsNotFollowed() async throws {
        // Where a redirect would send the prompt: it must never be asked.
        let target = try TinyHTTPServer { _ in "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}" }
        let targetPort = try target.start()
        defer { target.stop() }
        let redirecting = try TinyHTTPServer { _ in
            "HTTP/1.1 307 Temporary Redirect\r\nLocation: http://127.0.0.1:\(targetPort)/api/chat\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        }
        let port = try redirecting.start()
        defer { redirecting.stop() }
        let ollama = OllamaClient(endpoint: OllamaEndpoint.parse("127.0.0.1:\(port)")!)
        do {
            _ = try await ollama.version()
            XCTFail("a redirect was followed")
        } catch {
            XCTAssertEqual(error as? OllamaError, .http(307))
        }
        // The chat's own request (the details' check skipped), then with the check (refused at the details).
        let (_, chat) = await reply(ollama, "qwen2.5:7b", allowCloud: true)
        XCTAssertEqual(chat, .http(307))
        let (_, checked) = await reply(ollama, "qwen2.5:7b")
        XCTAssertEqual(checked, .cannotCheck(model: "qwen2.5:7b", reason: "HTTP 307"))
        XCTAssertEqual(redirecting.hits, 3)
        XCTAssertEqual(target.hits, 0)
    }
}

/// A real HTTP server on 127.0.0.1 (a port of its own): every request, read to the end of its body, gets `response`
/// (given the request's number) and the connection closes; or `handle` answers as it likes, the connection open until
/// `stop()` (a server that trickles, or never ends its answer).
final class TinyHTTPServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "tiny-http")
    private let lock = NSLock()
    private var count = 0
    private let response: (Int) -> String
    private var handle: ((Int, @escaping @Sendable (Data) -> Void) -> Void)?
    private var open: [NWConnection] = []

    convenience init(handle: @escaping (Int, @escaping @Sendable (Data) -> Void) -> Void) throws {
        try self.init { _ in "" }
        self.handle = handle
    }

    var hits: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    init(response: @escaping (Int) -> String) throws {
        self.response = response
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    /// Listening: its port.
    func start() throws -> Int {
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.signal() }
        }
        listener.newConnectionHandler = { [self] connection in
            connection.start(queue: queue)
            read(connection, Data())
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 5) == .success, let port = listener.port?.rawValue else {
            throw URLError(.cannotConnectToHost)
        }
        return Int(port)
    }

    func stop() {
        listener.cancel()
        lock.lock()
        let connections = open
        open = []
        lock.unlock()
        connections.forEach { $0.cancel() }
    }

    private func read(_ connection: NWConnection, _ received: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, isComplete, error in
            var received = received
            if let data { received.append(data) }
            if let end = received.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: received[..<end.lowerBound], as: UTF8.self).lowercased()
                let length = head.components(separatedBy: "\r\n").first { $0.hasPrefix("content-length:") }
                    .flatMap { Int($0.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) } ?? 0
                if received.count - end.upperBound >= length {
                    lock.lock()
                    count += 1
                    let number = count
                    if handle != nil { open.append(connection) }
                    lock.unlock()
                    if let handle {
                        handle(number) { data in connection.send(content: data, completion: .contentProcessed { _ in }) }
                        return
                    }
                    connection.send(content: Data(response(number).utf8), completion: .contentProcessed { _ in connection.cancel() })
                    return
                }
            }
            if isComplete || error != nil { connection.cancel() } else { read(connection, received) }
        }
    }
}
