import Foundation

/// Local models (#1121): what a model server on this Mac or the local network (Ollama) answers, read without the
/// network so tests can give recorded answers. `OllamaClient` asks it.
///
/// API: `GET /api/version`, `GET /api/tags` (installed models), `GET /api/ps` (models in memory), `POST /api/chat`
/// (streamed, one JSON object a line), `POST /api/generate` with `keep_alive: 0` (unload), `POST /api/show` (a model's
/// details: whether it runs elsewhere).
///
/// Cloud models: Ollama sends the prompts of some models to its cloud service (ollama.com) through the same local API —
/// any name whose tag is `cloud` or ends in `-cloud`, and models made from one (`remote_host` in their details). cmds
/// asks a model only after checking it is not one (`OllamaClient.chat`, `allowCloud`).

/// Where the model server listens: `http://127.0.0.1:11434` unless set otherwise, read as Ollama reads `OLLAMA_HOST`.
public struct OllamaEndpoint: Equatable, Sendable {
    public var url: URL

    public static let defaultPort = 11434
    public static let `default` = OllamaEndpoint(url: URL(string: "http://127.0.0.1:11434")!)

    public init(url: URL) {
        self.url = url
    }

    /// From a setting or `OLLAMA_HOST`, read as Ollama reads it (`envconfig.Host`, `ConnectableHost`): spaces and quotes
    /// around it trimmed; without a scheme it is http on port 11434 (`ollama.com` alone: https on 443), with `http://`
    /// port 80 and with `https://` 443 unless it gives one; a path is kept (a server behind a proxy at `/ollama`);
    /// `0.0.0.0` and `::`, listening everywhere, are reached at 127.0.0.1 and ::1; a host without a port may be an IPv6
    /// address without brackets. A query, fragment or credentials are dropped: not ours to send. nil for blank text,
    /// another scheme, or a host no URL can hold.
    public static func parse(_ text: String?) -> OllamaEndpoint? {
        guard let text else { return nil }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        var scheme = "http", hostPort = value, port = defaultPort
        if let separator = value.range(of: "://") {
            scheme = value[..<separator.lowerBound].lowercased()
            hostPort = String(value[separator.upperBound...])
            switch scheme {
            case "http": port = 80
            case "https": port = 443
            default: return nil
            }
        } else if value == "ollama.com" {
            scheme = "https"
            hostPort = "ollama.com:443"
        }
        // A query or fragment ends the address; a path follows its first slash.
        if let end = hostPort.firstIndex(where: { $0 == "?" || $0 == "#" }) { hostPort = String(hostPort[..<end]) }
        var path = ""
        if let slash = hostPort.firstIndex(of: "/") {
            path = String(hostPort[hostPort.index(after: slash)...])
            hostPort = String(hostPort[..<slash])
        }
        if let at = hostPort.lastIndex(of: "@") { hostPort = String(hostPort[hostPort.index(after: at)...]) }
        var host: String
        if let split = splitHostPort(hostPort) {
            host = split.host
            // As Ollama: a port that is not a number from 0 to 65535 is the default one.
            if let number = Int(split.port), (0...65535).contains(number) { port = number }
        } else if let address = ipAddress(hostPort.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))) {
            host = address
        } else {
            host = hostPort
        }
        // No host (`:11435`) is this Mac.
        if host.isEmpty { host = "127.0.0.1" }
        if let address = ipAddress(host) { host = address == "0.0.0.0" ? "127.0.0.1" : address == "::" ? "::1" : address }
        // An IPv6 address in brackets (a zone's `%` written `%25`).
        let urlHost = host.contains(":") ? "[" + host.replacingOccurrences(of: "%", with: "%25") + "]" : host
        var address = "\(scheme)://\(urlHost):\(port)"
        if !path.isEmpty {
            guard let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
            address += "/" + encoded
        }
        guard let url = URL(string: address, encodingInvalidCharacters: false), url.host?.isEmpty == false else { return nil }
        return OllamaEndpoint(url: url)
    }

    /// Go's `net.SplitHostPort`: `host:port` or `[host]:port` (the port may be empty); nil without a port, for an IPv6
    /// address without brackets, or with brackets out of place.
    private static func splitHostPort(_ text: String) -> (host: String, port: String)? {
        if text.hasPrefix("[") {
            guard let close = text.firstIndex(of: "]") else { return nil }
            let after = text[text.index(after: close)...]
            guard after.hasPrefix(":") else { return nil }
            let host = String(text[text.index(after: text.startIndex)..<close]), port = String(after.dropFirst())
            guard !host.contains("["), !port.contains(where: { "[]:".contains($0) }) else { return nil }
            return (host, port)
        }
        guard let colon = text.lastIndex(of: ":") else { return nil }
        let host = String(text[..<colon]), port = String(text[text.index(after: colon)...])
        guard !host.contains(where: { "[]:".contains($0) }), !port.contains(where: { "[]".contains($0) }) else { return nil }
        return (host, port)
    }

    /// An IPv4 or IPv6 address (without a zone) in its usual form; nil for anything else.
    private static func ipAddress(_ text: String) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        var v4 = in_addr()
        if inet_pton(AF_INET, text, &v4) == 1 {
            return inet_ntop(AF_INET, &v4, &buffer, socklen_t(buffer.count)).map { String(cString: $0) }
        }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, text, &v6) == 1 {
            return inet_ntop(AF_INET6, &v6, &buffer, socklen_t(buffer.count)).map { String(cString: $0) }
        }
        return nil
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

    /// Ollama's cloud service itself (ollama.com), not a server of yours: prompts sent there leave your computers.
    public var isOllamaCloud: Bool {
        guard var host = url.host?.lowercased() else { return false }
        if host.hasSuffix(".") { host.removeLast() }
        return host == "ollama.com" || host.hasSuffix(".ollama.com")
    }

    /// Where prompts go, in a few words: this Mac, another computer, or Ollama's cloud.
    public var whereLabel: String {
        isOllamaCloud ? "Ollama's cloud service" : isLocal ? "this Mac"
            : url.scheme == "https" ? "another computer" : "another computer, over plain HTTP"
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
    /// The cloud service a cloud model's prompts go to (`remote_host`); nil for a model that runs on the server.
    public var remoteHost: String?

    public init(name: String, size: Int64, modified: Date? = nil, family: String? = nil, parameterSize: String? = nil,
                quantization: String? = nil, remoteHost: String? = nil) {
        self.name = name
        self.size = size
        self.modified = modified
        self.family = family
        self.parameterSize = parameterSize
        self.quantization = quantization
        self.remoteHost = remoteHost
    }

    /// Runs in Ollama's cloud, not on the server: its prompts leave the server's computer.
    public var isCloud: Bool { remoteHost != nil || OllamaAPI.namesCloudModel(name) }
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
    /// The model's context in tokens as the server ran it (`/api/ps` while the reply was written; nil when it could not
    /// tell).
    public var contextLength: Int?

    public init(reason: String? = nil, promptTokens: Int? = nil, replyTokens: Int? = nil, total: Double? = nil,
                load: Double? = nil, generating: Double? = nil, contextLength: Int? = nil) {
        self.reason = reason
        self.promptTokens = promptTokens
        self.replyTokens = replyTokens
        self.total = total
        self.load = load
        self.generating = generating
        self.contextLength = contextLength
    }

    /// Reply tokens a second while generating.
    public var tokensPerSecond: Double? {
        guard let replyTokens, let generating, generating > 0 else { return nil }
        return Double(replyTokens) / generating
    }

    /// The model read only the end of the prompt: Ollama keeps at most half of the context (and 2 tokens) for a prompt,
    /// its first 4 tokens and its last ones, and drops the rest without a word (seen with Ollama 0.40: 7,940 tokens
    /// read as 514 in a context of 1,024). A prompt that reaches that limit was cut.
    public var promptCut: Bool {
        guard let promptTokens, let contextLength, contextLength > 0 else { return false }
        return promptTokens >= contextLength / 2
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
    /// The model runs in Ollama's cloud (a `…:cloud` name, a model made from one): the prompt would leave the server.
    case cloudModel(String)
    /// The server is Ollama's cloud service itself.
    case cloudServer(String)
    /// The model's reply came from another computer (`remote_host`): the server had already passed the prompt on.
    case cloudReply(model: String, host: String)
    /// The server did not say where the model runs (its details could not be read): the prompt is not sent.
    case cannotCheck(model: String, reason: String)
    /// macOS refused plain HTTP to that address (App Transport Security).
    case insecureHTTP(String)

    public var errorDescription: String? {
        switch self {
        case .unreachable(let address): "No model server answers at \(address)"
        case .timedOut(let address): "The model server at \(address) did not answer in time"
        case .interrupted(let address): "The connection to the model server at \(address) ended before its answer did"
        case .server(let message): message
        case .http(let status): "The model server answered HTTP \(status)"
        case .malformed(let what): "Unexpected answer from the model server: \(what)"
        case .network(let message): message
        case .cloudModel(let model):
            "\(model) is an Ollama cloud model: its prompts go to Ollama's cloud service, not to the model server's computer"
        case .cloudServer(let address): "\(address) is Ollama's cloud service, not a model server of yours"
        case .cloudReply(let model, let host):
            "\(model) answered from \(host): the model server passed the prompt on to it, so the prompt has left the server's computer. The reply was stopped"
        case .cannotCheck(let model, let reason):
            "The model server did not say where \(model) runs (\(reason)), so the prompt was not sent"
        case .insecureHTTP(let address): "macOS refused plain HTTP to \(address): use https, or the server's IP address"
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
                               quantization: nonEmpty(details?["quantization_level"]), remoteHost: remoteHost(model))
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

    /// A name Ollama sends to its cloud (`modelref.parseSourceSuffix`): its last `:` part is `cloud`, or ends in
    /// `-cloud` (`gpt-oss:120b-cloud`), in any case. `:local` and every other name run on the server.
    public static func namesCloudModel(_ name: String) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let colon = name.lastIndex(of: ":") else { return false }
        let tag = name[name.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
        if tag.lowercased() == "cloud" { return true }
        return !tag.contains("/") && tag.lowercased().hasSuffix("-cloud")
    }

    /// Whether `/api/show` says the model runs elsewhere (`remote_host`, `remote_model`).
    public static func parseShowRunsElsewhere(_ data: Data) throws -> Bool {
        guard let object = try json(data) else { throw OllamaError.malformed("no details") }
        return remoteHost(object) != nil
    }

    /// One line of a streamed reply: what it adds (nothing for an empty line); its `error` thrown.
    public static func parseChatLine(_ line: String) throws -> [OllamaChatEvent] {
        try parseChatLine(Data(line.utf8)).events
    }

    /// One line of a streamed reply, its bytes up to a newline (only a newline ends a line: a model's text may hold
    /// U+0085 or U+2028 as they are). `remote`: the host the server says a model elsewhere wrote it on (`remote_host`).
    static func parseChatLine(_ line: Data) throws -> (events: [OllamaChatEvent], remote: String?) {
        // Blank (spaces, the CR of a CRLF): nothing.
        guard line.contains(where: { ![0x20, 0x09, 0x0D].contains($0) }) else { return ([], nil) }
        guard let object = try json(line) else { throw OllamaError.malformed("not an object") }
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
        return (events, remoteHost(object))
    }

    /// The server's `{"error": "…"}` in a failed answer, if it gave one.
    public static func errorMessage(_ data: Data) -> String? {
        (try? json(data))?["error"] as? String
    }

    /// The body of `/api/chat`. `context`: the model's context in tokens (`num_ctx`; nil: the model's or the server's).
    public static func chatBody(model: String, messages: [OllamaMessage], keepAlive: String?, think: Bool?,
                                context: Int? = nil) throws -> Data {
        struct Options: Encodable {
            var num_ctx: Int
        }
        struct Body: Encodable {
            var model: String
            var messages: [OllamaMessage]
            var stream = true
            var keep_alive: String?
            var think: Bool?
            var options: Options?
        }
        return try JSONEncoder().encode(Body(model: model, messages: messages, keep_alive: keepAlive, think: think,
                                             options: context.map(Options.init)))
    }

    /// Contexts a chat may ask for (`num_ctx`): a larger one than the model's takes more memory, and loads it again.
    public static let contextRange = 256...2_097_152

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

    /// The host a model elsewhere answers from (`remote_host`; "remote" when only `remote_model` says so).
    private static func remoteHost(_ object: [String: Any]) -> String? {
        nonEmpty(object["remote_host"]) ?? nonEmpty(object["remote_model"]).map { _ in "remote" }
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
