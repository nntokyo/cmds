import CmdsCore
import Foundation
import FoundationModels

// ask_on_device: Apple's on-device model reads a file, and only its short answer enters the agent's context. Offered only
// where the model answers.

/// Apple's on-device model as the tool uses it (tests replace it).
struct OnDeviceModelAccess: Sendable {
    /// A text too long for the model's context.
    struct TooLong: Error {}

    /// The model can be asked now (Apple Intelligence on, its model downloaded).
    var isReady: @Sendable () -> Bool
    var countTokens: @Sendable (_ text: String) async throws -> Int
    /// One question in a session of its own.
    var answer: @Sendable (_ instructions: String, _ prompt: String) async throws -> String

    /// macOS' own; nil before macOS 26.4, which cannot count tokens.
    static let system: OnDeviceModelAccess? = {
        guard #available(macOS 26.4, *) else { return nil }
        return OnDeviceModelAccess(
            isReady: {
                if case .available = SystemLanguageModel.default.availability { return true }
                return false
            },
            countTokens: { try await SystemLanguageModel.default.tokenCount(for: $0) },
            answer: { instructions, prompt in
                let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: instructions)
                do {
                    return try await session.respond(to: prompt, options: GenerationOptions(sampling: .greedy)).content
                } catch LanguageModelSession.GenerationError.exceededContextWindowSize {
                    throw TooLong()
                } catch where Mirror(reflecting: error).children.first?.label == "contextSizeExceeded" {
                    // LanguageModelError, which macOS 27 throws instead: by its case's name, as the SDK of Xcode 26 lacks it.
                    throw TooLong()
                }
            })
    }()
}

extension MCPServer {
    static let onDeviceTool = Tool(
        name: "ask_on_device",
        description: "Ask Apple's on-device model about a text file and get only its short answer, so the file does not fill your context. Free, and nothing leaves the Mac. For the gist of a long document or log, or a simple question about it. It is a small model that can miss things: for errors in a build or test use `cmds run`, for exact words search the file, and read code you will change yourself. Up to about \(OnDeviceModel.maxTokens) tokens a call; 3 to 30 s.",
        properties: ["path": string("Text file in your working folder, or a log of `cmds run`."),
                     "request": string("What to answer or summarize, in one or two sentences."),
                     "lines": string("Only these lines, e.g. 120-400. Default: the whole file.")],
        required: ["path", "request"])

    static let onDeviceInstructions = """
        For the gist of a long document or log, or a simple question about one, use ask_on_device rather than reading it \
        all: a model on this Mac reads it, and only its short answer uses your tokens.
        """

    /// Asked again each time: the user can turn Apple Intelligence on or off meanwhile.
    func onDeviceReady() -> Bool { insideCmds && onDeviceModel?.isReady() == true }

