import Foundation

/// Requests to a local model server (#1121; `Ollama` reads its answers): its version, the installed models, the ones in
/// memory, a streamed chat, unloading a model. Nothing is sent anywhere but `endpoint` (a redirect is refused, so a
/// prompt never follows one to another host); no cookies, no cache, no proxy. A chat is refused for a cloud model
/// unless asked for (`allowCloud`).
public final class OllamaClient: @unchecked Sendable {
    public let endpoint: OllamaEndpoint
    private let session: URLSession
    /// The session is this client's (not a test's): it is invalidated with the client.
    private let ownsSession: Bool

    /// Seconds a quick question (version, models) may wait for the server: one that is not there answers at once with
    /// a refused connection; one that hangs must not hold the console.
    public static let quickTimeout: TimeInterval = 3
    /// Seconds a quick question may take in all (a server trickling its answer a byte at a time).
    public static let quickLimit: TimeInterval = 10
    /// Bytes of an answer that is not streamed (a model list, a model's details): beyond it the answer is not the
    /// server's.
    public static let maxAnswerBytes = 16 * 1024 * 1024
    /// Seconds between two parts of a streamed reply before it is given up (loading a large model takes a while).
    public static let streamIdleTimeout: TimeInterval = 300
    /// Seconds a whole request may take, a reply included: a model writing in a loop or a server trickling bytes
    /// ends here.
    public static let requestLimit: TimeInterval = 30 * 60
    /// The longest line of a streamed reply (one JSON object): beyond it the answer is not the server's.
    public static let maxLineBytes = 4 * 1024 * 1024
    /// `maxLineBytes`, smaller in tests.
    var lineLimit = OllamaClient.maxLineBytes

    /// `session`: tests only.
    public init(endpoint: OllamaEndpoint = .default, session: URLSession? = nil) {
        self.endpoint = endpoint
        ownsSession = session == nil
        self.session = session ?? Self.makeSession()
    }

    deinit {
        // A session keeps its delegate (and its threads) until it is invalidated.
        if ownsSession { session.finishTasksAndInvalidate() }
    }

