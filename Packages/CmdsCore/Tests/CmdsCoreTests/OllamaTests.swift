@testable import CmdsCore
import XCTest

/// A model server behind URLSession (http://fake-ollama:11434): version, installed and loaded models, a streamed chat
/// sent in small pieces (lines cut anywhere), a missing model, unloading.
final class FakeOllama: URLProtocol {
    nonisolated(unsafe) static var lastBody: [String: Any] = [:]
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
        Self.lastBody = json
        Self.lock.unlock()
        func reply(_ status: Int, _ pieces: [Data]) {
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                                                  headerFields: ["Content-Type": "application/json"])!,
                                cacheStoragePolicy: .notAllowed)
            for piece in pieces { client?.urlProtocol(self, didLoad: piece) }
            client?.urlProtocolDidFinishLoading(self)
        }
        switch (request.httpMethod ?? "GET", url.path) {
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
        FakeOllama.lock.lock()
        FakeOllama.lastBody = [:]
        FakeOllama.lock.unlock()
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
        XCTAssertEqual(OllamaEndpoint.parse("::")?.url.absoluteString, "http://127.0.0.1:11434")
        XCTAssertEqual(OllamaEndpoint.parse("[::]:11435")?.url.absoluteString, "http://127.0.0.1:11435")
        XCTAssertEqual(OllamaEndpoint.parse("http://[::]:11434")?.url.absoluteString, "http://127.0.0.1:11434")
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
        XCTAssertEqual(OllamaEndpoint.parse("127.0.0.1")?.url.absoluteString, "http://127.0.0.1:11434")
        XCTAssertEqual(OllamaEndpoint.parse("0.0.0.0:11435")?.url.absoluteString, "http://127.0.0.1:11435")
        XCTAssertEqual(OllamaEndpoint.parse("http://studio.local:11434/api?x=1")?.url.absoluteString, "http://studio.local:11434")
        XCTAssertEqual(OllamaEndpoint.parse("https://models.example.org")?.url.absoluteString, "https://models.example.org:443")
        XCTAssertEqual(OllamaEndpoint.parse("http://user:secret@10.0.0.5")?.url.absoluteString, "http://10.0.0.5:11434")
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
        do {
            for try await _ in client().chat(model: "missing", messages: [OllamaMessage(role: .user, content: "hi")]) {}
            XCTFail("no error")
        } catch {
            XCTAssertEqual(error as? OllamaError, .server(#"model "missing" not found, try pulling it first"#))
        }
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
}
