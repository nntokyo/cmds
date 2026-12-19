import Foundation

/// Local models (#1121): what a model server on this Mac or the local network (Ollama) answers, read without the
/// network so tests can give recorded answers. `OllamaClient` asks it.
///
/// API: `GET /api/version`, `GET /api/tags` (installed models), `GET /api/ps` (models in memory), `POST /api/chat`
/// (streamed, one JSON object a line), `POST /api/generate` with `keep_alive: 0` (unload), `POST /api/show` (details).

/// Where the model server listens: `http://127.0.0.1:11434` unless set otherwise, read as Ollama reads `OLLAMA_HOST`
/// (a host, `host:port`, `:port`, an IPv6 address with or without brackets, or a URL; `0.0.0.0` and `::`, listening
/// everywhere, are reached at 127.0.0.1).
public struct OllamaEndpoint: Equatable, Sendable {
    public var url: URL

    public static let defaultPort = 11434
    public static let `default` = OllamaEndpoint(url: URL(string: "http://127.0.0.1:11434")!)

    public init(url: URL) {
        self.url = url
    }

    /// From a setting or `OLLAMA_HOST`; nil for blank or unreadable text.
    public static func parse(_ text: String?) -> OllamaEndpoint? {
        guard var text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        if !text.contains("://") {
            if !text.contains("["), text.filter({ $0 == ":" }).count > 1 {
                // `::1`, `fe80::1`: an IPv6 address without brackets (and so without a port).
                text = "[" + text + "]"
            } else if text.hasPrefix(":"), text.count > 1, text.dropFirst().allSatisfy(\.isNumber) {
                // `:11435`: this Mac at that port.
                text = "127.0.0.1" + text
            }
            text = "http://" + text
        }
        guard var components = URLComponents(string: text), let scheme = components.scheme?.lowercased(),
              ["http", "https"].contains(scheme), let host = components.host, !host.isEmpty else { return nil }
        components.scheme = scheme
        // Listening everywhere is reached on this Mac. Any other host is left as written (an IPv6 one keeps its brackets).
        if ["0.0.0.0", "::", "[::]"].contains(host) { components.host = "127.0.0.1" }
        if components.port == nil { components.port = scheme == "https" ? 443 : defaultPort }
        // Only the server's root: a path, query or credentials given with it are not ours to send.
        components.path = ""
        components.query = nil
        components.fragment = nil
        components.user = nil
        components.password = nil
        guard let url = components.url else { return nil }
        return OllamaEndpoint(url: url)
    }

    /// The endpoint cmds uses: the setting, else `OLLAMA_HOST`, else the default.
    public static func resolve(setting: String?, environment: [String: String] = ProcessInfo.processInfo.environment) -> OllamaEndpoint {
        parse(setting) ?? parse(environment["OLLAMA_HOST"]) ?? .default
    }

    /// On this Mac (prompts and replies never leave it): localhost, an IPv4 loopback address (127.x.y.z, four numbers;
    /// `127.example.com` is a name like any other), or ::1.
    public var isLocal: Bool {
        guard var host = url.host?.lowercased() else { return false }
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        if host == "localhost" || host == "::1" { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts[0] == "127" && parts.allSatisfy { UInt8($0) != nil }
    }

    func url(_ path: String) -> URL {
        url.appendingPathComponent(path)
    }
}

/// A model installed on the server (`/api/tags`).
public struct OllamaModel: Equatable, Sendable, Identifiable {
    public var id: String { name }
    /// `name:tag`, as `ollama run` takes it.
    public var name: String
    /// Bytes on disk.
    public var size: Int64
    public var modified: Date?
    public var family: String?
    /// "7.6B".
    public var parameterSize: String?
    /// "Q4_K_M".
    public var quantization: String?

    public init(name: String, size: Int64, modified: Date? = nil, family: String? = nil, parameterSize: String? = nil,
                quantization: String? = nil) {
        self.name = name
        self.size = size
        self.modified = modified
        self.family = family
        self.parameterSize = parameterSize
        self.quantization = quantization
    }
}

/// A model in memory now (`/api/ps`).
public struct OllamaLoadedModel: Equatable, Sendable, Identifiable {
    public var id: String { name }
    public var name: String
    /// Bytes of memory it takes, `sizeVRAM` of them on the GPU.
    public var size: Int64
    public var sizeVRAM: Int64
    /// When the server unloads it unless it is used again; nil when it stays loaded.
    public var expires: Date?
    public var contextLength: Int?

