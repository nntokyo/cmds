import Foundation

/// A video edit (#562): which parts of which files, joined in order, with text, burned-in subtitles, a new size or
/// format and audio changes, rendered to one output file. The same JSON comes from the preview pane, `cmds video render`,
/// the socket API (`video.render`) and the MCP tool `video_edit`. Platform-neutral on purpose: the format is the
/// contract the Rust version (#560) renders too.
///
/// Times are seconds. Paths are absolute local files (no URLs): sources and music are only read; the output is the
/// only file written, never over a source, and never over an existing file unless `output.overwrite` is set.
public struct VideoEdit: Codable, Sendable, Equatable {
    public var clips: [Clip]
    public var texts: [TextOverlay]?
    /// An SRT file whose cues are drawn onto the video (times on the output's timeline).
    public var subtitles: String?
    public var music: Music?
    /// Leaves out quiet parts of the clips (talking-head recordings, screen recordings).
    public var removeSilence: SilenceRemoval?
    /// Multiplies every clip's volume (1 = unchanged, 0 = silent).
    public var volume: Double?
    public var output: Output

    public init(clips: [Clip], texts: [TextOverlay]? = nil, subtitles: String? = nil, music: Music? = nil,
                removeSilence: SilenceRemoval? = nil, volume: Double? = nil, output: Output) {
        self.clips = clips
        self.texts = texts
        self.subtitles = subtitles
        self.music = music
        self.removeSilence = removeSilence
        self.volume = volume
        self.output = output
    }

    /// One part of a source file. Without `start`/`end`: from the beginning / to the end.
    public struct Clip: Codable, Sendable, Equatable {
        public var source: String
        public var start: Double?
        public var end: Double?
        /// This clip's volume (1 = unchanged).
        public var volume: Double?

        public init(source: String, start: Double? = nil, end: Double? = nil, volume: Double? = nil) {
            self.source = source
            self.start = start
            self.end = end
            self.volume = volume
        }
    }

    /// Text drawn over the video from `start` to `end` (output timeline; no `end`: to the end of the video).
    public struct TextOverlay: Codable, Sendable, Equatable {
        public var text: String
        public var start: Double?
        public var end: Double?
        public var position: Position?
        /// Font size as a share of the output's height (default 0.06).
        public var size: Double?
        /// `#RRGGBB` (default white, drawn with a dark outline so it reads on any picture).
        public var color: String?
        /// A dark band behind the text.
        public var background: Bool?

        public init(text: String, start: Double? = nil, end: Double? = nil, position: Position? = nil,
                    size: Double? = nil, color: String? = nil, background: Bool? = nil) {
            self.text = text
            self.start = start
            self.end = end
            self.position = position
            self.size = size
            self.color = color
            self.background = background
        }
    }

    public enum Position: String, Codable, Sendable, CaseIterable {
        case top, center, bottom
    }

    /// Background music, mixed under the clips' sound. Repeated when shorter than the video, cut at its end.
    public struct Music: Codable, Sendable, Equatable {
        public var path: String
        /// Default 0.3, so speech stays clear.
        public var volume: Double?
        /// Fades out over the last seconds of the video (default 2).
        public var fadeOut: Double?

        public init(path: String, volume: Double? = nil, fadeOut: Double? = nil) {
            self.path = path
            self.volume = volume
            self.fadeOut = fadeOut
        }
    }

    public struct SilenceRemoval: Codable, Sendable, Equatable {
        /// Sound below this level (dBFS) counts as silence. Default -40.
        public var threshold: Double?
        /// Only silences at least this long are cut (seconds). Default 0.8.
        public var minDuration: Double?
        /// Silence kept at each side of a cut, so speech is not clipped (seconds). Default 0.15.
        public var padding: Double?

        public init(threshold: Double? = nil, minDuration: Double? = nil, padding: Double? = nil) {
            self.threshold = threshold
            self.minDuration = minDuration
            self.padding = padding
        }
    }

    public struct Output: Codable, Sendable, Equatable {
        public var path: String
        /// From the extension when not given: .mp4/.m4v → mp4, .mov → mov, .gif → gif.
        public var format: Format?
        /// mp4 and mov: h264 (default, plays everywhere) or hevc (about half the size at the same quality).
        public var codec: Codec?
        /// `16:9`, `9:16`, `1:1`, `4:5`, `4:3` …; with `width` or `height` alone the other side follows.
        public var aspect: String?
        public var width: Int?
        public var height: Int?
        /// How a picture of another shape fills the frame: fit (bars, default) or fill (cropped).
        public var fit: Fit?
        /// gif only: frames per second (default 10).
        public var fps: Double?
        /// Replace a file already at `path`.
        public var overwrite: Bool?

