import CmdsCore
import Foundation

// `cmds video …` (#562): video editing rendered by the app (AVFoundation), docs/guide/video.md.
extension CLI {
    private static let videoRenderUsage = "video render <edit.json|-> [--no-wait] [--open]"

    /// The edit format, for `cmds video render --help` and the MCP tool.
    static let videoEditFormat = """
        The edit is JSON (all paths absolute, or relative to the current directory; times in seconds):
          {"clips": [{"source": "a.mov", "start": 2, "end": 10, "volume": 1}, {"source": "b.mp4"}],
           "texts": [{"text": "Title", "start": 0, "end": 3, "position": "top|center|bottom",
                      "size": 0.06, "color": "#FFFFFF", "background": true}],
           "subtitles": "captions.srt",
           "music": {"path": "music.m4a", "volume": 0.3, "fadeOut": 2},
           "removeSilence": {"threshold": -40, "minDuration": 0.8, "padding": 0.15},
           "volume": 1,
           "output": {"path": "out.mp4", "codec": "h264|hevc", "aspect": "9:16", "width": 1080,
                      "fit": "fit|fill", "fps": 10, "overwrite": false}}
        Clips play one after another (start/end within each file; default the whole file). Texts and subtitles
        (SubRip .srt or WebVTT .vtt) use the output's timeline and are burned into the picture. Music repeats to the video's length
        and fades out. removeSilence cuts quiet parts of the clips. output: .mp4, .mov or .gif (GIFs: up to \
        \(Int(VideoEditLimits.maxGIFSeconds)) s, fps for GIFs only); without a size, the first clip's size (with
        aspect: the largest frame of that shape inside it; GIFs at most 640 wide); fit adds bars, fill crops. An
        existing output file is replaced only with "overwrite": true; the output may not be one of the inputs.
        """

    static let videoCommands: [Command] = [
        Command(name: "video info", usage: "video info <file…>",
                summary: "Show a video's length, size, frame rate, codecs and sound.") { ctx in
            guard !ctx.args.positionals.isEmpty else { throw CLIError.usage("usage: cmds video info <file…>") }
            var results: [JSONValue] = []
            for path in ctx.args.positionals.map(absolutePath) {
                let result = try callNewMethod(ctx, "video.info", ["path": .string(path)])
                results.append(result)
                if !ctx.json {
                    let info = try perform { try result.decode(VideoInfo.self) }
                    print(Format.videoInfo(info))
                }
            }
            if ctx.json { ctx.printJSON(results.count == 1 ? results[0] : .array(results)) }
        },
        Command(name: "video frames", usage: "video frames <file> [--count N | --at times] [--open]",
                summary: "Make a contact sheet: frames taken evenly through a video, in a grid with their times (JPEG).",
                details: """
                    Prints the JPEG's path (in a temporary folder; sheets older than a day are removed) and the frames'
                    times. --count 1 to \(VideoFrames.maxCount) (default \(VideoFrames.defaultCount)), or --at with the times to show
                    (seconds or m:ss, comma-separated, e.g. --at 1.5,4.2 to check subtitles); --open shows it in a
                    preview pane.
                    """,
                options: ["count", "at"], flags: ["open"]) { ctx in
            try ctx.args.expectPositionals(1...1, usage: "cmds video frames <file> [--count N | --at times] [--open]")
            var params: [String: JSONValue] = ["path": .string(absolutePath(ctx.args.positionals[0]))]
            if let count = try ctx.args.int("count") {
                guard (1...VideoFrames.maxCount).contains(count) else {
                    throw CLIError.usage("--count 1 to \(VideoFrames.maxCount)")
                }
                params["count"] = .number(Double(count))
            }
            if let raw = ctx.args[option: "at"] {
                guard params["count"] == nil else { throw CLIError.usage("--count or --at, not both") }
                guard let times = VideoFrames.parseTimes(raw), times.count <= VideoFrames.maxCount else {
                    throw CLIError.usage("--at: 1 to \(VideoFrames.maxCount) times in seconds or m:ss, comma-separated (e.g. 1.5,4.2)")
                }
                params["times"] = .array(times.map { .number($0) })
            }
            let result = try callNewMethod(ctx, "video.frames", params, timeout: 120)
            let sheet = try perform { try result.decode(VideoFrameSheet.self) }
            if ctx.json {
                ctx.printJSON(result)
            } else {
                print(sheet.path)
                print("frames at " + sheet.times.map { String(format: "%.1f s", $0) }.joined(separator: ", "))
            }
            if ctx.args.has("open") {
                _ = try ctx.call("pane.open_file", ["pane": ctx.envPane.map { .string($0) }, "path": .string(sheet.path),
                                                     "focus": .bool(false)])
            }
        },
        Command(name: "video render", usage: videoRenderUsage,
                summary: "Render a video edit (cut, join, text, subtitles, size, format, sound) to a file.",
                details: """
                    cmds renders it with macOS's own video tools, one render at a time. The edit's files are checked
                    first (errors come back at once); then the command waits for the end, showing the progress, unless
                    --no-wait (prints the render's id for `cmds video status`). --open shows the result in a preview
                    pane. Reads the edit from a file or from stdin (-).

                    \(videoEditFormat)
                    """,
                flags: ["no-wait", "open"]) { ctx in
            try ctx.args.expectPositionals(1...1, usage: "cmds \(videoRenderUsage)")
            let source = ctx.args.positionals[0]
            let text: String
            if source == "-" {
                text = readStandardInput()
            } else {
                guard let data = FileManager.default.contents(atPath: absolutePath(source)) else {
                    throw CLIError.failure("cannot read \(source)")
                }
                text = String(decoding: data, as: UTF8.self)
            }
            let edit = try decodeVideoEdit(text).resolvingPaths(against: FileManager.default.currentDirectoryPath)
            do { try edit.validate() } catch let error as VideoEditError { throw CLIError.usage(error.message) }
            let wait = !ctx.args.has("no-wait")
            var status = try perform {
                try callNewMethod(ctx, "video.render", ["edit": try .from(edit), "wait": .number(wait ? 2 : 0)], timeout: 30)
                    .decode(VideoJobStatus.self)
            }
            let terminal = isatty(STDERR_FILENO) != 0
            while wait, !status.state.finished {
                if terminal { FileHandle.standardError.write(Data("\r\(status.summary)\u{1B}[K".utf8)) }
                status = try perform {
                    try ctx.call("video.status", ["job": .string(status.id), "wait": .number(2)], timeout: 30)
                        .decode(VideoJobStatus.self)
                }
            }
            if terminal, wait { FileHandle.standardError.write(Data("\r\u{1B}[K".utf8)) }
            if ctx.json {
                ctx.printJSON(try perform { try .from(status) })
            } else if status.state == .done || status.state == .queued || status.state == .rendering {
                print(status.summary)
            }
            if status.state == .failed || status.state == .cancelled {
                throw CLIError.failure(ctx.json ? "render \(status.state.rawValue)" : status.summary)
            }
            if status.state == .done, ctx.args.has("open") {
                _ = try ctx.call("pane.open_file", ["pane": ctx.envPane.map { .string($0) }, "path": .string(status.output),
                                                     "focus": .bool(false)])
            }
        },
        Command(name: "video status", usage: "video status [id] [--wait seconds]",
                summary: "Show a render's progress (or every render of the last hour); --wait waits for its end.",
                options: ["wait"]) { ctx in
            try ctx.args.expectPositionals(0...1, usage: "cmds video status [id] [--wait seconds]")
            guard let id = ctx.args.positionals.first else {
                let result = try callNewMethod(ctx, "video.list", [:])
                if ctx.json { return ctx.printJSON(result) }
                let list = try perform { try result.decode([VideoJobStatus].self) }
                print(list.isEmpty ? "No renders in the last hour." : list.map(\.summary).joined(separator: "\n"))
                return
            }
            let wait = try ctx.args[option: "wait"].map { raw -> Double in
                guard let seconds = Double(raw), seconds >= 0, seconds <= VideoJobLimits.maxWait else {
                    throw CLIError.usage("--wait expects seconds between 0 and \(Int(VideoJobLimits.maxWait))")
                }
                return seconds
            } ?? 0
            let result = try callNewMethod(ctx, "video.status", ["job": .string(id), "wait": .number(wait)],
                                           timeout: wait + 30)
            if ctx.json { return ctx.printJSON(result) }
            print(try perform { try result.decode(VideoJobStatus.self) }.summary)
        },
        Command(name: "video cancel", usage: "video cancel <id>",
                summary: "Stop a render (nothing is written) or take a waiting one out of the queue.") { ctx in
            try ctx.args.expectPositionals(1...1, usage: "cmds video cancel <id>")
            let result = try callNewMethod(ctx, "video.cancel", ["job": .string(ctx.args.positionals[0])])
            if ctx.json { return ctx.printJSON(result) }
            print(try perform { try result.decode(VideoJobStatus.self) }.summary)
        },
    ]

