import CmdsCore
import Foundation

// local_llm and local_llm_chat (#1121): models on a local model server (Ollama), straight from this server process.
extension MCPServer {
    /// Bytes (UTF-8) of a prompt and its system text a tool call may send.
    static let maxLocalPromptBytes = 1_000_000
    /// Characters of a reply a tool call returns, and of its reasoning apart, as browser_source by default: a model
    /// writing in a loop is stopped there.
    static let maxLocalReplyChars = 100_000
    /// Seconds a chat waits for its reply by default, and at most, as terminal_wait: the server answers one call at a
    /// time (a cancelled call stops at once).
    static let localChatDefault: TimeInterval = 120
    static let localChatMax: TimeInterval = 600

    static let localModelTools: [Tool] = [
        Tool(name: "local_llm",
             description: "The local model server (Ollama; OLLAMA_HOST, else this Mac) (#1121): its version, where it runs, the models installed (size, parameters, quantization; cloud models marked \"cloud\", which local_llm_chat refuses) and the ones in memory now, with the memory they take and when they unload. unload: a model's name to free its memory first (before a large build, when system_stats shows memory pressure).",
             properties: ["unload": string("A model's name: free the memory it takes (the server loads it again when it is next used).")]),
        Tool(name: "local_llm_chat",
             description: "Ask a model on the local model server (Ollama) one question and get its whole reply (#1121). The prompt goes only to the model server (this Mac, or the OLLAMA_HOST computer): use it for private data the user wants kept on their computers, or when the user asks for a local model's answer. Cloud models (names ending in :cloud or -cloud, or made from one) are refused. No history: put all the context into prompt, the question at its end (Ollama drops the start of a prompt longer than half the model's context: the result says when, and context sets a larger one). A large model may take a minute to load; when timeout runs out, the reply so far. keep_alive \"0\" frees its memory right after.",
             properties: [
                "model": string("A model's name from local_llm (e.g. qwen2.5:7b)."),
                "prompt": string("The question, with everything the model needs to answer it."),
                "system": string("Instructions replacing the model's own for this question."),
                "keep_alive": string("How long the model stays in memory after: 5m, 1h, 0 (default: the server's). Seconds as a number are taken too."),
                "think": .object(["type": "boolean", "description": "A thinking model reasons first (its reasoning is returned before the reply); false skips it."]),
                "context": .object(["type": "integer", "description": .string("The model's context in tokens (num_ctx, \(OllamaAPI.contextRange.lowerBound) to \(OllamaAPI.contextRange.upperBound)) for a long prompt; default: the model's. Another size loads the model again and takes more memory.")]),
                "timeout": .object(["type": "integer", "description": .string("Seconds to wait for the reply (default \(Int(localChatDefault)), at most \(Int(localChatMax))); then the reply so far, and the model stops.")]),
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
            let context = try Self.integer(arguments["context"], "context", in: OllamaAPI.contextRange)
            let timeout = try Self.integer(arguments["timeout"], "timeout", in: 1...Int(Self.localChatMax))
                .map(TimeInterval.init) ?? Self.localChatDefault
            let client = localModelClient()
            let conversation = messages
            // Kept as it comes: a call whose time runs out returns the reply so far.
            let reply = LocalReply(limit: localReplyLimit)
            var timedOut = false
            do {
                try localModelWork {
                    try await OllamaClient.within(timeout, address: client.endpoint.url.absoluteString, otherwise: LocalReply.TimeUp()) {
                        // Leaving the loop ends the stream, which stops the request (and the model).
                        for try await event in client.chat(model: model, messages: conversation, keepAlive: keepAlive,
                                                           think: think, context: context) where reply.take(event) {
                            return
                        }
                    }
                }
            } catch is LocalReply.TimeUp {
                timedOut = true
            }
            return [Self.text(reply.text(model: model, showReasoning: think != false,
                                         timedOut: timedOut ? Int(timeout) : nil))]
        default:
            return nil
        }
    }

    /// "qwen2.5:7b · 12 prompt tokens · 20 reply tokens · 1.1 s · 49.6 tokens/s", and why it stopped when it was cut.
    static func localFigures(model: String, _ stats: OllamaChatStats?) -> String {
        var parts = [model]
        if let tokens = stats?.promptTokens { parts.append("\(tokens) prompt tokens") }
        if let tokens = stats?.replyTokens { parts.append("\(tokens) reply tokens") }
        if let seconds = stats?.total { parts.append(String(format: "%.1f s", seconds)) }
        if let rate = stats?.tokensPerSecond { parts.append(String(format: "%.1f tokens/s", rate)) }
        if stats?.reason == "length" { parts.append("cut at the length limit") }
        return parts.joined(separator: " · ")
    }

    /// What to say when the prompt was cut to fit the model's context (`OllamaChatStats.promptCut`).
    static func promptCutNote(_ stats: OllamaChatStats?, option: String) -> String? {
        guard let stats, stats.promptCut, let read = stats.promptTokens, let context = stats.contextLength else { return nil }
        let larger = min(context * 4, OllamaAPI.contextRange.upperBound)
        return "The prompt was cut: Ollama gives a prompt at most half of the model's context (\(context) tokens), so the model read only its first 4 and last \(read - 4) tokens. Ask again with a larger \(option), such as \(larger)."
    }

    /// An integer argument within `range` (nil when not given).
    static func integer(_ value: JSONValue?, _ name: String, in range: ClosedRange<Int>) throws -> Int? {
        switch value {
        case nil, .null?: return nil
        case .number(let number)? where number.rounded() == number && Double(range.lowerBound)...Double(range.upperBound) ~= number:
            return Int(number)
        default: throw ToolError(message: "\(name): a whole number from \(range.lowerBound) to \(range.upperBound)")
        }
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

    /// The server's errors as the tool's: nothing listening says how to start it. A cancellation from the client (or
    /// the client going away) stops the work at once (`MCPInput`).
    private func localModelWork<T>(_ work: @escaping @Sendable () async throws -> T) throws -> T {
        defer { input?.stops(with: nil) }
        do {
            return try CLI.blocking(work) { [input] stop in input?.stops(with: stop) }
        } catch OllamaError.unreachable(let address) {
            let local = localModelClient().endpoint.isLocal
            throw ToolError(message: "No model server answers at \(address). " + (local
                ? "The user can start it with `ollama serve` or the Ollama app."
                : "Check that it runs on that computer and listens on the network (OLLAMA_HOST there)."))
        } catch let error as OllamaError {
            switch error {
            case .cloudModel, .cloudServer, .cannotCheck:
                throw ToolError(message: error.localizedDescription + ". local_llm_chat only asks models on the user's own computers: choose another model from local_llm.")
            case .cloudReply:
                throw ToolError(message: error.localizedDescription + ". Do not use this model with local_llm_chat; tell the user the prompt went to that host.")
            default:
                throw ToolError(message: error.localizedDescription)
            }
        }
    }
}

/// A local model's reply as it comes (local_llm_chat): the reply and the reasoning each up to `limit` characters (a
/// model writing in a loop stops at the reply's; reasoning beyond its own is left out, and the reply still comes),
/// and the end's figures. Read when the call ends, also early (its time ran out).
final class LocalReply: @unchecked Sendable {
    /// The call's time ran out.
    struct TimeUp: Error {}

    let limit: Int
    private let lock = NSLock()
    private var reply = "", reasoning = ""
    // Counted as it comes (counting the whole text again at every piece would grow with its square).
    private var replyCount = 0, reasoningCount = 0
    private var replyCut = false, reasoningCut = false
    private var stats: OllamaChatStats?

    init(limit: Int) {
        self.limit = limit
    }

    /// Takes `event`; true when the reply passed the limit (the call stops there).
    func take(_ event: OllamaChatEvent) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        switch event {
        case .text(let text):
            reply += text
            replyCount += text.count
            if replyCount > limit {
                replyCut = true
                return true
            }
        case .thinking(let text):
            guard !reasoningCut else { break }
            reasoning += text
            reasoningCount += text.count
            if reasoningCount > limit { reasoningCut = true }
        case .done(let figures):
            stats = figures
        }
        return false
    }

    /// The tool's text: the reasoning (when shown), the reply, why it stopped early, the figures. `timedOut`: the
    /// seconds after which the call stopped waiting.
    func text(model: String, showReasoning: Bool, timedOut: Int?) -> String {
        lock.lock()
        defer { lock.unlock() }
        var text = ""
        if showReasoning, !reasoning.isEmpty {
            text += "Reasoning:\n\(reasoning)"
            if reasoningCut { text += "\n(reasoning cut at \(limit) characters)" }
            text += "\n\nReply:\n"
        }
        text += reply.isEmpty ? (timedOut == nil ? "(no reply)" : "(no reply yet)") : reply
        if replyCut { text += "\n\n(stopped at \(limit) characters)" }
        if let timedOut {
            text += "\n\n(stopped after \(timedOut) s: the model was still " + (reply.isEmpty && reasoning.isEmpty
                ? "loading or reading the prompt" : "answering")
                + ". Ask again with a larger timeout, at most \(Int(MCPServer.localChatMax)), or a shorter question.)"
        }
        if let note = MCPServer.promptCutNote(stats, option: "context") { text += "\n\n(\(note))" }
        text += "\n\n(" + MCPServer.localFigures(model: model, stats) + ")"
        return text
    }
}
