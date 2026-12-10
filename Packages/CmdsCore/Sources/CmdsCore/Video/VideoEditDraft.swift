import Foundation

/// What the preview pane's editing bar holds (#562), turned into a `VideoEdit` on export. Kept apart from the
/// controls so the mapping is tested (and the same choices can be offered by the Rust version).
public struct VideoEditDraft: Equatable, Sendable {
    /// The output choices the bar offers.
    public enum Target: String, CaseIterable, Sendable {
        case mp4, mp4HEVC, mov, gif

        public var format: VideoEdit.Format {
            switch self {
            case .mp4, .mp4HEVC: return .mp4
            case .mov: return .mov
            case .gif: return .gif
            }
        }

        public var codec: VideoEdit.Codec? {
            switch self {
            case .mp4, .mov: return .h264
            case .mp4HEVC: return .hevc
            case .gif: return nil
            }
        }
    }

    /// `nil`: the first clip's shape.
    public static let shapes: [String?] = [nil, "16:9", "9:16", "1:1", "4:5"]

    public var clips: [VideoEdit.Clip]
    public var text = ""
    public var textPosition: VideoEdit.Position = .bottom
    public var subtitles: String?
    public var shape: String?
    public var fit: VideoEdit.Fit = .fit
    public var target: Target = .mp4
    public var volume = 1.0
    public var removeSilence = false
    public var music: String?
    public var musicVolume = 0.3

    public init(source: String) {
        clips = [VideoEdit.Clip(source: source)]
    }

    /// The edit for `output`. `overwrite`: the user chose to replace that file (the save panel asked them).
    public func edit(output: String, overwrite: Bool) -> VideoEdit {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return VideoEdit(
            clips: clips,
            texts: words.isEmpty ? nil : [VideoEdit.TextOverlay(text: words, position: textPosition,
                                                                 background: textPosition == .bottom ? true : nil)],
            subtitles: subtitles,
            music: music.map { VideoEdit.Music(path: $0, volume: musicVolume) },
            removeSilence: removeSilence ? VideoEdit.SilenceRemoval() : nil,
            volume: volume == 1 ? nil : volume,
            output: VideoEdit.Output(path: output, format: target.format, codec: target.codec, aspect: shape,
                                     fit: shape == nil ? nil : fit, overwrite: overwrite ? true : nil))
    }

    /// `/v/talk.mov` → `talk-edit.mp4` (the save panel's suggestion, next to the source).
    public func suggestedName() -> String {
        let source = clips.first?.source ?? "video"
        let base = ((source as NSString).lastPathComponent as NSString).deletingPathExtension
        return "\(base)-edit.\(target.format.extensions[0])"
    }
}
