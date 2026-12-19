import CmdsCore
import Foundation

// `cmds llm …` (#1121): models on a local model server (Ollama) — which are installed and loaded, a chat with one,
// freeing its memory. Talks to the server directly (the app need not run): --host, else OLLAMA_HOST, else
// http://127.0.0.1:11434. docs/guide/local-models.md.
extension CLI {
    private static let hostDetails = """
        The server: --host (a host, host:port or URL), else OLLAMA_HOST as Ollama reads it, else 127.0.0.1:11434.
        """

    static let localModelCommands: [Command] = [
        Command(name: "llm", usage: "llm [--host URL]",
                summary: "Show the local model server (Ollama): its version, the models installed and the ones in memory.",
                details: hostDetails, options: ["host"]) { ctx in
            try ctx.args.expectPositionals(0...0, usage: "cmds llm [--host URL]")
            let client = try ollama(ctx)
            let status: (version: String, models: [OllamaModel], loaded: [OllamaLoadedModel])
            do {
                status = try blocking {
                    let version = try await client.version()
                    return (version, try await client.models(), try await client.loaded())
                }
            } catch let error as OllamaError {
                // Only nothing listening means it is not running; a slow or failing server is an error of its own.
                guard case .unreachable = error else { throw CLIError.failure(error.localizedDescription) }
                if ctx.json {
                    ctx.printJSON(.object(["endpoint": .string(client.endpoint.url.absoluteString), "running": .bool(false),
                                           "error": .string(error.localizedDescription)]))
                    return
                }
                throw CLIError(message: "\(error.localizedDescription). Start it with `ollama serve` (or open Ollama).",
                               code: .unavailable)
            }
            if ctx.json {
                ctx.printJSON(.object(["endpoint": .string(client.endpoint.url.absoluteString), "running": .bool(true),
                                       "version": .string(status.version), "models": .array(status.models.map(json)),
                                       "loaded": .array(status.loaded.map(json))]))
                return
            }
            print("Ollama \(status.version) at \(client.endpoint.url.absoluteString)")
            print("")
            print(status.loaded.isEmpty ? "In memory: none" : "In memory:")
            for model in status.loaded { print("  " + loadedLine(model)) }
            print("")
            print(status.models.isEmpty ? "Installed: none (`ollama pull <model>`)" : "Installed:")
            for model in status.models { print("  " + modelLine(model)) }
        },
        Command(name: "llm list", usage: "llm list [--host URL]",
                summary: "List the models installed on the local model server: name, size, parameters, quantization.",
                details: hostDetails, options: ["host"]) { ctx in
            try ctx.args.expectPositionals(0...0, usage: "cmds llm list [--host URL]")
            let client = try ollama(ctx)
            let models = try run { try await client.models() }
            if ctx.json { return ctx.printJSON(.array(models.map(json))) }
            if models.isEmpty { print("No models installed (`ollama pull <model>`).") }
            for model in models { print(modelLine(model)) }
        },
        Command(name: "llm ps", usage: "llm ps [--host URL]",
                summary: "List the models in the local model server's memory now, with the memory they take.",
                details: hostDetails, options: ["host"]) { ctx in
            try ctx.args.expectPositionals(0...0, usage: "cmds llm ps [--host URL]")
            let client = try ollama(ctx)
            let loaded = try run { try await client.loaded() }
            if ctx.json { return ctx.printJSON(.array(loaded.map(json))) }
            if loaded.isEmpty { print("No model in memory.") }
            for model in loaded { print(loadedLine(model)) }
        },
        Command(name: "llm chat", usage: "llm chat <model> [prompt…] [--system TEXT] [--keep-alive DURATION] [--think|--no-think] [--host URL]",
                summary: "Ask a local model and print its reply as it is written (the prompt from the arguments, else stdin).",
                details: """
                    One question, one reply: no history. --system sets the instructions (the model's own otherwise);
                    --keep-alive how long it stays in memory after (5m, 1h, 0 to unload at once; the server's default
                    otherwise); --think / --no-think a thinking model's reasoning (printed dimmed to stderr). With
                    --json, the reply and its figures as one object when it is complete.
                    \(hostDetails)
                    """,
                options: ["host", "system", "keep-alive"], flags: ["think", "no-think"]) { ctx in
            guard let model = ctx.args.positionals.first, !model.isEmpty else {
                throw CLIError.usage("usage: cmds llm chat <model> [prompt…]")
            }
            var prompt = ctx.args.positionals.dropFirst().joined(separator: " ")
            if prompt.isEmpty, let piped = readStandardInput() { prompt = piped }
            guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CLIError.usage("give the prompt as arguments or on stdin")
            }
            guard !(ctx.args.has("think") && ctx.args.has("no-think")) else {
                throw CLIError.usage("--think or --no-think, not both")
            }
            let think: Bool? = ctx.args.has("think") ? true : ctx.args.has("no-think") ? false : nil
            var messages: [OllamaMessage] = []
            if let system = ctx.args[option: "system"], !system.isEmpty { messages.append(OllamaMessage(role: .system, content: system)) }
            messages.append(OllamaMessage(role: .user, content: prompt))
            let client = try ollama(ctx)
            let keepAlive = ctx.args[option: "keep-alive"]
            let json = ctx.json
            // Reasoning dimmed only on a terminal (escape codes would end up in a file).
            let dim = isatty(FileHandle.standardError.fileDescriptor) != 0
            let conversation = messages
            let (reply, stats) = try run {
                var reply = ""
                var stats: OllamaChatStats?
                for try await event in client.chat(model: model, messages: conversation, keepAlive: keepAlive, think: think) {
                    switch event {
                    case .text(let text):
                        reply += text
                        if !json { try FileHandle.standardOutput.write(contentsOf: Data(text.utf8)) }
                    case .thinking(let text):
                        if !json {
                            try FileHandle.standardError.write(contentsOf: Data((dim ? "\u{1B}[2m" + text + "\u{1B}[0m" : text).utf8))
                        }
                    case .done(let figures):
                        stats = figures
                    }
                }
                return (reply, stats)
            }
            if json {
                var object: [String: JSONValue] = ["model": .string(model), "reply": .string(reply)]
                if let stats {
                    object["reason"] = stats.reason.map(JSONValue.string) ?? .null
                    object["prompt_tokens"] = stats.promptTokens.map { .number(Double($0)) } ?? .null
                    object["reply_tokens"] = stats.replyTokens.map { .number(Double($0)) } ?? .null
                    object["seconds"] = stats.total.map(JSONValue.number) ?? .null
                    object["tokens_per_second"] = stats.tokensPerSecond.map(JSONValue.number) ?? .null
                }
                return ctx.printJSON(.object(object))
            }
            if !reply.hasSuffix("\n") { print("") }
        },
        Command(name: "llm unload", usage: "llm unload <model> [--host URL]",
                summary: "Free the memory a local model takes now (the server loads it again when it is next used).",
                details: hostDetails, options: ["host"]) { ctx in
            try ctx.args.expectPositionals(1...1, usage: "cmds llm unload <model>")
            let model = ctx.args.positionals[0]
            let client = try ollama(ctx)
            try run { try await client.unload(model) }
            if ctx.json { return ctx.printJSON(.object(["unloaded": .string(model)])) }
            print("Unloaded \(model).")
        },
    ]

    // MARK: Helpers

    private static func ollama(_ ctx: Context) throws -> OllamaClient {
        if let host = ctx.args[option: "host"] {
            guard let endpoint = OllamaEndpoint.parse(host) else { throw CLIError.usage("--host: a host, host:port or http(s) URL") }
            return OllamaClient(endpoint: endpoint)
        }
        return OllamaClient(endpoint: OllamaEndpoint.resolve(setting: nil))
    }

    /// `work` run to its end, its errors as the CLI reports them (nothing listening: the app-unavailable code).
    private static func run<T>(_ work: @escaping @Sendable () async throws -> T) throws -> T {
        do {
            return try blocking(work)
        } catch OllamaError.unreachable(let address) {
            throw CLIError(message: "No model server answers at \(address). Start it with `ollama serve` (or open Ollama).",
                           code: .unavailable)
        } catch let error as OllamaError {
            throw CLIError.failure(error.localizedDescription)
        } catch let error as CocoaError {
            // stdout or stderr closed (a pipe whose reader quit).
            throw CLIError.failure(error.localizedDescription)
        }
    }

    /// Async work from the CLI's synchronous commands (and the MCP server's tools).
    static func blocking<T>(_ work: @escaping @Sendable () async throws -> T) throws -> T {
        let box = BlockingResult<T>()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            do { box.result = .success(try await work()) } catch { box.result = .failure(error) }
            done.signal()
        }
        done.wait()
        return try box.result!.get()
    }

    private static func readStandardInput() -> String? {
        guard isatty(FileHandle.standardInput.fileDescriptor) == 0 else { return nil }
        let data = FileHandle.standardInput.readDataToEndOfFile()
        return String(data: data, encoding: .utf8)
    }

    private static func gigabytes(_ bytes: Int64) -> String {
        String(format: "%.1f GB", Double(bytes) / 1_000_000_000)
    }

    static func modelLine(_ model: OllamaModel) -> String {
        [model.name, gigabytes(model.size), model.parameterSize, model.quantization].compactMap { $0 }.joined(separator: "  ")
    }

    static func loadedLine(_ model: OllamaLoadedModel) -> String {
        var parts = [model.name, gigabytes(model.size)]
        if model.sizeVRAM > 0 { parts.append(model.sizeVRAM >= model.size ? "GPU" : "\(model.sizeVRAM * 100 / max(model.size, 1))% GPU") }
        if let context = model.contextLength { parts.append("context \(context)") }
        if let expires = model.expires {
            let minutes = Int(max(0, expires.timeIntervalSinceNow) / 60)
            parts.append(minutes > 0 ? "unloads in \(minutes) min" : "unloads now")
        } else {
            parts.append("stays loaded")
        }
        return parts.joined(separator: "  ")
    }

    private static func json(_ model: OllamaModel) -> JSONValue {
        .object(["name": .string(model.name), "size": .number(Double(model.size)),
                 "family": model.family.map(JSONValue.string) ?? .null,
                 "parameters": model.parameterSize.map(JSONValue.string) ?? .null,
                 "quantization": model.quantization.map(JSONValue.string) ?? .null,
                 "modified": model.modified.map { .string(ISO8601DateFormatter().string(from: $0)) } ?? .null])
    }

    private static func json(_ model: OllamaLoadedModel) -> JSONValue {
        .object(["name": .string(model.name), "size": .number(Double(model.size)), "size_vram": .number(Double(model.sizeVRAM)),
                 "context_length": model.contextLength.map { .number(Double($0)) } ?? .null,
                 "expires": model.expires.map { .string(ISO8601DateFormatter().string(from: $0)) } ?? .null])
    }
}

/// The result of async work a synchronous command waits for (written once, before the semaphore is signalled).
private final class BlockingResult<T>: @unchecked Sendable {
    var result: Result<T, Error>?
}