    func runOnDeviceTool(_ name: String, _ arguments: JSONValue) throws -> [JSONValue]? {
        guard name == Self.onDeviceTool.name else { return nil }
        guard let request = nonEmpty(arguments["request"]?.stringValue), let given = nonEmpty(arguments["path"]?.stringValue) else {
            throw ToolError(message: "path and request are needed")
        }
        guard request.count <= OnDeviceModel.maxRequestCharacters else {
            throw ToolError(message: "request: at most \(OnDeviceModel.maxRequestCharacters) characters")
        }
        guard let model = onDeviceModel, onDeviceReady() else {
            throw ToolError(message: "Apple's on-device model cannot be used now (Apple Intelligence is off, or its model is not downloaded). Read the file yourself.")
        }
        let file = try onDeviceText(given)
        let all = file.text.components(separatedBy: "\n")
        var piece = OnDeviceModel.Piece(first: 1, last: all.count, text: file.text)
        if let wanted = nonEmpty(arguments["lines"]?.stringValue) {
            guard let range = OnDeviceModel.lines(wanted, count: all.count) else {
                throw ToolError(message: "lines: such as 120-400; the file has \(all.count) lines")
            }
            piece = .init(first: range.lowerBound, last: range.upperBound,
                          text: all[(range.lowerBound - 1)...(range.upperBound - 1)].joined(separator: "\n"))
        }

        let deadline = Date().addingTimeInterval(onDeviceTimeout)
        let tokens: Int
        do {
            let text = piece.text
            tokens = try onDeviceWork(onDeviceTimeout) { try await model.countTokens(text) }
        } catch {
            throw ToolError(message: "Apple's on-device model could not count the text: \(error.localizedDescription)")
        }
        guard tokens <= OnDeviceModel.maxTokens else {
            throw ToolError(message: "These \(piece.last - piece.first + 1) lines are about \(tokens) tokens; at most \(OnDeviceModel.maxTokens) a call. Name fewer lines, or search the file first.")
        }

        var waiting = OnDeviceModel.split(piece, into: OnDeviceModel.pieceCount(tokens: tokens))
        var answers: [(piece: OnDeviceModel.Piece, reply: String)] = []
        // Ends: a piece that is too long is halved, but no more pieces are made than twice the most a call has.
        var made = waiting.count
        while let next = waiting.first {
            let left = deadline.timeIntervalSinceNow
            guard left > 1 else { break }
            let prompt = OnDeviceModel.prompt(text: next.text, request: request)
            do {
                let reply = try onDeviceWork(left) { try await model.answer(OnDeviceModel.instructions, prompt) }
                waiting.removeFirst()
                answers.append((next, reply))
            } catch is OnDeviceTimeUp {
                break
            } catch {
                let halves = OnDeviceModel.split(next, into: 2)
                guard error is OnDeviceModelAccess.TooLong, halves.count == 2, made < OnDeviceModel.maxPieces * 2 else {
                    let reason = error is OnDeviceModelAccess.TooLong ? "a line is too long for it" : error.localizedDescription
                    throw ToolError(message: "Apple's on-device model did not answer: \(reason). Read the file yourself.")
                }
                made += 1
                waiting.replaceSubrange(0..<1, with: halves)
            }
        }
        guard !answers.isEmpty else {
            throw ToolError(message: "Apple's on-device model did not answer within \(Int(onDeviceTimeout)) s. Read the file yourself.")
        }
        return [Self.text(OnDeviceModel.report(name: file.name, answers: answers, tokens: tokens,
                                               unread: waiting.first.map { $0.first...piece.last }))]
    }

    /// The text of a file the tool may read (`OnDeviceModel.refusal`).
    private func onDeviceText(_ given: String) throws -> (name: String, text: String) {
        let folder = issueDirectory()
        let url = URL(fileURLWithPath: (given as NSString).expandingTildeInPath, relativeTo: URL(fileURLWithPath: folder, isDirectory: true))
        func real(_ path: String) -> String? {
            guard let resolved = realpath(path, nil) else { return nil }
            defer { free(resolved) }
            return String(cString: resolved)
        }
        guard let path = real(url.path) else { throw ToolError(message: "no such file: \(given)") }
        if let refusal = OnDeviceModel.refusal(path: path, folders: [folder, RunLog.folder].compactMap(real)) {
            throw ToolError(message: refusal)
        }
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        guard attributes?[.type] as? FileAttributeType == .typeRegular else { throw ToolError(message: "not a file: \(given)") }
        guard (attributes?[.size] as? Int ?? 0) <= OnDeviceModel.maxBytes else {
            throw ToolError(message: "the file is larger than \(OnDeviceModel.maxBytes / 1_000_000) MB: search it instead")
        }
        guard let data = FileManager.default.contents(atPath: path), !data.contains(0), let text = String(data: data, encoding: .utf8) else {
            throw ToolError(message: "not a UTF-8 text file: \(given)")
        }
        guard nonEmpty(text) != nil else { throw ToolError(message: "the file is empty") }
        return ((path as NSString).lastPathComponent, text)
    }

    private struct OnDeviceTimeUp: Error {}

    /// Waits for `work` at most `timeout` seconds. A cancellation from the client stops it at once (`MCPInput`).
    private func onDeviceWork<T: Sendable>(_ timeout: TimeInterval, _ work: @escaping @Sendable () async throws -> T) throws -> T {
        defer { input?.stops(with: nil) }
        return try CLI.blocking({
            try await OllamaClient.within(timeout, address: "", otherwise: OnDeviceTimeUp(), work)
        }, stop: { [input] stop in input?.stops(with: stop) })
    }
}
