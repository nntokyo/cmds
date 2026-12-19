import CmdsCore
import Foundation

// `cmds llm …` (#1121): models on a local model server (Ollama) — which are installed and loaded, a chat with one,
// freeing its memory. Talks to the server directly (the app need not run): --host, else OLLAMA_HOST, else
// http://127.0.0.1:11434. docs/guide/local-models.md.
extension CLI {
    private static let hostDetails = """
        The server: --host (a host, host:port or URL), else OLLAMA_HOST as Ollama reads it, else 127.0.0.1:11434.
        Cloud models (a name ending in :cloud or -cloud, or made from one) are marked "cloud": their prompts go to
        Ollama's cloud service.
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
                throw CLIError(message: "\(error.localizedDescription). " + startHint(client.endpoint), code: .unavailable)
            }
            if ctx.json {
                ctx.printJSON(.object(["endpoint": .string(client.endpoint.url.absoluteString), "running": .bool(true),
                                       "local": .bool(client.endpoint.isLocal), "ollama_cloud": .bool(client.endpoint.isOllamaCloud),
                                       "version": .string(status.version), "models": .array(status.models.map(json)),
                                       "loaded": .array(status.loaded.map(json))]))
                return
            }
            print("Ollama \(status.version) at \(client.endpoint.url.absoluteString) (\(client.endpoint.whereLabel))")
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
        Command(name: "llm chat", usage: "llm chat <model> [prompt…] [--system TEXT] [--context TOKENS] [--keep-alive DURATION] [--think|--no-think] [--cloud] [--host URL]",
                summary: "Ask a local model and print its reply as it is written (the prompt from stdin and the arguments).",
                details: """
                    One question, one reply: no history. The prompt is what is piped in, then the words after the
                    model (after `--` too): `git diff | cmds llm chat qwen2.5:7b "Review this diff"` asks about the
                    diff with the question last. --system sets the instructions (the model's own otherwise);
                    --context the model's context in tokens (Ollama drops the start of a prompt longer than half of
                    it: cmds says so on stderr); --keep-alive how long it stays in memory after (5m, 1h, 300 seconds,
                    0 to unload at once; the server's default otherwise); --think / --no-think a thinking model's
                    reasoning (printed dimmed to stderr). A cloud model, or ollama.com as the server, is refused unless
                    --cloud: the prompt would go to Ollama's cloud service. On a terminal, control characters in the
                    reply are dropped. With --json, the reply (and the reasoning) and its figures as one object when
                    it is complete.
                    \(hostDetails)
                    """,
                options: ["host", "system", "keep-alive", "context"], flags: ["think", "no-think", "cloud"]) { ctx in
            guard let model = ctx.args.positionals.first, !model.isEmpty else {
                throw CLIError.usage("usage: cmds llm chat <model> [prompt…]")
            }
            let words = Array(ctx.args.positionals.dropFirst()) + (ctx.args.rest ?? [])
            let typed = words.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            let context = try ctx.args[option: "context"].map { text in
                guard let value = Int(text), OllamaAPI.contextRange.contains(value) else {
                    throw CLIError.usage("--context: tokens, \(OllamaAPI.contextRange.lowerBound) to \(OllamaAPI.contextRange.upperBound)")
                }
                return value
            }
            let prompt = chatPrompt(words: words, piped: readPipedInput(waitForever: typed.isEmpty))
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
            let keepAlive = keepAliveValue(ctx.args[option: "keep-alive"])
            let json = ctx.json
            let allowCloud = ctx.args.has("cloud")
            // On a terminal: control characters dropped (a model steered to set the title or the clipboard), and the
            // reasoning dimmed (escape codes would end up in a file otherwise).
            let outTerminal = isatty(FileHandle.standardOutput.fileDescriptor) != 0
            let errTerminal = isatty(FileHandle.standardError.fileDescriptor) != 0
            let conversation = messages
            let (reply, reasoning, stats) = try run {
                var reply = "", reasoning = ""
                var stats: OllamaChatStats?
                for try await event in client.chat(model: model, messages: conversation, keepAlive: keepAlive, think: think,
                                                   context: context, allowCloud: allowCloud) {
                    switch event {
                    case .text(let text):
                        reply += text
                        if !json { try FileHandle.standardOutput.write(contentsOf: Data((outTerminal ? forTerminal(text) : text).utf8)) }
                    case .thinking(let text):
                        if json {
                            reasoning += text
                        } else {
                            let shown = errTerminal ? "\u{1B}[2m" + forTerminal(text) + "\u{1B}[0m" : text
                            try FileHandle.standardError.write(contentsOf: Data(shown.utf8))
                        }
                    case .done(let figures):
                        stats = figures
                    }
                }
                return (reply, reasoning, stats)
            }
            if json {
                var object: [String: JSONValue] = ["model": .string(model), "reply": .string(reply)]
                if !reasoning.isEmpty { object["thinking"] = .string(reasoning) }
                if let stats {
                    object["reason"] = stats.reason.map(JSONValue.string) ?? .null
                    object["prompt_tokens"] = stats.promptTokens.map { .number(Double($0)) } ?? .null
                    object["reply_tokens"] = stats.replyTokens.map { .number(Double($0)) } ?? .null
                    object["seconds"] = stats.total.map(JSONValue.number) ?? .null
                    object["tokens_per_second"] = stats.tokensPerSecond.map(JSONValue.number) ?? .null
                    object["context_length"] = stats.contextLength.map { .number(Double($0)) } ?? .null
                    object["prompt_cut"] = .bool(stats.promptCut)
                }
                return ctx.printJSON(.object(object))
            }
            if !reply.hasSuffix("\n") { print("") }
            if let note = MCPServer.promptCutNote(stats, option: "--context") { printError(note) }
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
        return OllamaClient(endpoint: OllamaEndpoint.resolve(setting: nil, environment: ctx.environment))
    }

    /// How to get a server to answer at `endpoint`: on this Mac, start it; elsewhere, check that computer.
    static func startHint(_ endpoint: OllamaEndpoint) -> String {
        endpoint.isLocal ? "Start it with `ollama serve` (or open Ollama)."
            : "Check the address, and that Ollama runs on that computer and listens on the network (OLLAMA_HOST there)."
    }

    /// `work` run to its end, its errors as the CLI reports them (nothing listening: the app-unavailable code).
    private static func run<T>(_ work: @escaping @Sendable () async throws -> T) throws -> T {
        do {
            return try blocking(work)
        } catch OllamaError.unreachable(let address) {
            let endpoint = OllamaEndpoint.parse(address)
            throw CLIError(message: "No model server answers at \(address). " + (endpoint.map(startHint) ?? ""),
                           code: .unavailable)
        } catch let error as OllamaError {
            switch error {
            case .cloudModel, .cloudServer:
                throw CLIError.failure(error.localizedDescription + ". Add --cloud to send it there.")
            case .cannotCheck:
                throw CLIError.failure(error.localizedDescription + ". Add --cloud to send it anyway.")
            case .cloudReply:
                throw CLIError.failure(error.localizedDescription + ". Add --cloud to take replies from there.")
            default:
                throw CLIError.failure(error.localizedDescription)
            }
        } catch let error as CocoaError {
            // stdout or stderr closed (a pipe whose reader quit).
            throw CLIError.failure(error.localizedDescription)
        }
    }

    /// Async work from the CLI's synchronous commands (and the MCP server's tools). `stop` gets how to cancel the work
    /// while it is waited for (the MCP server's cancellations).
    static func blocking<T>(_ work: @escaping @Sendable () async throws -> T,
                            stop: ((@escaping @Sendable () -> Void) -> Void)? = nil) throws -> T {
        let box = BlockingResult<T>()
        let done = DispatchSemaphore(value: 0)
        let task = Task.detached {
            do { box.result = .success(try await work()) } catch { box.result = .failure(error) }
            done.signal()
        }
        stop?({ task.cancel() })
        done.wait()
        return try box.result!.get()
    }

    /// The prompt of `llm chat`: what was piped in, then its words after a blank line. The question last: Ollama drops
    /// the start of a prompt too long for the model's context, never its end.
    static func chatPrompt(words: [String], piped: String?) -> String {
        let typed = words.joined(separator: " ")
        guard let piped, !piped.isEmpty else { return typed }
        guard !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return piped }
        return (piped.hasSuffix("\n") ? piped : piped + "\n") + "\n" + typed
    }

    /// What is piped in: stdin when it is not a terminal, its bytes read as UTF-8 as well as they can be. With words
    /// given as well, only input that starts within 5 seconds: an input left open with nothing written to it (some
    /// shells an agent runs) is not waited for (stderr says so).
    private static func readPipedInput(waitForever: Bool) -> String? {
        let descriptor = FileHandle.standardInput.fileDescriptor
        guard isatty(descriptor) == 0 else { return nil }
        if !waitForever {
            // Readable: data, or the input's end.
            var request = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            guard poll(&request, 1, 5000) > 0 else {
                printError("nothing came on stdin within 5 seconds: only the words are sent (`cmds llm chat MODEL < file` for a file)")
                return nil
            }
        }
        let data = FileHandle.standardInput.readDataToEndOfFile()
        return data.isEmpty ? nil : String(decoding: data, as: UTF8.self)
    }

    /// Text for a terminal: control characters dropped (escape sequences that would set the window's title, the
    /// clipboard or links), except newlines and tabs.
    static func forTerminal(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: text.unicodeScalars.filter {
            $0 == "\n" || $0 == "\t" || $0.properties.generalCategory != .control
        })
        return String(scalars)
    }

    /// A keep-alive as Ollama reads it: a number alone is seconds (Ollama wants a unit in text: "300" → "300s").
    static func keepAliveValue(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        return Int(text) != nil ? text + "s" : text
    }

    private static func gigabytes(_ bytes: Int64) -> String {
        String(format: "%.1f GB", Double(bytes) / 1_000_000_000)
    }

    static func modelLine(_ model: OllamaModel) -> String {
        [model.name, model.isCloud ? "cloud" : gigabytes(model.size), model.parameterSize, model.quantization]
            .compactMap { $0 }.joined(separator: "  ")
    }

    static func loadedLine(_ model: OllamaLoadedModel) -> String {
        var parts = [model.name, gigabytes(model.size)]
        if model.sizeVRAM > 0 {
            // In Double: the server's numbers could overflow Int64 times 100.
            parts.append(model.sizeVRAM >= model.size ? "GPU" : "\(Int(Double(model.sizeVRAM) / Double(max(model.size, 1)) * 100))% GPU")
        }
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
                 "cloud": .bool(model.isCloud),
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