        public init(path: String, format: Format? = nil, codec: Codec? = nil, aspect: String? = nil, width: Int? = nil,
                    height: Int? = nil, fit: Fit? = nil, fps: Double? = nil,
                    overwrite: Bool? = nil) {
            self.path = path
            self.format = format
            self.codec = codec
            self.aspect = aspect
            self.width = width
            self.height = height
            self.fit = fit
            self.fps = fps
            self.overwrite = overwrite
        }

        /// The format asked for, else the one the extension names.
        public var resolvedFormat: Format? {
            format ?? Format(extension: (path as NSString).pathExtension)
        }
    }

    public enum Format: String, Codable, Sendable, CaseIterable {
        case mp4, mov, gif

        public init?(extension ext: String) {
            switch ext.lowercased() {
            case "mp4", "m4v": self = .mp4
            case "mov": self = .mov
            case "gif": self = .gif
            default: return nil
            }
        }

        public var extensions: [String] {
            switch self {
            case .mp4: return ["mp4", "m4v"]
            case .mov: return ["mov"]
            case .gif: return ["gif"]
            }
        }
    }

    public enum Codec: String, Codable, Sendable, CaseIterable { case h264, hevc }
    public enum Fit: String, Codable, Sendable, CaseIterable { case fit, fill }
}

/// Limits that keep one edit from taking the Mac over.
public enum VideoEditLimits {
    public static let maxClips = 200
    public static let maxTexts = 200
    public static let maxTextLength = 500
    public static let maxSide = 7680
    public static let minSide = 16
    public static let maxVolume = 4.0
    /// A GIF is for short clips: longer ones make files of hundreds of MB.
    public static let maxGIFSeconds = 60.0
    public static let maxGIFFPS = 30.0
    public static let maxSubtitleBytes = 2 << 20
    /// Subtitle cues in one file (each becomes a picture).
    public static let maxSubtitleCues = 5000
    /// GIFs keep every frame in memory until written: sides up to 1280 and at most this many pixels in all frames.
    public static let maxGIFSide = 1280
    public static let maxGIFPixels = 1_000_000_000
}

public struct VideoEditError: Error, Equatable, CustomStringConvertible, LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
    public var errorDescription: String? { message }
}

extension VideoEdit {
    /// Checks what can be checked without opening the files: shapes, ranges, paths and limits. Throws the first
    /// problem, worded for the person or agent who wrote the edit.
    public func validate() throws {
        guard !clips.isEmpty else { throw VideoEditError("an edit needs at least one clip") }
        guard clips.count <= VideoEditLimits.maxClips else {
            throw VideoEditError("at most \(VideoEditLimits.maxClips) clips")
        }
        for (index, clip) in clips.enumerated() {
            let name = "clip \(index + 1)"
            try Self.checkLocalPath(clip.source, what: "\(name) source")
            if let start = clip.start { guard start.isFinite, start >= 0 else { throw VideoEditError("\(name): start must be 0 or more") } }
            if let end = clip.end { guard end.isFinite, end > 0 else { throw VideoEditError("\(name): end must be more than 0") } }
            if let start = clip.start, let end = clip.end, end <= start {
                throw VideoEditError("\(name): end (\(end)) must be after start (\(start))")
            }
            try Self.checkVolume(clip.volume, what: "\(name) volume")
        }
        try Self.checkVolume(volume, what: "volume")
        if let texts {
            guard texts.count <= VideoEditLimits.maxTexts else { throw VideoEditError("at most \(VideoEditLimits.maxTexts) texts") }
            for (index, text) in texts.enumerated() {
                let name = "text \(index + 1)"
                let trimmed = text.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { throw VideoEditError("\(name) is empty") }
                guard text.text.count <= VideoEditLimits.maxTextLength else {
                    throw VideoEditError("\(name) is longer than \(VideoEditLimits.maxTextLength) characters")
                }
                if let start = text.start { guard start.isFinite, start >= 0 else { throw VideoEditError("\(name): start must be 0 or more") } }
                if let end = text.end, end <= (text.start ?? 0) || !end.isFinite {
                    throw VideoEditError("\(name): end must be after start")
                }
                if let size = text.size, !(size > 0 && size <= 0.5) {
                    throw VideoEditError("\(name): size is a share of the height, more than 0 and at most 0.5")
                }
                if let color = text.color, VideoColor(hex: color) == nil {
                    throw VideoEditError("\(name): color must be #RRGGBB")
                }
            }
        }
        if let subtitles { try Self.checkLocalPath(subtitles, what: "subtitles") }
        if let music {
            try Self.checkLocalPath(music.path, what: "music")
            try Self.checkVolume(music.volume, what: "music volume")
            if let fade = music.fadeOut, !(fade >= 0 && fade <= 30) { throw VideoEditError("music fadeOut: 0 to 30 seconds") }
        }
        if let silence = removeSilence {
            if let threshold = silence.threshold, !(threshold >= -90 && threshold <= -10) {
                throw VideoEditError("removeSilence threshold: -90 to -10 dB")
            }
            if let minimum = silence.minDuration, !(minimum >= 0.2 && minimum <= 30) {
                throw VideoEditError("removeSilence minDuration: 0.2 to 30 seconds")
            }
            if let padding = silence.padding, !(padding >= 0 && padding <= 2) {
                throw VideoEditError("removeSilence padding: 0 to 2 seconds")
            }
        }
        try output.validate(sources: clips.map(\.source) + [subtitles, music?.path].compactMap { $0 })
    }

