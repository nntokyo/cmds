import Foundation

/// Output size and how each picture is placed in it (#562). Sizes are the picture as shown (after rotation).
public enum VideoGeometry {
    public struct Size: Equatable, Sendable {
        public var width: Double
        public var height: Double
        public init(width: Double, height: Double) {
            self.width = width
            self.height = height
        }
    }

    /// Scale, then move: the picture's top-left corner lands at (x, y) of the output.
    public struct Placement: Equatable, Sendable {
        public var scale: Double
        public var x: Double
        public var y: Double
    }

    /// `16:9` → 1.777…; also `1.85` or `2.39:1`. nil when it is not a ratio.
    public static func aspectRatio(_ text: String) -> Double? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false).map {
            Double($0.trimmingCharacters(in: .whitespaces))
        }
        let ratio: Double?
        switch parts.count {
        case 1: ratio = parts[0]
        case 2: ratio = parts[0].flatMap { w in parts[1].flatMap { h in h > 0 ? w / h : nil } }
        default: ratio = nil
        }
        guard let ratio, ratio.isFinite, ratio >= 0.1, ratio <= 10 else { return nil }
        return ratio
    }

    /// GIFs default to at most this width: larger ones are huge files.
    public static let defaultGIFWidth = 640.0

    /// The output's size: from width and height, an aspect ratio with one side, or the first source's size (the
    /// largest frame of the asked shape inside it). Even numbers (video encoders need them), within the limits.
    public static func renderSize(source: Size, output: VideoEdit.Output) -> Size {
        let sourceRatio = source.height > 0 ? source.width / source.height : 16.0 / 9
        let ratio = output.aspect.flatMap(aspectRatio) ?? sourceRatio
        var width: Double, height: Double
        switch (output.width, output.height) {
        case let (w?, h?):
            width = Double(w); height = Double(h)
        case let (w?, nil):
            width = Double(w); height = width / ratio
        case let (nil, h?):
            height = Double(h); width = height * ratio
        case (nil, nil):
            if ratio >= sourceRatio {
                width = source.width; height = width / ratio
            } else {
                height = source.height; width = height * ratio
            }
            if output.resolvedFormat == .gif, width > defaultGIFWidth {
                height *= defaultGIFWidth / width
                width = defaultGIFWidth
            }
        }
        let longest = max(width, height)
        let limit = Double(VideoEditLimits.maxSide)
        if longest > limit {
            width *= limit / longest
            height *= limit / longest
        }
        return Size(width: even(width), height: even(height))
    }

    /// Where a picture goes: whole and centred with bars (fit) or filling the frame, cropped evenly (fill).
    public static func placement(of picture: Size, in frame: Size, fit: VideoEdit.Fit) -> Placement {
        guard picture.width > 0, picture.height > 0 else { return Placement(scale: 1, x: 0, y: 0) }
        let scaleX = frame.width / picture.width, scaleY = frame.height / picture.height
        let scale = fit == .fill ? max(scaleX, scaleY) : min(scaleX, scaleY)
        return Placement(scale: scale, x: (frame.width - picture.width * scale) / 2,
                         y: (frame.height - picture.height * scale) / 2)
    }

    static func even(_ value: Double) -> Double {
        max(Double(VideoEditLimits.minSide), (value / 2).rounded() * 2)
    }
}

/// Which parts of the sources play when, on the output's timeline (#562).
public enum VideoTimeline {
    /// A stretch of one source placed on the output.
    public struct Segment: Equatable, Sendable {
        public var clip: Int
        public var sourceStart: Double
        public var duration: Double
        public var outputStart: Double

        public init(clip: Int, sourceStart: Double, duration: Double, outputStart: Double) {
            self.clip = clip
            self.sourceStart = sourceStart
            self.duration = duration
            self.outputStart = outputStart
        }

        public var outputEnd: Double { outputStart + duration }
    }

    /// The part of each clip that is used, given the sources' lengths: `start`/`end` within the file (an end past the
    /// file's end is cut there). Throws when a clip starts after its file ends.
    public static func clipRanges(_ clips: [VideoEdit.Clip], durations: [Double]) throws -> [ClosedRange<Double>] {
        precondition(clips.count == durations.count)
        return try zip(clips, durations).enumerated().map { index, pair in
            let (clip, duration) = pair
            let start = clip.start ?? 0
            let end = min(clip.end ?? duration, duration)
            guard start < end, end - start >= 0.05 else {
                throw VideoEditError(String(format: "clip %d: starts at %.2f s but %@ is %.2f s long",
                                            index + 1, start, (clip.source as NSString).lastPathComponent, duration))
            }
            return start...end
        }
    }

