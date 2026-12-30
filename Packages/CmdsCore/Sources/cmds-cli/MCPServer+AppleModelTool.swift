import CmdsCore
import Foundation

// ask_on_device: Apple's on-device model (macOS 27's `fm`) reads a file, and only its short answer enters the agent's
// context. Offered only while `fm` can be used.
extension MCPServer {
    /// Runs `fm` with arguments and stdin, at most `timeout` seconds; `stops` is told how to stop it, then nil (tests replace it).
    typealias AppleModelRun = (_ arguments: [String], _ input: String?, _ timeout: TimeInterval,
                               _ stops: ((@Sendable () -> Void)?) -> Void) throws -> IssueTool.Output

    /// The checks run while an agent starts: `fm` answers them in well under 0.1 s.
    static let appleModelCheckTimeout: TimeInterval = 2
    /// One call, all its pieces.
    static let appleModelTimeout: TimeInterval = 60

    static let appleModelTool = Tool(
        name: "ask_on_device",
        description: "Ask Apple's on-device model about a text file and get only its short answer, so the file does not fill your context. Free, and nothing leaves the Mac. For the gist of a long document or log, or a simple question about it. It is a small model that can miss things: for errors in a build or test use `cmds run`, for exact words search the file, and read code you will change yourself. Up to about \(AppleModelCLI.maxTokens) tokens a call; 3 to 30 s.",
        properties: ["path": string("Text file in your working folder, or a log of `cmds run`."),
                     "request": string("What to answer or summarize, in one or two sentences."),
                     "lines": string("Only these lines, e.g. 120-400. Default: the whole file.")],
        required: ["path", "request"])

    static let appleModelInstructions = """
        For the gist of a long document or log, or a simple question about one, use ask_on_device rather than reading it \
        all: a model on this Mac reads it, and only its short answer uses your tokens.
        """

    /// Asked again each time: the user can turn Apple Intelligence on or off, or agree to `fm`'s terms, meanwhile.
    func appleModelReady() -> Bool {
        guard insideCmds, let run = appleModelRun,
              let license = try? run(["license", "--status"], nil, Self.appleModelCheckTimeout, { _ in }),
              let models = try? run(["models"], nil, Self.appleModelCheckTimeout, { _ in }) else { return false }
        return AppleModelCLI.isReady(licenseStatus: license.status, licenseText: license.out + license.err, modelsText: models.out)
    }