    public init(name: String, size: Int64, sizeVRAM: Int64 = 0, expires: Date? = nil, contextLength: Int? = nil) {
        self.name = name
        self.size = size
        self.sizeVRAM = sizeVRAM
        self.expires = expires
        self.contextLength = contextLength
    }
}

/// One message of a conversation with a model.
public struct OllamaMessage: Codable, Equatable, Sendable {
    public enum Role: String, Codable, Sendable {
        case system, user, assistant
    }

    public var role: Role
    public var content: String
    /// Images (base64 PNG or JPEG) for a model that reads them.
    public var images: [String]?

    public init(role: Role, content: String, images: [String]? = nil) {
        self.role = role
        self.content = content
        self.images = images
    }
}

/// What a streamed reply brings, line by line.
public enum OllamaChatEvent: Equatable, Sendable {
    /// More of the reply.
    case text(String)
    /// More of a thinking model's reasoning, before its reply.
    case thinking(String)
    /// The reply is complete.
    case done(OllamaChatStats)
}

/// The figures that end a reply.
public struct OllamaChatStats: Equatable, Sendable {
    /// "stop" (the model ended it), "length" (the limit of tokens), "load", "unload".
    public var reason: String?
    public var promptTokens: Int?
    public var replyTokens: Int?
    /// Seconds in all, and of them loading the model.
    public var total: Double?
    public var load: Double?
    /// Seconds generating the reply.
    public var generating: Double?

    public init(reason: String? = nil, promptTokens: Int? = nil, replyTokens: Int? = nil, total: Double? = nil,
                load: Double? = nil, generating: Double? = nil) {
        self.reason = reason
        self.promptTokens = promptTokens
        self.replyTokens = replyTokens
        self.total = total
        self.load = load
        self.generating = generating
    }

    /// Reply tokens a second while generating.
    public var tokensPerSecond: Double? {
        guard let replyTokens, let generating, generating > 0 else { return nil }
        return Double(replyTokens) / generating
    }
}

public enum OllamaError: Error, Equatable, LocalizedError {
    /// Nothing answers at the endpoint (the server is not running, or another address).
    case unreachable(String)
    /// The server is there but did not answer in time (a large model loading, a hung server).
    case timedOut(String)
    /// The connection ended before the answer did (the server stopped, ran out of memory, or a proxy cut it).
    case interrupted(String)
    /// The server's own error ("model 'x' not found").
    case server(String)
    case http(Int)
    case malformed(String)
    /// Another network failure (a certificate, TLS), as the system words it.
    case network(String)

    public var errorDescription: String? {
        switch self {
        case .unreachable(let address): "No model server answers at \(address)"
        case .timedOut(let address): "The model server at \(address) did not answer in time"
        case .interrupted(let address): "The connection to the model server at \(address) ended before its answer did"
        case .server(let message): message
        case .http(let status): "The model server answered HTTP \(status)"
        case .malformed(let what): "Unexpected answer from the model server: \(what)"
        case .network(let message): message
        }
    }
}

/// Reading the server's answers.
public enum OllamaAPI {
    public static func parseVersion(_ data: Data) throws -> String {
        guard let object = try json(data), let version = object["version"] as? String else {
            throw OllamaError.malformed("no version")
        }
        return version
    }