    /// The clips' parts one after another. `kept[i]`, when given, replaces clip i's range with the parts of it to
    /// keep (silence removal); empty parts are skipped.
    public static func segments(ranges: [ClosedRange<Double>], kept: [[ClosedRange<Double>]]? = nil) -> [Segment] {
        var result: [Segment] = []
        var position = 0.0
        for (index, range) in ranges.enumerated() {
            for part in kept?[index] ?? [range] where part.upperBound - part.lowerBound > 0.01 {
                let duration = part.upperBound - part.lowerBound
                result.append(Segment(clip: index, sourceStart: part.lowerBound, duration: duration, outputStart: position))
                position += duration
            }
        }
        return result
    }

    /// "3 of 14 subtitle cues start after the end (12.4 s) and are not shown", or nil when every one starts before
    /// it (#581). `starts` are the items' start times on the output's timeline (nil: from the beginning).
    public static func notShownNote(_ starts: [Double?], kind: String, plural: String, total: Double) -> String? {
        // Only those `showing` leaves out: a start right at the edge is counted exactly when it is not shown.
        let late = starts.filter { ($0 ?? 0) >= total - 0.1 && showing(start: $0, end: nil, total: total) == nil }.count
        guard late > 0 else { return nil }
        let name = starts.count == 1 ? kind : plural
        let verb = late == 1 ? "starts" : "start"
        let what = late == starts.count ? (late == 1 ? "The \(kind)" : "All \(late) \(plural)") : "\(late) of \(starts.count) \(name)"
        return what + " \(verb) after the end (" + String(format: "%.1f s", total) + ") and " + (late == 1 ? "is" : "are")
            + " not shown"
    }

    /// A text or subtitle's time on the output, cut to the video's length; nil when it would not show.
    public static func showing(start: Double?, end: Double?, total: Double) -> ClosedRange<Double>? {
        let from = max(0, start ?? 0)
        let to = min(end ?? total, total)
        guard to - from >= 0.05 else { return nil }
        return from...to
    }
}

/// Finds the quiet parts of a clip from its sound level (#562).
public enum VideoSilence {
    public static let defaultThreshold = -40.0
    public static let defaultMinDuration = 0.8
    public static let defaultPadding = 0.15

    /// The parts of `range` to keep. `levels[i]` is the level in dBFS of the window starting at
    /// `range.lowerBound + i * window`. A run of windows below the threshold at least `minDuration` long is cut,
    /// leaving `padding` of it on each side. With no levels (no sound track) the whole range is kept.
    public static func keptRanges(levels: [Double], window: Double, range: ClosedRange<Double>,
                                  options: VideoEdit.SilenceRemoval) -> [ClosedRange<Double>] {
        let threshold = options.threshold ?? defaultThreshold
        let minimum = options.minDuration ?? defaultMinDuration
        let padding = options.padding ?? defaultPadding
        guard !levels.isEmpty, window > 0 else { return [range] }
        var silences: [ClosedRange<Double>] = []
        var runStart: Int?
        for index in 0...levels.count {
            let quiet = index < levels.count && levels[index] < threshold
            if quiet, runStart == nil { runStart = index }
            if !quiet, let start = runStart {
                let from = range.lowerBound + Double(start) * window
                let to = min(range.lowerBound + Double(index) * window, range.upperBound)
                if to - from >= minimum { silences.append(from...to) }
                runStart = nil
            }
        }
        var kept: [ClosedRange<Double>] = []
        var cursor = range.lowerBound
        for silence in silences {
            // Silence at the very start or end of the clip loses its padding on that side.
            let cutFrom = silence.lowerBound <= range.lowerBound ? range.lowerBound : silence.lowerBound + padding
            let cutTo = silence.upperBound >= range.upperBound ? range.upperBound : silence.upperBound - padding
            guard cutTo > cutFrom else { continue }
            if cutFrom > cursor { kept.append(cursor...cutFrom) }
            cursor = cutTo
        }
        if cursor < range.upperBound { kept.append(cursor...range.upperBound) }
        return kept.filter { $0.upperBound - $0.lowerBound > 0.01 }
    }