    /// The edit with relative paths and `~` made absolute (CLI and MCP: relative to the caller's directory).
    public func resolvingPaths(against directory: String) -> VideoEdit {
        func resolve(_ path: String) -> String {
            if path.hasPrefix("/") || path.contains("://") || path.isEmpty { return path }
            if path == "~" || path.hasPrefix("~/") { return (path as NSString).expandingTildeInPath }
            return URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: directory, isDirectory: true))
                .standardizedFileURL.path
        }
        var copy = self
        copy.clips = clips.map { var clip = $0; clip.source = resolve(clip.source); return clip }
        copy.subtitles = subtitles.map(resolve)
        if var music { music.path = resolve(music.path); copy.music = music }
        copy.output.path = resolve(output.path)
        return copy
    }

    static func checkLocalPath(_ path: String, what: String) throws {
        guard !path.isEmpty else { throw VideoEditError("\(what): no path") }
        if path.contains("://") || path.lowercased().hasPrefix("data:") {
            throw VideoEditError("\(what): a local file path, not a URL")
        }
        guard path.hasPrefix("/") else { throw VideoEditError("\(what): an absolute path (\(path))") }
        guard !path.contains("\0") else { throw VideoEditError("\(what): invalid path") }
    }

    static func checkVolume(_ volume: Double?, what: String) throws {
        if let volume, !(volume >= 0 && volume <= VideoEditLimits.maxVolume) {
            throw VideoEditError("\(what): 0 (silent) to \(Int(VideoEditLimits.maxVolume))")
        }
    }
}

extension VideoEdit.Output {
    func validate(sources: [String]) throws {
        try VideoEdit.checkLocalPath(path, what: "output")
        let ext = (path as NSString).pathExtension.lowercased()
        guard let format = resolvedFormat else {
            throw VideoEditError("output: name the file .mp4, .mov or .gif (or give format)")
        }
        guard format.extensions.contains(ext) else {
            throw VideoEditError("output: a \(format.rawValue) file needs the extension .\(format.extensions[0])")
        }
        let target = Self.normalized(path)
        if sources.contains(where: { Self.normalized($0) == target }) {
            throw VideoEditError("output: must not be one of the files the edit reads")
        }
        if codec != nil, format == .gif { throw VideoEditError("output: codec is for mp4 and mov, not gif") }
        if fps != nil, format != .gif { throw VideoEditError("output: fps is for gif only") }
        if let fps, !(fps >= 1 && fps <= VideoEditLimits.maxGIFFPS) {
            throw VideoEditError("output: fps 1 to \(Int(VideoEditLimits.maxGIFFPS))")
        }
        if let aspect, VideoGeometry.aspectRatio(aspect) == nil {
            throw VideoEditError("output: aspect like 16:9, 9:16 or 1:1")
        }
        for (side, value) in [("width", width), ("height", height)] {
            if let value, !(value >= VideoEditLimits.minSide && value <= VideoEditLimits.maxSide) {
                throw VideoEditError("output: \(side) \(VideoEditLimits.minSide) to \(VideoEditLimits.maxSide)")
            }
        }
        if format == .gif {
            for (side, value) in [("width", width), ("height", height)] {
                if let value, value > VideoEditLimits.maxGIFSide {
                    throw VideoEditError("output: a GIF's \(side) is at most \(VideoEditLimits.maxGIFSide)")
                }
            }
        }
        if aspect != nil, width != nil, height != nil {
            throw VideoEditError("output: give aspect with width or height, not both")
        }
    }

    /// `/a/./b/../c.mp4` and `/a/c.mp4` are the same file (symlinks are resolved where the file exists).
    static func normalized(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }
}

/// `#RRGGBB` as 0...1 components.
public struct VideoColor: Equatable, Sendable {
    public let red: Double, green: Double, blue: Double

    public init?(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        red = Double((value >> 16) & 0xFF) / 255
        green = Double((value >> 8) & 0xFF) / 255
        blue = Double(value & 0xFF) / 255
    }
}
