import Foundation

/// Requests to a local model server (#1121; `Ollama` reads its answers): its version, the installed models, the ones in
/// memory, a streamed chat, unloading a model. Nothing is sent anywhere but `endpoint`; no cookies, no cache.
public final class OllamaClient: @unchecked Sendable {
    public let endpoint: OllamaEndpoint
    private let session: URLSession

    /// Seconds a quick question (version, models) may take: a server that is not there answers at once with a
    /// refused connection; one that hangs must not hold the console.
    public static let quickTimeout: TimeInterval = 3
    /// Seconds between two parts of a streamed reply before it is given up (loading a large model takes a while).
    public static let streamIdleTimeout: TimeInterval = 300

    /// `session`: tests only.
    public init(endpoint: OllamaEndpoint = .default, session: URLSession? = nil) {
        self.endpoint = endpoint
        self.session = session ?? Self.makeSession()
    }

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = streamIdleTimeout
        // No proxy for a server on this Mac (a system proxy would not reach 127.0.0.1).
        configuration.connectionProxyDictionary = [:]
        return URLSession(configuration: configuration)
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
        request.httpBody = try JSONSerialization.data(withJSONObject: ["model": model, "keep_alive": 0])
        _ = try await send(request)
    }

    /// A reply from `model` to `messages`, as it is written. `keepAlive`: how long the model stays in memory after it
    /// ("5m", "0"; nil: the server's default). `think`: a thinking model's reasoning apart (nil: the model's default).
    /// Cancelling the stream's task stops the request.
    public func chat(model: String, messages: [OllamaMessage], keepAlive: String? = nil,
                     think: Bool? = nil) -> AsyncThrowingStream<OllamaChatEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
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
                    for try await line in bytes.lines {
                        for event in try OllamaAPI.parseChatLine(line) { continuation.yield(event) }
                    }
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
        return try await send(request)
    }

    private func send(_ request: URLRequest) async throws -> Data {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw OllamaError.malformed("no HTTP answer") }
            guard (200..<300).contains(http.statusCode) else {
                throw OllamaAPI.errorMessage(data).map(OllamaError.server) ?? OllamaError.http(http.statusCode)
            }
            return data
        } catch {
            throw Self.mapped(error, endpoint: endpoint)
        }
    }

    /// A connection that could not be made is "nothing answers there"; the rest as it came.
    static func mapped(_ error: Error, endpoint: OllamaEndpoint) -> Error {
        if error is OllamaError || error is CancellationError { return error }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .notConnectedToInternet, .timedOut,
                 .dnsLookupFailed:
                return OllamaError.unreachable(endpoint.url.absoluteString)
            case .cancelled:
                return CancellationError()
            default:
                return error
            }
        }
        return error
    }
}
