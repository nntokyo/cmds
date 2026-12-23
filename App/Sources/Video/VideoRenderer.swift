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
        var notes: [String] = []
    }

    private static let timescale: CMTimeScale = 600

    private static func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: timescale) }

    // MARK: - Checks

    /// Runs `body` (loading a file's tracks or length): AVFoundation's own errors ("The operation could not be
    /// completed", "開けません") become "clip 2: notes.txt is not a video macOS can read" (#574).
    static func reading<T>(_ path: String, what: String, kind: String = "video",
                           _ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch let error as VideoEditError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // A stopped render: AVFoundation may answer with an error of its own rather than CancellationError.
            if Task.isCancelled { throw CancellationError() }
            throw VideoEditError("\(what): \((path as NSString).lastPathComponent) is not \(kind) macOS can read")
        }
    }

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

    // MARK: - Contact sheet

    /// Where contact sheets go: a folder of their own in the user's temporary folder.
    static var framesFolder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("cmds-video-frames", isDirectory: true)
    }

    /// `count` frames taken evenly through the video at `path`, in a grid with each frame's time, as a JPEG (#572).
    /// With `at`, frames at those times instead (#579).
    static func contactSheet(path: String, count: Int, at wanted: [Double]? = nil) async throws -> VideoFrameSheet {
        try checkReadable(path, what: "video")
        let name = (path as NSString).lastPathComponent
        // GIFs through ImageIO: AVFoundation cannot read them, not even the ones video_edit writes (#583).
        let gif = try GIFFile.open(path, what: "video")
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        let shown: CGSize, duration: Double
        if let gif {
            // ImageIO decodes a GIF frame at full size before shrinking it: a 30000×30000 canvas (a file under 1 MB)
            // takes gigabytes. Sheets only for GIFs a person would make; video info still reads any.
            guard gif.width <= GIFFile.maxSide, gif.height <= GIFFile.maxSide, gif.width * gif.height <= GIFFile.maxPixels else {
                throw VideoEditError("video: \(name) is \(gif.width)×\(gif.height): contact sheets take GIFs up to "
                                     + "\(GIFFile.maxSide) px a side and 16 million pixels")
            }
            (shown, duration) = (CGSize(width: gif.width, height: gif.height), gif.duration)
        } else {
            (shown, duration) = try await reading(path, what: "video", kind: "a video") {
                guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                    throw VideoEditError("video: \(name) has no picture")
                }
                return (try await orientedSize(of: track), try await asset.load(.duration).seconds)
            }
        }
        let times = try wanted.map { try VideoFrames.checked($0, duration: duration) }
            ?? VideoFrames.times(duration: duration, count: count)
        let tile = VideoFrames.tileSize(width: shown.width, height: shown.height)
        let grid = VideoFrames.grid(count: times.count)

        // One picture per time (nil: none could be made), in the order asked for.
        var images = [CGImage?](repeating: nil, count: times.count)
        if let gif {
            // Each frame decoded once, however many times show it (a one-frame GIF: once, not 24 times).
            var decoded: [Int: CGImage?] = [:]
            for (index, time) in times.enumerated() {
                try Task.checkCancellation()
                let frame = VideoFrames.frameIndex(at: time, delays: gif.delays)
                if decoded[frame] == nil {
                    decoded[frame] = gif.image(at: frame, maxPixels: Int(max(tile.width, tile.height) * 2))
                }
                images[index] = decoded[frame] ?? nil
            }
        } else {
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: tile.width * 2, height: tile.height * 2)
            let tolerance = CMTime(seconds: 0.1, preferredTimescale: 600)
            generator.requestedTimeToleranceBefore = tolerance
            generator.requestedTimeToleranceAfter = tolerance
            let requested = times.map { CMTime(seconds: $0, preferredTimescale: 600) }
            var placed = Set<Int>()
            for await result in generator.images(for: requested) {
                try Task.checkCancellation()
                // Placed by the time it was asked for, not by the order the images come in; the same time asked
                // twice fills both of its places.
                guard let index = requested.indices.first(where: { requested[$0] == result.requestedTime && !placed.contains($0) })
                else { continue }
                placed.insert(index)
                images[index] = try? result.image
            }
        }

        let gap = 4.0, label = 18.0
        let width = Int(Double(grid.columns) * (tile.width + gap) + gap)
        let height = Int(Double(grid.rows) * (tile.height + label + gap) + gap)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw VideoEditError("could not make the contact sheet")
        }
        context.setFillColor(CGColor(gray: 0.12, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for (index, image) in images.enumerated() {
            let column = index % grid.columns, row = index / grid.columns
            // Core Graphics counts from the bottom: the first row is at the top.
            let x = gap + Double(column) * (tile.width + gap)
            let y = Double(height) - Double(row + 1) * (tile.height + label + gap)
            if let image {
                context.draw(image, in: CGRect(x: x, y: y + label, width: tile.width, height: tile.height))
            }
            let previous = NSGraphicsContext.current
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            NSAttributedString(string: VideoEditorBar.clock(times[index]), attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.white,
            ]).draw(at: CGPoint(x: x + 2, y: y + 2))
            NSGraphicsContext.current = previous
        }
        guard let sheet = context.makeImage() else { throw VideoEditError("could not make the contact sheet") }

        let folder = framesFolder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        removeOldSheets(in: folder)
        // A short name: a long one plus the suffix could pass the file system's 255 bytes.
        let stem = String((name as NSString).deletingPathExtension.prefix(60))
        let url = folder.appendingPathComponent("\(stem)-frames-\(UUID().uuidString.prefix(8)).jpg")
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw VideoEditError("could not write the contact sheet") }
        // JPEG: a 24-frame sheet of grainy footage stays well under the 5 MB an agent's image may have (PNG did not).
        CGImageDestinationAddImage(destination, sheet, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw VideoEditError("could not write the contact sheet") }
        return VideoFrameSheet(path: url.path, times: times, columns: grid.columns, rows: grid.rows)
    }

    /// Sheets older than a day: nobody looks at them any more.
    private static func removeOldSheets(in folder: URL) {
        let old = Date().addingTimeInterval(-86_400)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where file.pathExtension == "jpg" || file.pathExtension == "png" {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, modified < old { try? FileManager.default.removeItem(at: file) }
        }
    }

    /// A GIF read with ImageIO (#583): its frames' delays, size and pictures.
    struct GIFFile {
        static let maxSide = 4096
        static let maxPixels = 16_000_000
        /// H.264 (level 5.2) takes up to about 8.9 million pixels a frame: 4096×2160.
        static let maxClipPixels = 4096 * 2160
        let source: CGImageSource
        let delays: [Double]
        let width: Int
        let height: Int
        var duration: Double { delays.reduce(0, +) }

        /// nil when the file is not a GIF (its first bytes); throws when it is one ImageIO cannot read.
        static func open(_ path: String, what: String) throws -> GIFFile? {
            guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
            let magic = (try? handle.read(upToCount: 6)) ?? Data()
            try? handle.close()
            guard magic == Data("GIF87a".utf8) || magic == Data("GIF89a".utf8) else { return nil }
            let name = (path as NSString).lastPathComponent
            guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL,
                                                          [kCGImageSourceShouldCache: false] as CFDictionary),
                  CGImageSourceGetCount(source) > 0,
                  let first = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = first[kCGImagePropertyPixelWidth] as? Int, let height = first[kCGImagePropertyPixelHeight] as? Int
            else { throw VideoEditError("\(what): \(name) is not a GIF macOS can read") }
            let delays = (0..<CGImageSourceGetCount(source)).map { index -> Double in
                let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
                let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
                let delay = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double).flatMap { $0 > 0 ? $0 : nil }
                    ?? gif?[kCGImagePropertyGIFDelayTime] as? Double
                return VideoFrames.gifDelay(delay)
            }
            return GIFFile(source: source, delays: delays, width: width, height: height)
        }

        /// Frames `frames` of the GIF as an H.264 video starting at 0 (#586): each for its delay, transparent parts
        /// black, an even size.
        func writeVideo(to url: URL, frames: ClosedRange<Int>, progress: (Double) -> Void = { _ in }) async throws {
            let width = max(2, self.width + self.width % 2), height = max(2, self.height + self.height % 2)
            let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            ])
            input.expectsMediaDataInRealTime = false
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            ])
            // add(_:) raises an Objective-C exception (the app would crash) when the writer cannot take the input.
            guard writer.canAdd(input) else { throw VideoEditError("could not convert the GIF (\(width)×\(height))") }
            writer.add(input)
            guard writer.startWriting() else { throw VideoEditError("could not convert the GIF: \(writer.error?.localizedDescription ?? "")") }
            writer.startSession(atSourceTime: .zero)
            do {
                var time = 0.0
                for index in frames {
                    while !input.isReadyForMoreMediaData {
                        try Task.checkCancellation()
                        // A writer that failed (a full disk) may never be ready again (#1229).
                        guard writer.status == .writing else {
                            throw VideoEditError("could not convert the GIF: \(writer.error?.localizedDescription ?? "")")
                        }
                        try await Task.sleep(nanoseconds: 5_000_000)
                    }
                    try Task.checkCancellation()
                    // A pool per frame: decoding and drawing autorelease, and the loop may never suspend.
                    let appended = autoreleasepool { () -> Bool in
                        guard let pool = adaptor.pixelBufferPool else { return false }
                        var buffer: CVPixelBuffer?
                        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
                        guard let buffer else { return false }
                        CVPixelBufferLockBaseAddress(buffer, [])
                        if let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
                                                   bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                                   space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                   bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
                            context.setFillColor(CGColor(gray: 0, alpha: 1))
                            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
                            if let image = CGImageSourceCreateImageAtIndex(source, index, [kCGImageSourceShouldCache: false] as CFDictionary) {
                                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                            }
                        }
                        CVPixelBufferUnlockBaseAddress(buffer, [])
                        return adaptor.append(buffer, withPresentationTime: CMTime(seconds: time, preferredTimescale: 600))
                    }
                    guard appended else {
                        throw VideoEditError("could not convert the GIF: \(writer.error?.localizedDescription ?? "")")
                    }
                    time += delays[index]
                    if (index - frames.lowerBound) % 10 == 0 {
                        progress(Double(index - frames.lowerBound + 1) / Double(frames.count))
                    }
                }
                input.markAsFinished()
                writer.endSession(atSourceTime: CMTime(seconds: time, preferredTimescale: 600))
                await writer.finishWriting()
            } catch {
                writer.cancelWriting()
                throw error
            }
            guard writer.status == .completed else {
                throw VideoEditError("could not convert the GIF: \(writer.error?.localizedDescription ?? "")")
            }
        }

        func image(at index: Int, maxPixels: Int) -> CGImage? {
            CGImageSourceCreateThumbnailAtIndex(source, index, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: max(maxPixels, 16),
                kCGImageSourceShouldCacheImmediately: true,
            ] as CFDictionary)
        }
    }

    // MARK: - Info

    static func info(path: String) async throws -> VideoInfo {
        try checkReadable(path, what: "video")
        if let gif = try GIFFile.open(path, what: "video") {
            let bytes = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value ?? 0
            return VideoInfo(path: path, duration: gif.duration, width: gif.width, height: gif.height,
                             fps: gif.duration > 0 ? (Double(gif.delays.count) / gif.duration * 100).rounded() / 100 : nil,
                             videoCodec: "gif", audioCodec: nil, hasAudio: false, bytes: bytes)
        }
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        let duration = try await reading(path, what: "video", kind: "a video or audio file") {
            try await asset.load(.duration).seconds
        }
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
        guard duration.isFinite, duration > 0 || width > 0 else {
            throw VideoEditError("video: \((path as NSString).lastPathComponent) is not a video or audio file")
        }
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
        if let result = try await renderWithGIFClipsAsVideo() { return result }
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
            try await Self.reading(clip.source, what: "clip \(index + 1)", kind: "a video") {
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
        // Layers made off the main thread need their own transaction, committed before the export reads them:
        // without one, whether the text made it into the video depended on timing (#572).
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let overlays: [CALayer], notes: [String]
        do {
            (overlays, notes) = try overlayLayers(size: frame, total: length.seconds)
        } catch {
            CATransaction.commit()
            throw error
        }
        if !overlays.isEmpty {
            let parent = CALayer(), videoLayer = CALayer()
            parent.frame = CGRect(origin: .zero, size: frame)
            videoLayer.frame = parent.frame
            parent.addSublayer(videoLayer)
            overlays.forEach(parent.addSublayer)
            videoComposition.animationTool = AVVideoCompositionCoreAnimationTool(postProcessingAsVideoLayer: videoLayer, in: parent)
        }
        CATransaction.commit()
        CATransaction.flush()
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
        return Result(duration: length.seconds, bytes: bytes, notes: notes)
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
        var seen: Set<String> = []
        for (index, path) in paths.enumerated() where seen.insert(path).inserted {
            let asset = AVURLAsset(url: URL(fileURLWithPath: path))
            let tracks = try await reading(path, what: "clip \(index + 1)", kind: "a video") {
                try await asset.loadTracks(withMediaType: .video)
            }
            for track in tracks where try await track.load(.mediaCharacteristics).contains(.containsHDRVideo) {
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
        let firstTracks = try await Self.reading(edit.clips[0].source, what: "clip 1", kind: "a video") {
            try await asset.loadTracks(withMediaType: .video)
        }
        guard let track = firstTracks.first else {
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

    /// GIF clips (#586): AVFoundation cannot read them, so the part of each GIF the edit uses becomes a temporary
    /// video first (removed after the render) and the edit runs on those. nil when no clip is a GIF. The same file
    /// (also by another path) is converted once; the work of all of them together is capped.
    private func renderWithGIFClipsAsVideo() async throws -> Result? {
        struct Plan { let gif: GIFFile; var from: Double; var to: Double; var index: Int }
        var plans: [String: Plan] = [:]      // by the file's real path
        var real: [String: String] = [:]     // clip source → real path
        for (index, clip) in edit.clips.enumerated() {
            let key = URL(fileURLWithPath: clip.source).resolvingSymlinksInPath().standardizedFileURL.path
            if var plan = plans[key] {
                plan.from = min(plan.from, max(clip.start ?? 0, 0))
                plan.to = max(plan.to, min(clip.end ?? plan.gif.duration, plan.gif.duration))
                plans[key] = plan
                real[clip.source] = key
                continue
            }
            guard let gif = try GIFFile.open(clip.source, what: "clip \(index + 1)") else { continue }
            let name = (clip.source as NSString).lastPathComponent
            guard gif.width <= GIFFile.maxSide, gif.height <= GIFFile.maxSide, gif.width * gif.height <= GIFFile.maxClipPixels else {
                throw VideoEditError("clip \(index + 1): \(name) is \(gif.width)×\(gif.height): GIF clips can be up to "
                                     + "\(GIFFile.maxSide) px a side and 8.8 million pixels (4096×2160)")
            }
            plans[key] = Plan(gif: gif, from: max(clip.start ?? 0, 0), to: min(clip.end ?? gif.duration, gif.duration),
                              index: index)
            real[clip.source] = key
        }
        guard !plans.isEmpty else { return nil }

        // What each conversion takes: the frames its clips use. Checked for all of them before any work.
        var ranges: [String: (first: Int, last: Int, offset: Double)] = [:]
        var frames = 0, pixelFrames = 0.0
        for (key, plan) in plans {
            guard let range = VideoFrames.frames(during: plan.from, plan.to, delays: plan.gif.delays) else {
                throw VideoEditError("clip \(plan.index + 1): nothing of the GIF is left between start and end")
            }
            ranges[key] = range
            frames += range.last - range.first + 1
            pixelFrames += Double(range.last - range.first + 1) * Double(plan.gif.width * plan.gif.height)
        }
        guard frames <= VideoFrames.maxGIFClipFrames, pixelFrames <= VideoFrames.maxGIFClipPixelFrames else {
            throw VideoEditError("the GIF clips are too long to convert (\(frames) frames; at most "
                                 + "\(VideoFrames.maxGIFClipFrames), fewer for big GIFs): trim them with start and end")
        }

        var converted: [String: URL] = [:]
        defer {
            for url in converted.values {
                try? FileManager.default.removeItem(at: url)
                Self.temporaryFiles.remove(url)
            }
        }
        // Converting is the first 40% of the progress (a 40 s 720p GIF takes about 8 s).
        let report = progress
        var done = 0
        for (key, plan) in plans {
            try Task.checkCancellation()
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("cmds-video-\(UUID().uuidString.prefix(8))-gif.mp4")
            Self.temporaryFiles.add(url)
            converted[key] = url
            let range = ranges[key]!, share = 0.4 / Double(plans.count), before = Double(done)
            try await plan.gif.writeVideo(to: url, frames: range.first...range.last) { report((before + $0) * share) }
            done += 1
        }
        var video = edit
        video.clips = edit.clips.map { clip in
            guard let key = real[clip.source], let url = converted[key], let range = ranges[key] else { return clip }
            var clip = clip
            clip.source = url.path
            // The video starts at the first converted frame.
            clip.start = clip.start.map { max($0 - range.offset, 0) }
            clip.end = clip.end.map { max($0 - range.offset, 0) }
            return clip
        }
        var next = VideoRenderer(edit: video)
        next.limitsOfGIF = limitsOfGIF
        next.progress = { report(0.4 + $0 * 0.6) }
        return try await next.render()
    }

    /// Leftovers of renders that never finished (cmds stopped under them): temporary videos older than a day.
    static func removeStaleTemporaryFiles() {
        let folder = FileManager.default.temporaryDirectory
        let old = Date().addingTimeInterval(-86_400)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where file.lastPathComponent.hasPrefix("cmds-video-") && file.pathExtension == "mp4" {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, modified < old { try? FileManager.default.removeItem(at: file) }
        }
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
        let (source, musicLength) = try await Self.reading(music.path, what: "music", kind: "an audio file") {
            guard let source = try await asset.loadTracks(withMediaType: .audio).first else {
                throw VideoEditError("music: \((music.path as NSString).lastPathComponent) has no sound")
            }
            return (source, try await asset.load(.duration))
        }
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

    /// Text overlays and subtitle cues as layers shown only during their time (Core Animation: origin bottom left),
    /// and notes on those that start after the end (#581).
    private func overlayLayers(size: CGSize, total: Double) throws -> (layers: [CALayer], notes: [String]) {
        var layers: [CALayer] = []
        var notes: [String] = []
        if let texts = edit.texts, let note = VideoTimeline.notShownNote(texts.map(\.start), kind: "text", plural: "texts",
                                                                          total: total) {
            notes.append(note)
        }
        for text in edit.texts ?? [] {
            guard let showing = VideoTimeline.showing(start: text.start, end: text.end, total: total) else { continue }
            layers.append(Self.textLayer(text.text, in: size, position: text.position ?? .bottom, size: text.size ?? 0.06,
                                         color: text.color.flatMap(VideoColor.init(hex:)), background: text.background ?? false,
                                         showing: showing, total: total))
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
            if let note = VideoTimeline.notShownNote(cues.map(\.start), kind: "subtitle cue", plural: "subtitle cues",
                                                     total: total) {
                notes.append(note)
            }
            for cue in cues {
                guard let showing = VideoTimeline.showing(start: cue.start, end: cue.end, total: total) else { continue }
                layers.append(Self.textLayer(String(cue.text.prefix(VideoEditLimits.maxTextLength)), in: size, position: .bottom, size: 0.05, color: nil, background: true,
                                             showing: showing, total: total))
            }
        }
        return (layers, notes)
    }

    private static func textLayer(_ string: String, in frame: CGSize, position: VideoEdit.Position, size: Double,
                                  color: VideoColor?, background: Bool, showing: ClosedRange<Double>,
                                  total: Double) -> CALayer {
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
        // Shown for the whole video: no animation at all. Otherwise one keyframe animation over the whole video
        // (hidden, shown, hidden), kept after it ends: a short animation that starts later and removes itself lost
        // the text in about one render in ten (#572).
        if showing.lowerBound <= 0.001, showing.upperBound >= total - 0.001 {
            box.opacity = 1
            return box
        }
        box.opacity = 0
        let show = CAKeyframeAnimation(keyPath: "opacity")
        show.calculationMode = .discrete
        show.values = [0, 1, 0]
        show.keyTimes = [0, showing.lowerBound / total, showing.upperBound / total, 1].map { NSNumber(value: min(max($0, 0), 1)) }
        show.beginTime = AVCoreAnimationBeginTimeAtZero
        show.duration = total
        show.isRemovedOnCompletion = false
        show.fillMode = .both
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