    /// `URLSession` for the server. Tests give theirs the same configuration (`configure`) and delegate.
    static func makeSession(configuration: URLSessionConfiguration = .ephemeral) -> URLSession {
        configure(configuration)
        return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    static func configure(_ configuration: URLSessionConfiguration) {
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = streamIdleTimeout
        configuration.timeoutIntervalForResource = requestLimit
        // No proxy for a server on this Mac (a system proxy would not reach 127.0.0.1).
        configuration.connectionProxyDictionary = [:]
    }

    /// A model server never redirects: the redirect's own answer is taken (an error), and a prompt in a request body
    /// is never sent on to the address it names.
    final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    /// `work`, or `OllamaError.timedOut` after `seconds` (the work cancelled).
    public static func within<T: Sendable>(_ seconds: TimeInterval, address: String,
                                           _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw OllamaError.timedOut(address)
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw CancellationError() }
            return first
        }
    }

    /// The server's version: it runs.
    public func version() async throws -> String {
        try OllamaAPI.parseVersion(try await get("api/version"))
    }

    /// The installed models, by name.
    public func models() async throws -> [OllamaModel] {
        try OllamaAPI.parseModels(try await get("api/tags"))
    }

    /// The models in memory now.
    public func loaded() async throws -> [OllamaLoadedModel] {
        try OllamaAPI.parseLoaded(try await get("api/ps"))
    }

    /// Frees the memory `model` takes now (the server loads it again when it is used).
    public func unload(_ model: String) async throws {
        var request = URLRequest(url: endpoint.url("api/generate"), timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["model": model, "keep_alive": 0, "stream": false])
        // An error can come with HTTP 200 too.
        if let message = OllamaAPI.errorMessage(try await send(request, within: 60)) { throw OllamaError.server(message) }
    }

    /// The prompt for `model` stays on the server's computer: the server is not Ollama's cloud service, and the model
    /// not a cloud model (by its name, before anything is sent; else by its details, `remote_host`). A model the
    /// server does not have is left to the chat, which says so.
    func checkRunsOnServer(_ model: String) async throws {
        if endpoint.isOllamaCloud { throw OllamaError.cloudServer(endpoint.url.absoluteString) }
        if OllamaAPI.namesCloudModel(model) { throw OllamaError.cloudModel(model) }
        var request = URLRequest(url: endpoint.url("api/show"), timeoutInterval: Self.quickLimit)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["model": model])
        let (status, data) = try await answer(request, within: 2 * Self.quickLimit)
        if status == 404 { return }
        guard (200..<300).contains(status) else {
            throw OllamaAPI.errorMessage(data).map(OllamaError.server) ?? OllamaError.http(status)
        }
        if try OllamaAPI.parseShowRunsElsewhere(data) { throw OllamaError.cloudModel(model) }
    }

    /// A reply from `model` to `messages`, as it is written. `keepAlive`: how long the model stays in memory after it
    /// ("5m", "0"; nil: the server's default). `think`: a thinking model's reasoning apart (nil: the model's default).
    /// `allowCloud`: a cloud model, or Ollama's cloud service as the server, may get the prompt (else refused before
    /// it is sent, `checkRunsOnServer`, and a reply that says it comes from elsewhere is stopped at its first line).
    /// Cancelling the stream's task stops the request. The request starts at once: iterate the stream (or let it go
    /// after iterating, which stops it). A reply that ends without the server's last line is an error, not a short reply.
    public func chat(model: String, messages: [OllamaMessage], keepAlive: String? = nil, think: Bool? = nil,
                     allowCloud: Bool = false) -> AsyncThrowingStream<OllamaChatEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    if !allowCloud { try await checkRunsOnServer(model) }
                    var request = URLRequest(url: endpoint.url("api/chat"), timeoutInterval: Self.streamIdleTimeout)
                    request.httpMethod = "POST"
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.httpBody = try OllamaAPI.chatBody(model: model, messages: messages, keepAlive: keepAlive, think: think)
                    let (bytes, response) = try await session.bytes(for: request)
                    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                        // The server's reason is in the body ({"error": …}).
                        var body = Data()
                        for try await byte in bytes {
                            body.append(byte)
                            if body.count > 64 * 1024 { break }
                        }
                        throw OllamaAPI.errorMessage(body).map(OllamaError.server) ?? OllamaError.http(http.statusCode)
                    }
                    var done = false
                    func take(_ line: Data) throws {
                        let (events, remote) = try OllamaAPI.parseChatLine(line)
                        if remote, !allowCloud { throw OllamaError.cloudModel(model) }
                        for event in events {
                            if case .done = event { done = true }
                            continuation.yield(event)
                        }
                    }
                    // Lines end at a newline byte only (not at U+0085 or U+2028 in the model's text), and one longer
                    // than the limit fails as it grows.
                    var line = Data()
                    for try await byte in bytes {
                        if byte == 0x0A {
                            try take(line)
                            line.removeAll(keepingCapacity: true)
                        } else {
                            guard line.count < lineLimit else { throw OllamaError.malformed("a line too long") }
                            line.append(byte)
                        }
                    }
                    if !line.isEmpty { try take(line) }
                    guard done else { throw OllamaError.interrupted(endpoint.url.absoluteString) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: Self.mapped(error, endpoint: endpoint))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Requests

    private func get(_ path: String) async throws -> Data {
        var request = URLRequest(url: endpoint.url(path), timeoutInterval: Self.quickTimeout)
        request.httpMethod = "GET"
        return try await send(request, within: Self.quickLimit)
    }

    /// A successful answer's body; the server's error otherwise.
    private func send(_ request: URLRequest, within seconds: TimeInterval) async throws -> Data {
        let (status, data) = try await answer(request, within: seconds)
        guard (200..<300).contains(status) else {
            throw OllamaAPI.errorMessage(data).map(OllamaError.server) ?? OllamaError.http(status)
        }
        return data
    }

    /// The status and body of an answer that is not streamed: at most `maxAnswerBytes`, in `seconds` at most.
    private func answer(_ request: URLRequest, within seconds: TimeInterval) async throws -> (Int, Data) {
        let session = session, address = endpoint.url.absoluteString
        do {
            return try await Self.within(seconds, address: address) {
                let (bytes, response) = try await session.bytes(for: request)
                guard let http = response as? HTTPURLResponse else { throw OllamaError.malformed("no HTTP answer") }
                var data = Data()
                for try await byte in bytes {
                    guard data.count < Self.maxAnswerBytes else { throw OllamaError.malformed("an answer too large") }
                    data.append(byte)
                }
                return (http.statusCode, data)
            }
        } catch {
            throw Self.mapped(error, endpoint: endpoint)
        }
    }

    /// A connection that could not be made is "nothing answers there"; a server that is there but slow, or a connection
    /// that ended early, says so; any other network failure in the system's words.
    static func mapped(_ error: Error, endpoint: OllamaEndpoint) -> Error {
        if error is OllamaError || error is CancellationError { return error }
        let address = endpoint.url.absoluteString
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cannotConnectToHost, .cannotFindHost, .notConnectedToInternet, .dnsLookupFailed:
                return OllamaError.unreachable(address)
            case .timedOut:
                return OllamaError.timedOut(address)
            case .networkConnectionLost:
                return OllamaError.interrupted(address)
            case .cancelled:
                return CancellationError()
            default:
                return OllamaError.network(urlError.localizedDescription)
            }
        }
        return error
    }
}