    /// Root mean square of samples (-1...1) as dBFS; -120 for silence.
    public static func decibels<C: Collection>(rms samples: C) -> Double where C.Element == Float {
        guard !samples.isEmpty else { return -120 }
        var sum = 0.0
        for sample in samples { sum += Double(sample) * Double(sample) }
        let rms = (sum / Double(samples.count)).squareRoot()
        return rms > 0 ? max(-120, 20 * log10(rms)) : -120
    }
}

/// SubRip (.srt, #562) and WebVTT (.vtt, #576) subtitles.
public enum SubtitleFile {
    public struct Cue: Equatable, Sendable {
        public var start: Double
        public var end: Double
        public var text: String

        public init(start: Double, end: Double, text: String) {
            self.start = start
            self.end = end
            self.text = text
        }
    }

    /// Cues in file order. Accepts CRLF, a BOM, `,` or `.` before the milliseconds and missing index lines; formatting
    /// tags (`<i>`, `{\an8}`, WebVTT's `<v Name>`, `<c.class>` and `<00:00:01.500>`) are removed and character
    /// references (`&amp;`, `&#233;`) decoded. WebVTT's header, NOTE, STYLE and REGION blocks have no `-->` and are
    /// skipped; cue settings after the end time are ignored. Throws when nothing in the text is a cue.
    public static func parse(_ text: String) throws -> [Cue] {
        let normalized = text.replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            // A line of only spaces still ends a cue.
            .replacingOccurrences(of: "\n[ \t]+(?=\n)", with: "\n", options: .regularExpression)
        var cues: [Cue] = []
        for block in normalized.components(separatedBy: "\n\n") {
            var lines = block.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            guard let timeIndex = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let parts = lines[timeIndex].components(separatedBy: "-->")
            guard parts.count == 2, let start = time(parts[0]), let end = time(parts[1].split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init) ?? ""),
                  end > start else { continue }
            lines.removeFirst(timeIndex + 1)
            let body = lines.map { decodeReferences(stripTags($0)) }.joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { continue }
            cues.append(Cue(start: start, end: end, text: body))
        }
        guard !cues.isEmpty else { throw VideoEditError("subtitles: no cues found (expected SubRip or WebVTT: 00:00:01,000 --> 00:00:02,500)") }
        return cues
    }

    /// `01:02:03,456` or `02:03.456` → seconds.
    static func time(_ raw: String) -> Double? {
        let text = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let parts = text.split(separator: ":").map(String.init)
        guard (2...3).contains(parts.count) else { return nil }
        var seconds = 0.0
        for part in parts {
            guard let value = Double(part), value >= 0 else { return nil }
            seconds = seconds * 60 + value
        }
        return seconds
    }

    /// `&amp;` `&lt;` `&gt;` `&quot;` `&apos;` `&nbsp;` `&lrm;` `&rlm;` and numeric references; anything else stays.
    static func decodeReferences(_ line: String) -> String {
        guard line.contains("&") else { return line }
        let named: [String: String] = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}",
                                       "lrm": "\u{200E}", "rlm": "\u{200F}"]
        var result = ""
        var rest = Substring(line)
        while let amp = rest.firstIndex(of: "&") {
            result += rest[..<amp]
            let after = rest[rest.index(after: amp)...]
            if let semicolon = after.prefix(10).firstIndex(of: ";") {
                let name = String(after[..<semicolon])
                var decoded: String?
                if let value = named[name] {
                    decoded = value
                } else if name.hasPrefix("#") {
                    let digits = name.dropFirst()
                    let code = digits.first == "x" || digits.first == "X" ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
                    // Not control characters: `&#0;` stays as it is.
                    decoded = code.flatMap { $0 >= 0x20 && $0 != 0x7F ? Unicode.Scalar($0) : nil }.map { String(Character($0)) }
                }
                if let decoded {
                    result += decoded
                    rest = after[after.index(after: semicolon)...]
                    continue
                }
            }
            result += "&"
            rest = after
        }
        return result + rest
    }

    static func stripTags(_ line: String) -> String {
        line.replacingOccurrences(of: "<[^>]{1,40}>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\{\\\\[^}]{1,40}\\}", with: "", options: .regularExpression)
    }
}

/// A contact sheet of a video (#572): frames taken evenly through it, in a grid, so an agent can see a result.
public enum VideoFrames {
    public static let defaultCount = 9
    public static let maxCount = 24
    /// Width of one frame in the sheet, in pixels.
    public static let tileWidth = 360.0

