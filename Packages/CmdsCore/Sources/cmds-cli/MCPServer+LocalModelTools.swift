import CmdsCore
import Foundation

// local_llm and local_llm_chat (#1121): models on a local model server (Ollama), straight from this server process.
extension MCPServer {
    /// Bytes (UTF-8) of a prompt and its system text a tool call may send.
    static let maxLocalPromptBytes = 1_000_000
    /// Characters of a reply (and of its reasoning) a tool call returns, as browser_source by default: a model writing
    /// in a loop is stopped there.
    static let maxLocalReplyChars = 100_000
    /// Seconds a chat may take in all, as terminal_wait at most: the server reads one call at a time.
    static let localChatLimit: TimeInterval = 600

    static let localModelTools: [Tool] = [
        Tool(name: "local_llm",
             description: "The local model server (Ollama; OLLAMA_HOST, else this Mac) (#1121): its version, where it runs, the models installed (size, parameters, quantization; cloud models marked \"cloud\", which local_llm_chat refuses) and the ones in memory now, with the memory they take and when they unload. unload: a model's name to free its memory first (before a large build, when system_stats shows memory pressure).",
             properties: ["unload": string("A model's name: free the memory it takes (the server loads it again when it is next used).")]),
        Tool(name: "local_llm_chat",
             description: "Ask a model on the local model server (Ollama) one question and get its whole reply (#1121). The prompt never leaves this Mac (or the OLLAMA_HOST computer): use it for private data the user wants kept local, or when the user asks for a local model's answer. Cloud models (names ending in :cloud or -cloud, or made from one) are refused. No history: put all the context into prompt. A large model may take a minute to load; a call ends after 10 minutes. keep_alive \"0\" frees its memory right after.",
             properties: [
                "model": string("A model's name from local_llm (e.g. qwen2.5:7b)."),
                "prompt": string("The question, with everything the model needs to answer it."),
                "system": string("Instructions replacing the model's own for this question."),
                "keep_alive": string("How long the model stays in memory after: 5m, 1h, 0 (default: the server's). Seconds as a number are taken too."),
                "think": .object(["type": "boolean", "description": "A thinking model reasons first (its reasoning is returned before the reply); false skips it."]),
             ],
             required: ["model", "prompt"]),
    ]

    func runLocalModelTool(_ name: String, _ arguments: JSONValue) throws -> [JSONValue]? {
        switch name {
        case "local_llm":
            let client = localModelClient()
            var lines: [String] = []
            if let model = nonEmpty(arguments["unload"]?.stringValue) {
                try localModelWork { try await client.unload(model) }
                lines.append("Unloaded \(model).")
            }
            let (version, models, loaded) = try localModelWork {
                (try await client.version(), try await client.models(), try await client.loaded())
            }
            lines.append("Ollama \(version) at \(client.endpoint.url.absoluteString) (\(client.endpoint.whereLabel))")
            lines.append(loaded.isEmpty ? "In memory: none" : "In memory:")
            lines += loaded.map { "  " + CLI.loadedLine($0) }
            lines.append(models.isEmpty ? "Installed: none (`ollama pull <model>` in a terminal)" : "Installed:")
            lines += models.map { "  " + CLI.modelLine($0) }
            return [Self.text(lines.joined(separator: "\n"))]
        case "local_llm_chat":
            let model = try argument(arguments, "model")
            let prompt = try argument(arguments, "prompt")
            let system = nonEmpty(arguments["system"]?.stringValue)
            // Bytes, not characters (a letter with megabytes of combining marks is one character).
            guard prompt.utf8.count + (system?.utf8.count ?? 0) <= Self.maxLocalPromptBytes else {
                throw ToolError(message: "prompt and system: at most \(Self.maxLocalPromptBytes / 1_000_000) MB")
            }
            var messages: [OllamaMessage] = []
            if let system { messages.append(OllamaMessage(role: .system, content: system)) }
            messages.append(OllamaMessage(role: .user, content: prompt))
            let keepAlive = try Self.keepAlive(arguments["keep_alive"])
            let think: Bool?
            switch arguments["think"] {
            case nil, .null?: think = nil
            case .bool(let value)?: think = value
            default: throw ToolError(message: "think: true or false")
            }
            let client = localModelClient()
            let limit = Self.maxLocalReplyChars
            let address = client.endpoint.url.absoluteString
            let conversation = messages
            let (reply, reasoning, stats, cut) = try localModelWork {
                try await OllamaClient.within(Self.localChatLimit, address: address) {
                    var reply = "", reasoning = ""
                    // Counted as it comes (counting the whole text again at every piece would grow with its square).
                    var count = 0
                    var stats: OllamaChatStats?
                    // Leaving the loop ends the stream, which stops the request.
                    for try await event in client.chat(model: model, messages: conversation, keepAlive: keepAlive, think: think) {
                        switch event {
                        case .text(let text):
                            reply += text
                            count += text.count
                        case .thinking(let text):
                            reasoning += text
                            count += text.count
                        case .done(let figures): stats = figures
                        }
                        if count > limit { return (reply, reasoning, stats, true) }
                    }
                    return (reply, reasoning, stats, false)
                }
            }
            var text = ""
            // A thinking model's reasoning unless it was turned off.
            if think != false, !reasoning.isEmpty { text += "Reasoning:\n\(reasoning)\n\nReply:\n" }
            text += reply.isEmpty ? "(no reply)" : reply
            if cut { text += "\n\n(stopped at \(limit) characters)" }
            text += "\n\n(" + Self.localFigures(model: model, stats) + ")"
            return [Self.text(text)]
        default:
            return nil
        }
    }

    /// "qwen2.5:7b · 20 tokens · 1.1 s · 49.6 tokens/s", and why it stopped when it was cut.
    static func localFigures(model: String, _ stats: OllamaChatStats?) -> String {
        var parts = [model]
        if let tokens = stats?.replyTokens { parts.append("\(tokens) tokens") }
        if let seconds = stats?.total { parts.append(String(format: "%.1f s", seconds)) }
        if let rate = stats?.tokensPerSecond { parts.append(String(format: "%.1f tokens/s", rate)) }
        if stats?.reason == "length" { parts.append("cut at the length limit") }
        return parts.joined(separator: " · ")
    }

    /// `keep_alive` as Ollama reads it: a duration in text ("5m", "0"; a number alone in text is seconds), or seconds as
    /// a number.
    static func keepAlive(_ value: JSONValue?) throws -> String? {
        switch value {
        case nil, .null?: return nil
        case .string(let text)?: return CLI.keepAliveValue(text)
        case .number(let seconds)? where seconds.isFinite && abs(seconds) < 1e9: return "\(Int(seconds))s"
        default: throw ToolError(message: "keep_alive: a duration such as 5m or 0, or seconds as a number")
        }
    }

    /// The server's errors as the tool's: nothing listening says how to start it.
    private func localModelWork<T>(_ work: @escaping @Sendable () async throws -> T) throws -> T {
        do {
            return try CLI.blocking(work)
        } catch OllamaError.unreachable(let address) {
            throw ToolError(message: "No model server answers at \(address). The user can start it with `ollama serve` or the Ollama app.")
        } catch let error as OllamaError {
            switch error {
            case .cloudModel, .cloudServer:
                throw ToolError(message: error.localizedDescription + ". local_llm_chat only asks models on the user's own computers: choose another model from local_llm.")
            default:
                throw ToolError(message: error.localizedDescription)
            }
        }
    }
}