    func runAppleModelTool(_ name: String, _ arguments: JSONValue) throws -> [JSONValue]? {
        guard name == Self.appleModelTool.name else { return nil }
        guard let request = nonEmpty(arguments["request"]?.stringValue), let given = nonEmpty(arguments["path"]?.stringValue) else {
            throw ToolError(message: "path and request are needed")
        }
        guard request.count <= AppleModelCLI.maxRequestCharacters else {
            throw ToolError(message: "request: at most \(AppleModelCLI.maxRequestCharacters) characters")
        }
        guard let run = appleModelRun, appleModelReady() else {
            throw ToolError(message: "Apple's on-device model cannot be used now (Apple Intelligence off, or `fm` not set up). Read the file yourself.")
        }
        let file = try appleModelText(given)
        let all = file.text.components(separatedBy: "\n")
        var piece = AppleModelCLI.Piece(first: 1, last: all.count, text: file.text)
        if let wanted = nonEmpty(arguments["lines"]?.stringValue) {
            guard let range = AppleModelCLI.lines(wanted, count: all.count) else {
                throw ToolError(message: "lines: such as 120-400; the file has \(all.count) lines")
            }
            piece = .init(first: range.lowerBound, last: range.upperBound,
                          text: all[(range.lowerBound - 1)...(range.upperBound - 1)].joined(separator: "\n"))
        }

        let deadline = Date().addingTimeInterval(Self.appleModelTimeout)
        let stops: ((@Sendable () -> Void)?) -> Void = { [input] in input?.stops(with: $0) }
        let counted = try run(AppleModelCLI.countArguments, piece.text, Self.appleModelTimeout, stops)
        guard counted.status == 0, let tokens = Int(AppleModelCLI.plain(counted.out).trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw ToolError(message: "fm could not count the text: \(AppleModelCLI.plain(counted.err).prefix(300))")
        }
        guard tokens <= AppleModelCLI.maxTokens else {
            throw ToolError(message: "These \(piece.last - piece.first + 1) lines are about \(tokens) tokens; at most \(AppleModelCLI.maxTokens) a call. Name fewer lines, or search the file first.")
        }

        var waiting = AppleModelCLI.split(piece, into: AppleModelCLI.pieceCount(tokens: tokens))
        var answers: [(piece: AppleModelCLI.Piece, reply: String)] = []
        // Ends: a piece that is too long is halved, but no more pieces are made than twice the most a call has.
        var made = waiting.count
        while let next = waiting.first {
            let left = deadline.timeIntervalSinceNow
            guard left > 1 else { break }
            let output: IssueTool.Output
            do {
                output = try run(AppleModelCLI.respondArguments, AppleModelCLI.prompt(text: next.text, request: request), left, stops)
            } catch let failure as IssueTool.Failure where failure.timedOut {
                break
            }
            waiting.removeFirst()
            if output.status == 0 {
                answers.append((next, AppleModelCLI.plain(output.out)))
                continue
            }
            let error = AppleModelCLI.plain(output.err).trimmingCharacters(in: .whitespacesAndNewlines)
            let halves = AppleModelCLI.split(next, into: 2)
            guard AppleModelCLI.isTooLong(error), halves.count == 2, made < AppleModelCLI.maxPieces * 2 else {
                throw ToolError(message: "Apple's on-device model did not answer: \(error.prefix(300)). Read the file yourself.")
            }
            made += 1
            waiting.insert(contentsOf: halves, at: 0)
        }
        guard !answers.isEmpty else {
            throw ToolError(message: "Apple's on-device model did not answer within \(Int(Self.appleModelTimeout)) s. Read the file yourself.")
        }
        return [Self.text(AppleModelCLI.report(name: file.name, answers: answers, tokens: tokens,
                                               unread: waiting.first.map { $0.first...piece.last }))]
    }

    /// The text of a file the tool may read (`AppleModelCLI.refusal`).
    private func appleModelText(_ given: String) throws -> (name: String, text: String) {
        let folder = issueDirectory()
        let url = URL(fileURLWithPath: (given as NSString).expandingTildeInPath, relativeTo: URL(fileURLWithPath: folder, isDirectory: true))
        func real(_ path: String) -> String? {
            guard let resolved = realpath(path, nil) else { return nil }
            defer { free(resolved) }
            return String(cString: resolved)
        }
        guard let path = real(url.path) else { throw ToolError(message: "no such file: \(given)") }
        if let refusal = AppleModelCLI.refusal(path: path, folders: [folder, RunLog.folder].compactMap(real)) {
            throw ToolError(message: refusal)
        }
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        guard attributes?[.type] as? FileAttributeType == .typeRegular else { throw ToolError(message: "not a file: \(given)") }
        guard (attributes?[.size] as? Int ?? 0) <= AppleModelCLI.maxBytes else {
            throw ToolError(message: "the file is larger than \(AppleModelCLI.maxBytes / 1_000_000) MB: search it instead")
        }
        guard let data = FileManager.default.contents(atPath: path), !data.contains(0), let text = String(data: data, encoding: .utf8) else {
            throw ToolError(message: "not a UTF-8 text file: \(given)")
        }
        guard nonEmpty(text) != nil else { throw ToolError(message: "the file is empty") }
        return ((path as NSString).lastPathComponent, text)
    }

    /// Runs macOS' own `fm`; nil on a Mac without it.
    static let systemAppleModel: AppleModelRun? = FileManager.default.isExecutableFile(atPath: AppleModelCLI.path)
        ? { arguments, input, timeout, stops in
            defer { stops(nil) }
            return try IssueTool.runProcess(AppleModelCLI.path, arguments, "/", input, timeout: timeout) { process in
                stops { process.terminate() }
            }
        }
        : nil
}