    /// `count` times inside `0..<duration`, each in the middle of an equal part (never the very first or last frame,
    /// which are often black).
    public static func times(duration: Double, count: Int) -> [Double] {
        guard duration.isFinite, duration > 0 else { return [0] }
        let n = min(max(count, 1), maxCount)
        return (0..<n).map { (Double($0) + 0.5) * duration / Double(n) }
    }

    /// Frames at given times (#579): each finite and inside the video, at most `maxCount`. A time at the very end is
    /// moved a little before it (the last frame); times keep their order.
    public static func checked(_ requested: [Double], duration: Double) throws -> [Double] {
        guard !requested.isEmpty, requested.count <= maxCount else {
            throw VideoEditError("times: 1 to \(maxCount) of them")
        }
        let length = duration.isFinite ? max(duration, 0) : 0
        return try requested.map { time in
            guard time.isFinite, time >= 0, time <= length else {
                throw VideoEditError(String(format: "times: %@ is outside the video (0 to %.2f s)",
                                            time.isFinite ? String(format: "%g s", time) : "\(time)", length))
            }
            return min(time, max(length - 0.02, 0))
        }
    }

    /// `1.5,4.2` or `0:01.5, 1:02` → seconds; nil when a part is not a time.
    public static func parseTimes(_ text: String) -> [Double]? {
        let parts = text.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard !parts.isEmpty else { return nil }
        var times: [Double] = []
        for part in parts {
            // Digits, dots and colons only (no sign, no "1.5,"); m:ss with seconds under 60.
            guard !part.isEmpty, part.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == "." || $0 == ":") }) else { return nil }
            if part.contains(":") {
                let fields = part.split(separator: ":", omittingEmptySubsequences: false)
                guard fields.dropFirst().allSatisfy({ (Double($0) ?? 60) < 60 }) else { return nil }
            }
            guard let time = part.contains(":") ? SubtitleFile.time(part) : Double(part), time.isFinite else { return nil }
            times.append(time)
        }
        return times
    }

    /// A GIF frame's delay as browsers play it (#583): under 0.02 s (or missing) counts as 0.1 s.
    public static func gifDelay(_ seconds: Double?) -> Double {
        guard let seconds, seconds.isFinite, seconds >= 0.02 else { return 0.1 }
        return seconds
    }

    /// The frames of a GIF that show during `from..<to` (#586): the first and last index and when the first starts.
    /// nil when no frame does.
    public static func frames(during from: Double, _ to: Double, delays: [Double]) -> (first: Int, last: Int, offset: Double)? {
        var start = 0.0, first: Int?, offset = 0.0, last: Int?
        for (index, delay) in delays.enumerated() {
            let end = start + delay
            if end > from, start < to {
                if first == nil { first = index; offset = start }
                last = index
            }
            if start >= to { break }
            start = end
        }
        guard let first, let last else { return nil }
        return (first, last, offset)
    }

    /// Work allowed for converting the GIF clips of one edit (#586): frames, and frames × pixels (about 70 s of a
    /// 720p GIF at 50 fps).
    public static let maxGIFClipFrames = 6_000
    public static let maxGIFClipPixelFrames = 4_000_000_000.0

    /// The frame showing at `time` for frames of these delays: the last one starting at or before it.
    public static func frameIndex(at time: Double, delays: [Double]) -> Int {
        var start = 0.0
        for (index, delay) in delays.enumerated() {
            if time < start + delay { return index }
            start += delay
        }
        return max(delays.count - 1, 0)
    }

    /// Columns and rows for `count` frames: as square as possible, wider than tall.
    public static func grid(count: Int) -> (columns: Int, rows: Int) {
        let n = max(count, 1)
        let columns = Int(Double(n).squareRoot().rounded(.up))
        return (columns, (n + columns - 1) / columns)
    }

    /// One frame's size in the sheet for a picture of `width`×`height`: kept in shape, its longer side `tileWidth`.
    public static func tileSize(width: Double, height: Double) -> (width: Double, height: Double) {
        guard width > 0, height > 0 else { return (tileWidth, (tileWidth * 9 / 16).rounded()) }
        let scale = tileWidth / max(width, height)
        // A sliver of a video (1×10000) still gets a tile one can see.
        return (max((width * scale).rounded(), 16), max((height * scale).rounded(), 16))
    }
}