    /// The edit JSON, with Swift's decoding errors turned into one readable line.
    static func decodeVideoEdit(_ text: String) throws -> VideoEdit {
        do {
            return try JSONDecoder().decode(VideoEdit.self, from: Data(text.utf8))
        } catch let error as DecodingError {
            let message: String
            switch error {
            case .keyNotFound(let key, let context):
                message = "\((context.codingPath + [key]).map(\.stringValue).joined(separator: ".")) is missing"
            case .typeMismatch(_, let context), .valueNotFound(_, let context):
                message = "\(context.codingPath.map(\.stringValue).joined(separator: ".")) has the wrong type"
            case .dataCorrupted(let context):
                message = context.codingPath.isEmpty ? "not JSON" : "\(context.codingPath.map(\.stringValue).joined(separator: ".")): \(context.debugDescription)"
            @unknown default:
                message = "\(error)"
            }
            throw CLIError.usage("the edit is not valid: \(message)")
        }
    }
}

extension Format {
    /// "a.mov  12.4 s  1920×1080  30 fps  h264 + aac  4.6 MB"
    static func videoInfo(_ info: VideoInfo) -> String {
        var parts = [(info.path as NSString).lastPathComponent, String(format: "%.1f s", info.duration)]
        if info.width > 0 { parts.append("\(info.width)×\(info.height)") }
        if let fps = info.fps { parts.append(String(format: fps == fps.rounded() ? "%.0f fps" : "%.2f fps", fps)) }
        parts.append([info.videoCodec, info.audioCodec].compactMap { $0 }.joined(separator: " + ").nonEmptyOr("no codec"))
        if !info.hasAudio { parts.append("no sound") }
        parts.append(ByteCountFormatter.string(fromByteCount: info.bytes, countStyle: .file))
        return parts.joined(separator: "  ")
    }
}

private extension String {
    func nonEmptyOr(_ fallback: String) -> String { isEmpty ? fallback : self }
}
