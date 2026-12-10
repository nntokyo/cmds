import Foundation

/// What `video.info` says about a file (#562).
public struct VideoInfo: Codable, Sendable, Equatable {
    public var path: String
    public var duration: Double
    /// As shown (after rotation); 0 for a file without video.
    public var width: Int
    public var height: Int
    public var fps: Double?
    public var videoCodec: String?
    public var audioCodec: String?
    public var hasAudio: Bool
    public var bytes: Int64

    public init(path: String, duration: Double, width: Int, height: Int, fps: Double?, videoCodec: String?,
                audioCodec: String?, hasAudio: Bool, bytes: Int64) {
        self.path = path
        self.duration = duration
        self.width = width
        self.height = height
        self.fps = fps
        self.videoCodec = videoCodec
        self.audioCodec = audioCodec
        self.hasAudio = hasAudio
        self.bytes = bytes
    }
}

/// A render started with `video.render` (#562): renders run in the app, one at a time, and are asked about with
/// `video.status` (each call can wait for the end).
public struct VideoJobStatus: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable {
        case queued, rendering, done, failed, cancelled

        public var finished: Bool { self == .done || self == .failed || self == .cancelled }
    }

    public var id: String
    public var state: State
    /// 0...1 while rendering.
    public var progress: Double
    public var output: String
    /// The output's length in seconds, once known.
    public var duration: Double?
    public var bytes: Int64?
    public var error: String?
    /// Jobs started before this one that still wait or render.
    public var waitingFor: Int?
    /// What the finished render left out (texts or subtitle cues after the end, #581).
    public var notes: [String]?

    public init(id: String, state: State, progress: Double, output: String, duration: Double? = nil,
                bytes: Int64? = nil, error: String? = nil, waitingFor: Int? = nil) {
        self.id = id
        self.state = state
        self.progress = progress
        self.output = output
        self.duration = duration
        self.bytes = bytes
        self.error = error
        self.waitingFor = waitingFor
    }

    /// One line for people: "v1a2b done: /path/out.mp4 (12.4 s, 3.2 MB)".
    public var summary: String {
        switch state {
        case .queued:
            return "\(id) waiting" + (waitingFor.map { " (\($0) render\($0 == 1 ? "" : "s") before it)" } ?? "") + ": \(output)"
        case .rendering:
            return "\(id) rendering \(Int((progress * 100).rounded()))%: \(output)"
        case .done:
            var details: [String] = []
            if let duration { details.append(String(format: "%.1f s", duration)) }
            if let bytes { details.append(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) }
            return "\(id) done: \(output)" + (details.isEmpty ? "" : " (\(details.joined(separator: ", ")))")
                + (notes ?? []).map { ". Note: \($0)" }.joined()
        case .failed:
            return "\(id) failed: \(error ?? "unknown error")"
        case .cancelled:
            return "\(id) cancelled: \(output)"
        }
    }
}

public enum VideoJobLimits {
    /// Waiting and rendering jobs at once; more are refused.
    public static let maxPending = 8
    /// Longest a `video.render` / `video.status` call waits for the end before answering with the progress.
    public static let maxWait = 300.0
}

/// A contact sheet written by `video.frames` (#572).
public struct VideoFrameSheet: Codable, Equatable, Sendable {
    /// The JPEG, in a temporary folder (sheets older than a day are removed when the next one is made).
    public var path: String
    /// Seconds into the video of each frame, left to right, top to bottom.
    public var times: [Double]
    public var columns: Int
    public var rows: Int

    public init(path: String, times: [Double], columns: Int, rows: Int) {
        self.path = path
        self.times = times
        self.columns = columns
        self.rows = rows
    }
}