    public static func parseModels(_ data: Data) throws -> [OllamaModel] {
        guard let object = try json(data), let models = object["models"] as? [[String: Any]] else {
            throw OllamaError.malformed("no models")
        }
        return models.compactMap { model in
            guard let name = (model["name"] as? String) ?? (model["model"] as? String), !name.isEmpty else { return nil }
            let details = model["details"] as? [String: Any]
            return OllamaModel(name: name, size: int64(model["size"]) ?? 0, modified: date(model["modified_at"]),
                               family: nonEmpty(details?["family"]), parameterSize: nonEmpty(details?["parameter_size"]),
                               quantization: nonEmpty(details?["quantization_level"]))
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public static func parseLoaded(_ data: Data) throws -> [OllamaLoadedModel] {
        guard let object = try json(data), let models = object["models"] as? [[String: Any]] else {
            throw OllamaError.malformed("no models")
        }
        return models.compactMap { model in
            guard let name = (model["name"] as? String) ?? (model["model"] as? String), !name.isEmpty else { return nil }
            // A model kept loaded for good reports a time centuries ahead, or none (year 1, Go's zero time).
            let expires = date(model["expires_at"]).flatMap {
                $0.timeIntervalSince1970 > 0 && $0.timeIntervalSinceNow < 100 * 365 * 86400 ? $0 : nil
            }
            return OllamaLoadedModel(name: name, size: int64(model["size"]) ?? 0, sizeVRAM: int64(model["size_vram"]) ?? 0,
                                     expires: expires, contextLength: int64(model["context_length"]).map(Int.init))
        }
    }

    /// One line of a streamed reply: what it adds (nothing for an empty line); its `error` thrown.
    public static func parseChatLine(_ line: String) throws -> [OllamaChatEvent] {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        guard let object = try json(Data(trimmed.utf8)) else { throw OllamaError.malformed("not an object") }
        if let error = object["error"] as? String { throw OllamaError.server(error) }
        var events: [OllamaChatEvent] = []
        if let message = object["message"] as? [String: Any] {
            if let thinking = message["thinking"] as? String, !thinking.isEmpty { events.append(.thinking(thinking)) }
            if let content = message["content"] as? String, !content.isEmpty { events.append(.text(content)) }
        } else if let response = object["response"] as? String, !response.isEmpty {
            // `/api/generate` streams `response` instead.
            events.append(.text(response))
        }
        if object["done"] as? Bool == true {
            events.append(.done(OllamaChatStats(reason: nonEmpty(object["done_reason"]),
                                                promptTokens: int64(object["prompt_eval_count"]).map(Int.init),
                                                replyTokens: int64(object["eval_count"]).map(Int.init),
                                                total: seconds(object["total_duration"]), load: seconds(object["load_duration"]),
                                                generating: seconds(object["eval_duration"]))))
        }
        return events
    }

    /// The server's `{"error": "…"}` in a failed answer, if it gave one.
    public static func errorMessage(_ data: Data) -> String? {
        (try? json(data))?["error"] as? String
    }

    /// The body of `/api/chat`.
    public static func chatBody(model: String, messages: [OllamaMessage], keepAlive: String?, think: Bool?) throws -> Data {
        struct Body: Encodable {
            var model: String
            var messages: [OllamaMessage]
            var stream = true
            var keep_alive: String?
            var think: Bool?
        }
        return try JSONEncoder().encode(Body(model: model, messages: messages, keep_alive: keepAlive, think: think))
    }

    // MARK: Values

    private static func json(_ data: Data) throws -> [String: Any]? {
        do {
            return try JSONSerialization.jsonObject(with: data) as? [String: Any]
        } catch {
            throw OllamaError.malformed("not JSON")
        }
    }

    private static func int64(_ value: Any?) -> Int64? {
        switch value {
        // Not `true`/`false`, which come as numbers too.
        case let number as NSNumber where CFGetTypeID(number) != CFBooleanGetTypeID(): number.int64Value
        case let text as String: Int64(text)
        default: nil
        }
    }

    private static func nonEmpty(_ value: Any?) -> String? {
        (value as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Nanoseconds as seconds.
    private static func seconds(_ value: Any?) -> Double? {
        int64(value).map { Double($0) / 1_000_000_000 }
    }

    /// RFC 3339 with any number of fractional digits (the server writes nine) and an offset.
    static func date(_ value: Any?) -> Date? {
        guard var text = value as? String, !text.isEmpty else { return nil }
        // Fractions cut to milliseconds: the formatter reads at most three digits.
        if let dot = text.firstIndex(of: "."), let end = text[dot...].firstIndex(where: { !$0.isNumber && $0 != "." }) {
            let digits = text[text.index(after: dot)..<end]
            text.replaceSubrange(dot..<end, with: "." + String(digits.prefix(3)).padding(toLength: 3, withPad: "0", startingAt: 0))
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = text.contains(".") ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
        return formatter.date(from: text)
    }
}
