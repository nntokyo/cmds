import AppKit
import AVFoundation
import CmdsCore
import ImageIO
import QuartzCore
import UniformTypeIdentifiers

/// Renders a `VideoEdit` (#562) with AVFoundation: no external tools. Sources are only read; the output is written to
/// a temporary file next to it and moved into place when complete, so a failed or cancelled render leaves nothing
/// half-written behind (and an existing file is replaced only with `overwrite`).
struct VideoRenderer {
    let edit: VideoEdit
    /// 0...1, from any thread.
    var progress: @Sendable (Double) -> Void = { _ in }
    /// The first pass of a two-pass render (HDR with text): the final output is a GIF, so its limits apply here
    /// already, before a long intermediate is made.
    var limitsOfGIF: (fps: Double, size: VideoGeometry.Size)?

    struct Result: Sendable {
        let duration: Double
        let bytes: Int64
    }

    private static let timescale: CMTimeScale = 600

    private static func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: timescale) }

    // MARK: - Checks

    /// A readable regular file (not a folder, device or socket).
    static func checkReadable(_ path: String, what: String) throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
            throw VideoEditError("\(what): no such file: \(path)")
        }
        guard !isDirectory.boolValue else { throw VideoEditError("\(what): \(path) is a folder") }
        guard FileManager.default.isReadableFile(atPath: path) else { throw VideoEditError("\(what): cannot read \(path)") }
        // stat() follows symbolic links: a link to a device, pipe or socket is refused like the thing itself.
        var info = stat()
        guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw VideoEditError("\(what): \(path) is not a file")
        }
    }

    /// The output's folder exists and is writable; an existing file is only replaced with `overwrite`.
    static func checkOutput(_ output: VideoEdit.Output) throws {
        let folder = (output.path as NSString).deletingLastPathComponent
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw VideoEditError("output: the folder \(folder) does not exist")
        }
        guard FileManager.default.isWritableFile(atPath: folder) else { throw VideoEditError("output: cannot write to \(folder)") }
        if FileManager.default.fileExists(atPath: output.path, isDirectory: &isDirectory) {
            if isDirectory.boolValue { throw VideoEditError("output: \(output.path) is a folder") }
            if output.overwrite != true {
                throw VideoEditError("output: \(output.path) exists (set overwrite to replace it)")
            }
        }
    }

    /// Everything that can be checked before any work: the edit's shape, the files and the output's place.
    static func preflight(_ edit: VideoEdit) throws {
        try edit.validate()
        for (index, clip) in edit.clips.enumerated() { try checkReadable(clip.source, what: "clip \(index + 1)") }
        if let subtitles = edit.subtitles {
            try checkReadable(subtitles, what: "subtitles")
            var info = stat()
            guard stat(subtitles, &info) == 0, info.st_size <= VideoEditLimits.maxSubtitleBytes else {
                throw VideoEditError("subtitles: the file is larger than 2 MB")
            }
        }
        if let music = edit.music { try checkReadable(music.path, what: "music") }
        try checkOutput(edit.output)
    }

    // MARK: - Info

    static func info(path: String) async throws -> VideoInfo {
        try checkReadable(path, what: "video")
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        let duration = try await asset.load(.duration).seconds
        var width = 0, height = 0
        var fps: Double?
        var videoCodec: String?
        if let track = try await asset.loadTracks(withMediaType: .video).first {
            let size = try await orientedSize(of: track)
            width = Int(size.width.rounded())
            height = Int(size.height.rounded())
            let rate = try await track.load(.nominalFrameRate)
            fps = rate > 0 ? Double(rate) : nil
            videoCodec = try await codec(of: track)
        }
        let audio = try await asset.loadTracks(withMediaType: .audio).first
        let audioCodec: String? = if let audio { try await codec(of: audio) } else { nil }
        let bytes = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value ?? 0
        guard duration.isFinite, duration > 0 || width > 0 else { throw VideoEditError("\(path) is not a video or audio file") }
        return VideoInfo(path: path, duration: duration.isFinite ? duration : 0, width: width, height: height, fps: fps,
                         videoCodec: videoCodec, audioCodec: audioCodec, hasAudio: audio != nil, bytes: bytes)
    }

    private static func codec(of track: AVAssetTrack) async throws -> String? {
        guard let description = try await track.load(.formatDescriptions).first else { return nil }
        let code = CMFormatDescriptionGetMediaSubType(description)
        let names: [FourCharCode: String] = [
            kCMVideoCodecType_H264: "h264", kCMVideoCodecType_HEVC: "hevc", kCMVideoCodecType_AppleProRes422: "prores",
            kAudioFormatMPEG4AAC: "aac", kAudioFormatLinearPCM: "pcm", kAudioFormatMPEGLayer3: "mp3",
        ]
        if let name = names[code] { return name }
        let chars = [24, 16, 8, 0].map { Character(UnicodeScalar(UInt8((code >> $0) & 0xFF))) }
        return String(chars).trimmingCharacters(in: .whitespaces)
    }

    /// The picture's size as shown: natural size turned by the track's transform.
    private static func orientedSize(of track: AVAssetTrack) async throws -> CGSize {
        let natural = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let rect = CGRect(origin: .zero, size: natural).applying(transform)
        return CGSize(width: abs(rect.width), height: abs(rect.height))
    }

    // MARK: - Render

    func render() async throws -> Result {
        try Self.preflight(edit)
        progress(0)
        let hasOverlays = !(edit.texts ?? []).isEmpty || edit.subtitles != nil
        if hasOverlays, limitsOfGIF == nil, try await Self.anyHDR(edit.clips.map(\.source)) {
            return try await renderHDRWithOverlays()
        }
        let output = edit.output
        let format = output.resolvedFormat ?? .mp4

        // Sources: each file opened once.
        var assets: [String: AVURLAsset] = [:]
        for clip in edit.clips where assets[clip.source] == nil {
            assets[clip.source] = AVURLAsset(url: URL(fileURLWithPath: clip.source),
                                             options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        }
        struct Source {
            let video: AVAssetTrack
            let audio: AVAssetTrack?
            let size: CGSize
            let natural: CGSize
            let transform: CGAffineTransform
            let fps: Float
        }
        var sources: [Source] = []
        var durations: [Double] = []
        for (index, clip) in edit.clips.enumerated() {
            let asset = assets[clip.source]!
            guard let video = try await asset.loadTracks(withMediaType: .video).first else {
                throw VideoEditError("clip \(index + 1): \((clip.source as NSString).lastPathComponent) has no picture")
            }
            sources.append(Source(video: video, audio: try await asset.loadTracks(withMediaType: .audio).first,
                                  size: try await Self.orientedSize(of: video),
                                  natural: try await video.load(.naturalSize),
                                  transform: try await video.load(.preferredTransform),
                                  fps: try await video.load(.nominalFrameRate)))
            durations.append(try await asset.load(.duration).seconds)
        }
        try Task.checkCancellation()

        let ranges = try VideoTimeline.clipRanges(edit.clips, durations: durations)
        var kept: [[ClosedRange<Double>]]?
        if let silence = edit.removeSilence {
            var parts: [[ClosedRange<Double>]] = []
            for (index, range) in ranges.enumerated() {
                if let audio = sources[index].audio {
                    let window = 0.05
                    let levels = try await Self.levels(of: audio, in: assets[edit.clips[index].source]!, range: range, window: window)
                    parts.append(VideoSilence.keptRanges(levels: levels, window: window, range: range, options: silence))
                } else {
                    parts.append([range])
                }
                progress(0.1 * Double(index + 1) / Double(ranges.count))
            }
            kept = parts
        }
        let segments = VideoTimeline.segments(ranges: ranges, kept: kept)
        guard let total = segments.last?.outputEnd, total > 0.05 else {
            throw VideoEditError("nothing is left to render (every part was cut as silence?)")
        }
        if format == .gif || limitsOfGIF != nil, total > VideoEditLimits.maxGIFSeconds {
            throw VideoEditError(String(format: "a GIF can be at most %.0f s (this edit is %.1f s); render mp4 instead",
                                        VideoEditLimits.maxGIFSeconds, total))
        }

        // The timeline.
        let composition = AVMutableComposition()
        guard let videoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let audioTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw VideoEditError("could not set up the video") }
        let first = sources[0]
        let renderSize = VideoGeometry.renderSize(source: .init(width: first.size.width, height: first.size.height), output: output)
        let frame = CGSize(width: renderSize.width, height: renderSize.height)
        if format == .gif || limitsOfGIF != nil {
            let gifSize = limitsOfGIF?.size ?? renderSize
            let frames = (total * (limitsOfGIF?.fps ?? output.fps ?? 10)).rounded(.up)
            let pixels = gifSize.width * gifSize.height * frames
            guard max(gifSize.width, gifSize.height) <= Double(VideoEditLimits.maxGIFSide),
                  pixels <= Double(VideoEditLimits.maxGIFPixels) else {
                throw VideoEditError("this GIF would be too large (\(Int(gifSize.width))×\(Int(gifSize.height)), \(Int(frames)) frames): "
                                     + "make it smaller, shorter or fewer fps, or render mp4 instead")
            }
        }
        let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: videoTrack)
        let audioParameters = AVMutableAudioMixInputParameters(track: audioTrack)
        var cursor = CMTime.zero
        var hasSound = false
        for segment in segments {
            let source = sources[segment.clip]
            let range = CMTimeRange(start: Self.time(segment.sourceStart), duration: Self.time(segment.duration))
            try videoTrack.insertTimeRange(range, of: source.video, at: cursor)
            if let audio = source.audio {
                try audioTrack.insertTimeRange(range, of: audio, at: cursor)
                hasSound = true
            }
            layerInstruction.setTransform(Self.transform(natural: source.natural, preferred: source.transform,
                                                         in: frame, fit: output.fit ?? .fit), at: cursor)
            let volume = Float((edit.clips[segment.clip].volume ?? 1) * (edit.volume ?? 1))
            audioParameters.setVolume(volume, at: cursor)
            cursor = cursor + range.duration
        }
        let length = cursor
        if !hasSound { composition.removeTrack(audioTrack) }
        var mixParameters: [AVAudioMixInputParameters] = hasSound ? [audioParameters] : []
        if let music = edit.music {
            mixParameters.append(try await addMusic(music, to: composition, length: length))
        }
        try Task.checkCancellation()

        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: length)
        instruction.layerInstructions = [layerInstruction]
        instruction.backgroundColor = CGColor(gray: 0, alpha: 1)
        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = frame
        let fps = first.fps > 0 ? min(max(Double(first.fps), 24), 60) : 30
        videoComposition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(fps.rounded()))
        videoComposition.instructions = [instruction]
        let overlays = try overlayLayers(size: frame, total: length.seconds)
        if !overlays.isEmpty {
            let parent = CALayer(), videoLayer = CALayer()
            parent.frame = CGRect(origin: .zero, size: frame)
            videoLayer.frame = parent.frame
            parent.addSublayer(videoLayer)
            overlays.forEach(parent.addSublayer)
            videoComposition.animationTool = AVVideoCompositionCoreAnimationTool(postProcessingAsVideoLayer: videoLayer, in: parent)
        }
        // HDR sources (iPhone videos are HLG): Core Animation overlays, H.264 and GIF are SDR, and an HDR frame under
        // an overlay came out blank. Render those in Rec. 709 so AVFoundation tone-maps; HEVC without overlays keeps
        // the source's colour.
        if !overlays.isEmpty || format == .gif || (output.codec ?? .h264) == .h264 {
            videoComposition.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
            videoComposition.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
            videoComposition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        }
        let audioMix: AVMutableAudioMix? = mixParameters.isEmpty ? nil : {
            let mix = AVMutableAudioMix()
            mix.inputParameters = mixParameters
            return mix
        }()

        // Export next to the output (or to a temporary movie for a GIF), then move into place.
        let finalURL = URL(fileURLWithPath: output.path)
        let folder = finalURL.deletingLastPathComponent()
        let token = UUID().uuidString.prefix(8)
        let movieURL = format == .gif
            ? FileManager.default.temporaryDirectory.appendingPathComponent("cmds-video-\(token).mp4")
            : folder.appendingPathComponent(".\(finalURL.deletingPathExtension().lastPathComponent).cmds-\(token).\(finalURL.pathExtension)")
        Self.temporaryFiles.add(movieURL)
        defer { Self.temporaryFiles.remove(movieURL) }
        let exportShare = format == .gif ? 0.6 : 0.9
        let base = edit.removeSilence == nil ? 0.0 : 0.1
        try await export(composition, video: videoComposition, audio: audioMix, to: movieURL,
                         type: format == .mov ? .mov : .mp4, codec: format == .gif ? .h264 : output.codec ?? .h264) {
            self.progress(base + (exportShare - base) * $0)
        }
        if format == .gif {
            let gifURL = folder.appendingPathComponent(".\(finalURL.deletingPathExtension().lastPathComponent).cmds-\(token).gif")
            Self.temporaryFiles.add(gifURL)
            defer { Self.temporaryFiles.remove(gifURL) }
            try await writeGIF(from: movieURL, to: gifURL, fps: output.fps ?? 10, duration: length.seconds) {
                self.progress(exportShare + (1 - exportShare) * $0)
            }
            try Task.checkCancellation()
            try Self.moveIntoPlace(gifURL, finalURL, overwrite: output.overwrite == true)
        } else {
            try Task.checkCancellation()
            try Self.moveIntoPlace(movieURL, finalURL, overwrite: output.overwrite == true)
        }
        progress(1)
        let bytes = (try? FileManager.default.attributesOfItem(atPath: finalURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        return Result(duration: length.seconds, bytes: bytes)
    }

    /// Turn the source upright (its natural transform, moved back to the origin), scale it to fit or fill the frame,
    /// centre it.
    static func transform(natural size: CGSize, preferred: CGAffineTransform, in frame: CGSize,
                          fit: VideoEdit.Fit) -> CGAffineTransform {
        let turned = CGRect(origin: .zero, size: size).applying(preferred)
        let upright = preferred.concatenating(CGAffineTransform(translationX: -turned.minX, y: -turned.minY))
        let placement = VideoGeometry.placement(of: .init(width: turned.width, height: turned.height),
                                                in: .init(width: frame.width, height: frame.height), fit: fit)
        return upright
            .concatenating(CGAffineTransform(scaleX: placement.scale, y: placement.scale))
            .concatenating(CGAffineTransform(translationX: placement.x, y: placement.y))
    }

    /// Whether any source has HDR video (iPhone videos are HLG).
    private static func anyHDR(_ paths: [String]) async throws -> Bool {
        for path in Set(paths) {
            let asset = AVURLAsset(url: URL(fileURLWithPath: path))
            for track in try await asset.loadTracks(withMediaType: .video)
            where try await track.load(.mediaCharacteristics).contains(.containsHDRVideo) {
                return true
            }
        }
        return false
    }

    /// Core Animation overlays draw nothing over HDR frames (the picture came out blank): render the edit without
    /// text first, in SDR (H.264, Rec. 709), to a temporary file, then put the text and subtitles on that.
    private func renderHDRWithOverlays() async throws -> Result {
        let intermediate = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmds-video-\(UUID().uuidString.prefix(8))-sdr.mp4")
        Self.temporaryFiles.add(intermediate)
        defer { Self.temporaryFiles.remove(intermediate) }
        // The final size, worked out once from the first clip as a single pass would: both passes use it, so the
        // intermediate is never bigger than the result and the second pass does not resize (a GIF's default width
        // would otherwise shrink a width that was asked for).
        let asset = AVURLAsset(url: URL(fileURLWithPath: edit.clips[0].source))
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw VideoEditError("clip 1: \((edit.clips[0].source as NSString).lastPathComponent) has no picture")
        }
        let oriented = try await Self.orientedSize(of: track)
        let size = VideoGeometry.renderSize(source: .init(width: oriented.width, height: oriented.height), output: edit.output)
        var first = edit
        first.output.aspect = nil
        first.output.width = Int(size.width)
        first.output.height = Int(size.height)
        first.texts = nil
        first.subtitles = nil
        first.output.path = intermediate.path
        first.output.format = .mp4
        first.output.codec = .h264
        first.output.fps = nil
        first.output.overwrite = true
        var pass = VideoRenderer(edit: first)
        if edit.output.resolvedFormat == .gif { pass.limitsOfGIF = (edit.output.fps ?? 10, size) }
        let report = progress
        pass.progress = { report($0 * 0.5) }
        _ = try await pass.render()
        try Task.checkCancellation()
        var second = edit
        second.clips = [VideoEdit.Clip(source: intermediate.path)]
        second.music = nil
        second.removeSilence = nil
        second.volume = nil
        second.output.aspect = nil
        second.output.width = Int(size.width)
        second.output.height = Int(size.height)
        second.output.fit = nil
        var last = VideoRenderer(edit: second)
        last.progress = { report(0.5 + $0 * 0.5) }
        return try await last.render()
    }

    /// The temporary files of renders in progress, so quitting cmds can remove them (a render's own cleanup never
    /// runs when the app exits under it).
    static let temporaryFiles = TemporaryFiles()

    final class TemporaryFiles: @unchecked Sendable {
        private let lock = NSLock()
        private var urls: Set<URL> = []

        func add(_ url: URL) { lock.withLock { _ = urls.insert(url) } }

        /// Forgets the file and deletes it if it is still there (moved into place: nothing to delete).
        func remove(_ url: URL) {
            lock.withLock { _ = urls.remove(url) }
            try? FileManager.default.removeItem(at: url)
        }

        func removeAll() {
            let all = lock.withLock { () -> Set<URL> in defer { urls = [] }; return urls }
            for url in all { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// Without `overwrite`, a file that appeared at the destination during the render is kept: the rename is
    /// exclusive and fails instead of replacing it.
    private static func moveIntoPlace(_ temporary: URL, _ destination: URL, overwrite: Bool) throws {
        if overwrite, FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporary)
        } else if renamex_np(temporary.path, destination.path, UInt32(RENAME_EXCL)) != 0 {
            if errno == EEXIST { throw VideoEditError("output: \(destination.path) exists (set overwrite to replace it)") }
            throw VideoEditError("output: could not write \(destination.path): \(String(cString: strerror(errno)))")
        }
    }

    // MARK: Sound

    /// The sound level of `range` in windows of `window` seconds (dBFS, mono mix).
    private static func levels(of track: AVAssetTrack, in asset: AVAsset, range: ClosedRange<Double>,
                               window: Double) async throws -> [Double] {
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: time(range.lowerBound), end: time(range.upperBound))
        let sampleRate = 16_000.0
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
            AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
        ]
        let trackOutput = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        trackOutput.alwaysCopiesSampleData = false
        reader.add(trackOutput)
        guard reader.startReading() else { throw VideoEditError("could not read the sound: \(reader.error?.localizedDescription ?? "")") }
        let perWindow = Int(sampleRate * window)
        var levels: [Double] = []
        var pending: [Float] = []
        pending.reserveCapacity(perWindow * 2)
        while let buffer = trackOutput.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            var samples = [Float](repeating: 0, count: length / MemoryLayout<Float>.size)
            samples.withUnsafeMutableBytes { raw in
                _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: raw.baseAddress!)
            }
            pending.append(contentsOf: samples)
            while pending.count >= perWindow {
                levels.append(VideoSilence.decibels(rms: pending[0..<perWindow]))
                pending.removeFirst(perWindow)
            }
        }
        if !pending.isEmpty { levels.append(VideoSilence.decibels(rms: pending)) }
        if reader.status == .failed { throw VideoEditError("could not read the sound: \(reader.error?.localizedDescription ?? "")") }
        return levels
    }

    /// Background music on its own track, repeated to the video's length, at its volume, fading out at the end.
    private func addMusic(_ music: VideoEdit.Music, to composition: AVMutableComposition,
                          length: CMTime) async throws -> AVAudioMixInputParameters {
        let asset = AVURLAsset(url: URL(fileURLWithPath: music.path))
        guard let source = try await asset.loadTracks(withMediaType: .audio).first else {
            throw VideoEditError("music: \((music.path as NSString).lastPathComponent) has no sound")
        }
        let musicLength = try await asset.load(.duration)
        guard musicLength.seconds >= 1,
              let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw VideoEditError("music: the file is shorter than 1 second") }
        var at = CMTime.zero
        while at < length {
            try Task.checkCancellation()
            let piece = CMTimeMinimum(musicLength, length - at)
            try track.insertTimeRange(CMTimeRange(start: .zero, duration: piece), of: source, at: at)
            at = at + piece
        }
        let parameters = AVMutableAudioMixInputParameters(track: track)
        let volume = Float(music.volume ?? 0.3)
        parameters.setVolume(volume, at: .zero)
        let fade = min(music.fadeOut ?? 2, length.seconds / 2)
        if fade > 0 {
            parameters.setVolumeRamp(fromStartVolume: volume, toEndVolume: 0,
                                     timeRange: CMTimeRange(start: length - Self.time(fade), duration: Self.time(fade)))
        }
        return parameters
    }

    // MARK: Text

    /// Text overlays and subtitle cues as layers shown only during their time (Core Animation: origin bottom left).
    private func overlayLayers(size: CGSize, total: Double) throws -> [CALayer] {
        var layers: [CALayer] = []
        for text in edit.texts ?? [] {
            guard let showing = VideoTimeline.showing(start: text.start, end: text.end, total: total) else { continue }
            layers.append(Self.textLayer(text.text, in: size, position: text.position ?? .bottom, size: text.size ?? 0.06,
                                         color: text.color.flatMap(VideoColor.init(hex:)), background: text.background ?? false,
                                         showing: showing))
        }
        if let path = edit.subtitles {
            try Self.checkReadable(path, what: "subtitles")
            let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
            defer { try? handle.close() }
            let data = try handle.read(upToCount: VideoEditLimits.maxSubtitleBytes + 1) ?? Data()
            guard data.count <= VideoEditLimits.maxSubtitleBytes else { throw VideoEditError("subtitles: the file is larger than 2 MB") }
            let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
            let cues = try SubtitleFile.parse(text)
            guard cues.count <= VideoEditLimits.maxSubtitleCues else {
                throw VideoEditError("subtitles: more than \(VideoEditLimits.maxSubtitleCues) cues")
            }
            for cue in cues {
                guard let showing = VideoTimeline.showing(start: cue.start, end: cue.end, total: total) else { continue }
                layers.append(Self.textLayer(String(cue.text.prefix(VideoEditLimits.maxTextLength)), in: size, position: .bottom, size: 0.05, color: nil, background: true,
                                             showing: showing))
            }
        }
        return layers
    }

    private static func textLayer(_ string: String, in frame: CGSize, position: VideoEdit.Position, size: Double,
                                  color: VideoColor?, background: Bool, showing: ClosedRange<Double>) -> CALayer {
        let fontSize = max(10, frame.height * size)
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let foreground = color.map { NSColor(srgbRed: $0.red, green: $0.green, blue: $0.blue, alpha: 1) } ?? .white
        let attributed = NSAttributedString(string: string, attributes: [
            .font: font, .foregroundColor: foreground, .paragraphStyle: paragraph,
        ])
        let maxWidth = frame.width * 0.9
        let measured = attributed.boundingRect(with: CGSize(width: maxWidth, height: frame.height),
                                               options: [.usesLineFragmentOrigin, .usesFontLeading])
        let padding = background ? fontSize * 0.35 : 0
        let width = min(maxWidth, ceil(measured.width)) + padding * 2
        // Never taller than the picture: lines past it would not show anyway.
        let height = min(ceil(measured.height) + padding * 2, frame.height)
        let margin = frame.height * 0.06
        let y: CGFloat = switch position {
        case .top: frame.height - margin - height
        case .center: (frame.height - height) / 2
        case .bottom: margin
        }
        let box = CALayer()
        box.frame = CGRect(x: (frame.width - width) / 2, y: y, width: width, height: height)
        if background {
            box.backgroundColor = CGColor(gray: 0, alpha: 0.6)
            box.cornerRadius = fontSize * 0.25
        }
        // CATextLayer draws nothing in an export's animation tool: draw the text into an image instead.
        let layer = CALayer()
        layer.frame = CGRect(x: padding, y: padding, width: width - padding * 2, height: height - padding * 2)
        layer.contents = textImage(attributed, size: layer.frame.size, shadow: !background, fontSize: fontSize)
        layer.contentsGravity = .resize
        box.addSublayer(layer)
        box.opacity = 0
        let show = CABasicAnimation(keyPath: "opacity")
        show.fromValue = 1
        show.toValue = 1
        show.beginTime = AVCoreAnimationBeginTimeAtZero + showing.lowerBound
        show.duration = showing.upperBound - showing.lowerBound
        show.isRemovedOnCompletion = true
        box.add(show, forKey: "show")
        return box
    }

    /// The text drawn at 2x into a transparent image, with a dark shadow when it has no band behind it.
    private static func textImage(_ text: NSAttributedString, size: CGSize, shadow: Bool, fontSize: CGFloat) -> CGImage? {
        // 2x for sharp text on ordinary sizes; 1x on large frames keeps the bitmap small.
        let scale: CGFloat = max(size.width, size.height) > 2160 ? 1 : 2
        let pixels = CGSize(width: max(1, ceil(size.width * scale)), height: max(1, ceil(size.height * scale)))
        guard let context = CGContext(data: nil, width: Int(pixels.width), height: Int(pixels.height), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        defer { NSGraphicsContext.current = previous }
        let drawn = NSMutableAttributedString(attributedString: text)
        if shadow {
            let dropShadow = NSShadow()
            dropShadow.shadowColor = NSColor(white: 0, alpha: 0.9)
            dropShadow.shadowBlurRadius = max(2, fontSize * 0.1)
            dropShadow.shadowOffset = .zero
            drawn.addAttribute(.shadow, value: dropShadow, range: NSRange(location: 0, length: drawn.length))
        }
        drawn.draw(with: CGRect(origin: .zero, size: size), options: [.usesLineFragmentOrigin, .usesFontLeading])
        return context.makeImage()
    }

    // MARK: Export

    private func export(_ asset: AVAsset, video: AVVideoComposition, audio: AVAudioMix?, to url: URL, type: AVFileType,
                        codec: VideoEdit.Codec, progress: @escaping @Sendable (Double) -> Void) async throws {
        let preset = codec == .hevc ? AVAssetExportPresetHEVCHighestQuality : AVAssetExportPresetHighestQuality
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw VideoEditError("this Mac cannot export \(codec.rawValue)")
        }
        session.outputURL = url
        session.outputFileType = type
        session.videoComposition = video
        session.audioMix = audio
        session.shouldOptimizeForNetworkUse = type == .mp4
        let box = UncheckedSession(session: session)
        let watcher = Task {
            while !Task.isCancelled {
                progress(Double(box.session.progress))
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
        defer { watcher.cancel() }
        await withTaskCancellationHandler {
            await box.session.export()
        } onCancel: {
            box.session.cancelExport()
        }
        try Task.checkCancellation()
        switch session.status {
        case .completed: return
        case .cancelled: throw CancellationError()
        default: throw VideoEditError("export failed: \(session.error?.localizedDescription ?? "unknown error")")
        }
    }

    /// Frames of the rendered movie at `fps`, written as a looping GIF.
    private func writeGIF(from movie: URL, to url: URL, fps: Double, duration: Double,
                          progress: @escaping @Sendable (Double) -> Void) async throws {
        let asset = AVURLAsset(url: movie)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let tolerance = CMTime(seconds: 0.5 / fps, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        let count = max(1, Int((duration * fps).rounded(.down)))
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, count, nil) else {
            throw VideoEditError("could not write the GIF")
        }
        CGImageDestinationSetProperties(destination, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0],
        ] as CFDictionary)
        let frameProperties = [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1 / fps, kCGImagePropertyGIFUnclampedDelayTime: 1 / fps],
        ] as CFDictionary
        let times = (0..<count).map { CMTime(seconds: Double($0) / fps, preferredTimescale: 600) }
        var written = 0
        for await result in generator.images(for: times) {
            try Task.checkCancellation()
            if let image = try? result.image {
                CGImageDestinationAddImage(destination, image, frameProperties)
                written += 1
            }
            progress(Double(written) / Double(count))
        }
        guard written > 0, CGImageDestinationFinalize(destination) else { throw VideoEditError("could not write the GIF") }
    }
}

/// AVAssetExportSession is not Sendable; it is only touched for progress, export and cancel, which it allows from
/// any thread.
private final class UncheckedSession: @unchecked Sendable {
    let session: AVAssetExportSession
    init(session: AVAssetExportSession) { self.session = session }
}
