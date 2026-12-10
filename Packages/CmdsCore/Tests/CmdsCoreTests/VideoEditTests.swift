import CmdsCore
import XCTest

/// #562: the video edit format, its checks and the timeline math the renderer uses.
final class VideoEditTests: XCTestCase {
    private func edit(_ clips: [VideoEdit.Clip] = [.init(source: "/v/a.mov")], output: String = "/v/out.mp4",
                      configure: (inout VideoEdit) -> Void = { _ in }) -> VideoEdit {
        var value = VideoEdit(clips: clips, output: .init(path: output))
        configure(&value)
        return value
    }

    private func assertInvalid(_ value: VideoEdit, _ fragment: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try value.validate(), file: file, line: line) { error in
            XCTAssertTrue("\(error)".contains(fragment), "\(error)", file: file, line: line)
        }
    }

    func testJSONRoundTripAndDefaults() throws {
        let json = """
            {"clips":[{"source":"/v/a.mov","start":1.5,"end":4},{"source":"/v/b.mp4"}],
             "texts":[{"text":"Hello","start":0,"end":2,"position":"top"}],
             "music":{"path":"/v/m.m4a"},"removeSilence":{},
             "output":{"path":"/v/out.mp4","aspect":"9:16","fit":"fill"}}
            """
        let value = try JSONDecoder().decode(VideoEdit.self, from: Data(json.utf8))
        XCTAssertNoThrow(try value.validate())
        XCTAssertEqual(value.clips.count, 2)
        XCTAssertEqual(value.output.resolvedFormat, .mp4)
        XCTAssertEqual(value.texts?.first?.position, .top)
        let again = try JSONDecoder().decode(VideoEdit.self, from: JSONEncoder().encode(value))
        XCTAssertEqual(again, value)
    }

    func testValidationRefusesUnsafeOrBrokenEdits() {
        assertInvalid(VideoEdit(clips: [], output: .init(path: "/v/o.mp4")), "at least one clip")
        assertInvalid(edit([.init(source: "https://example.com/a.mp4")]), "not a URL")
        assertInvalid(edit([.init(source: "relative/a.mp4")]), "absolute path")
        assertInvalid(edit([.init(source: "/v/a.mov", start: 5, end: 2)]), "must be after start")
        assertInvalid(edit([.init(source: "/v/a.mov", start: -1)]), "start must be 0")
        assertInvalid(edit([.init(source: "/v/a.mov", volume: 9)]), "volume")
        // The output: never one of the inputs, a known extension that matches the format.
        assertInvalid(edit(output: "/v/a.mov"), "must not be one of the files")
        assertInvalid(edit(output: "/v/./x/../a.mov"), "must not be one of the files")
        assertInvalid(edit(output: "/v/out.avi"), ".mp4, .mov or .gif")
        assertInvalid(edit { $0.output.format = .gif }, "extension .gif")
        assertInvalid(edit { $0.output.fps = 10 }, "fps is for gif")
        // GIFs keep every frame in memory: sides up to 1280.
        assertInvalid(edit(output: "/v/o.gif") { $0.output.width = 1920 }, "at most 1280")
        assertInvalid(edit { $0.output.aspect = "wide" }, "aspect")
        assertInvalid(edit { $0.output.width = 99_999 }, "width")
        assertInvalid(edit { $0.output.aspect = "1:1"; $0.output.width = 100; $0.output.height = 100 }, "not both")
        assertInvalid(edit { $0.texts = [.init(text: "  ")] }, "empty")
        assertInvalid(edit { $0.texts = [.init(text: String(repeating: "a", count: 501))] }, "longer than")
        assertInvalid(edit { $0.texts = [.init(text: "a", color: "red")] }, "#RRGGBB")
        assertInvalid(edit { $0.subtitles = "file:///v/a.srt" }, "not a URL")
        assertInvalid(edit { $0.music = .init(path: "/v/m.m4a", volume: -1) }, "music volume")
        assertInvalid(edit { $0.removeSilence = .init(threshold: 0) }, "threshold")
        XCTAssertNoThrow(try edit(output: "/v/out.gif") { $0.output.fps = 12 }.validate())
    }

    func testRelativePathsResolveAgainstTheCallersDirectory() {
        var value = edit([.init(source: "clips/a.mov"), .init(source: "/abs/b.mov")], output: "../out/o.mp4")
        value.subtitles = "s.srt"
        value.music = .init(path: "https://example.com/m.mp3")
        let resolved = value.resolvingPaths(against: "/work/project")
        XCTAssertEqual(resolved.clips.map(\.source), ["/work/project/clips/a.mov", "/abs/b.mov"])
        XCTAssertEqual(resolved.output.path, "/work/out/o.mp4")
        XCTAssertEqual(resolved.subtitles, "/work/project/s.srt")
        // URLs stay as they are, so validate() still refuses them.
        XCTAssertEqual(resolved.music?.path, "https://example.com/m.mp3")
        XCTAssertThrowsError(try resolved.validate())
    }

    func testRenderSize() {
        let hd = VideoGeometry.Size(width: 1920, height: 1080)
        func size(_ configure: (inout VideoEdit.Output) -> Void, path: String = "/o.mp4") -> VideoGeometry.Size {
            var output = VideoEdit.Output(path: path)
            configure(&output)
            return VideoGeometry.renderSize(source: hd, output: output)
        }
        XCTAssertEqual(size { _ in }, hd)
        // A vertical frame inside a landscape source keeps the source's height.
        XCTAssertEqual(size { $0.aspect = "9:16" }, .init(width: 608, height: 1080))
        XCTAssertEqual(size { $0.aspect = "1:1" }, .init(width: 1080, height: 1080))
        XCTAssertEqual(size { $0.width = 1280 }, .init(width: 1280, height: 720))
        XCTAssertEqual(size { $0.height = 1920; $0.aspect = "9:16" }, .init(width: 1080, height: 1920))
        XCTAssertEqual(size { $0.width = 641; $0.height = 359 }, .init(width: 642, height: 360))
        // GIFs are kept small unless a size is given.
        XCTAssertEqual(size({ _ in }, path: "/o.gif"), .init(width: 640, height: 360))
        XCTAssertEqual(VideoGeometry.aspectRatio("2.39:1")!, 2.39, accuracy: 0.001)
        XCTAssertNil(VideoGeometry.aspectRatio("16:0"))
    }

    func testPlacementFitsOrFills() {
        let frame = VideoGeometry.Size(width: 1080, height: 1920)
        let picture = VideoGeometry.Size(width: 1920, height: 1080)
        let fit = VideoGeometry.placement(of: picture, in: frame, fit: .fit)
        XCTAssertEqual(fit.scale, 0.5625, accuracy: 0.0001)
        XCTAssertEqual(fit.x, 0, accuracy: 0.01)
        XCTAssertEqual(fit.y, (1920 - 607.5) / 2, accuracy: 0.01)
        let fill = VideoGeometry.placement(of: picture, in: frame, fit: .fill)
        XCTAssertEqual(fill.scale, 1920.0 / 1080, accuracy: 0.0001)
        XCTAssertEqual(fill.y, 0, accuracy: 0.01)
        XCTAssertLessThan(fill.x, 0) // cropped evenly at both sides
    }

    func testTimeline() throws {
        let clips: [VideoEdit.Clip] = [.init(source: "/a.mov", start: 2, end: 5), .init(source: "/b.mov", end: 100)]
        let ranges = try VideoTimeline.clipRanges(clips, durations: [10, 8])
        XCTAssertEqual(ranges, [2...5, 0...8])
        let segments = VideoTimeline.segments(ranges: ranges)
        XCTAssertEqual(segments.map(\.outputStart), [0, 3])
        XCTAssertEqual(segments.last?.outputEnd, 11)
        // Silence removal splits a clip into its kept parts, still back to back.
        let kept = VideoTimeline.segments(ranges: ranges, kept: [[2...3, 4...5], [0...8]])
        XCTAssertEqual(kept.map(\.outputStart), [0, 1, 2])
        XCTAssertEqual(kept.map(\.sourceStart), [2, 4, 0])
        XCTAssertThrowsError(try VideoTimeline.clipRanges([.init(source: "/a.mov", start: 20)], durations: [10]))
        XCTAssertEqual(VideoTimeline.showing(start: 1, end: nil, total: 5), 1...5)
        XCTAssertEqual(VideoTimeline.showing(start: 2, end: 99, total: 5), 2...5)
        XCTAssertNil(VideoTimeline.showing(start: 6, end: nil, total: 5))
    }

    func testSilenceRemoval() {
        // 0.1 s windows: speech, 1.2 s of silence, speech, a short pause (kept), speech, silence to the end.
        let loud = -20.0, quiet = -60.0
        let levels = Array(repeating: loud, count: 10) + Array(repeating: quiet, count: 12) + Array(repeating: loud, count: 10)
            + Array(repeating: quiet, count: 3) + Array(repeating: loud, count: 5) + Array(repeating: quiet, count: 10)
        let kept = VideoSilence.keptRanges(levels: levels, window: 0.1, range: 0...5,
                                           options: .init(threshold: -40, minDuration: 0.8, padding: 0.15))
        XCTAssertEqual(kept.count, 2)
        XCTAssertEqual(kept[0].lowerBound, 0, accuracy: 0.001)
        XCTAssertEqual(kept[0].upperBound, 1.15, accuracy: 0.001)
        XCTAssertEqual(kept[1].lowerBound, 2.05, accuracy: 0.001)
        // Trailing silence is cut right after the speech's padding.
        XCTAssertEqual(kept[1].upperBound, 4.15, accuracy: 0.001)
        // No sound track: nothing is cut.
        XCTAssertEqual(VideoSilence.keptRanges(levels: [], window: 0.1, range: 0...5, options: .init()), [0...5])
        XCTAssertEqual(VideoSilence.decibels(rms: [Float](repeating: 1, count: 4)), 0, accuracy: 0.001)
        XCTAssertEqual(VideoSilence.decibels(rms: [Float](repeating: 0, count: 4)), -120)
    }

    func testSubtitles() throws {
        let srt = "\u{FEFF}1\r\n00:00:01,000 --> 00:00:02,500\r\n<i>Hello</i>\r\nworld\r\n\r\n2\r\n00:00:03.000 --> 00:00:04.000 X1:0\r\n{\\an8}上に\r\n\r\nbroken\r\n\r\n00:01:00,000 --> 00:00:59,000\r\nbackwards\r\n"
        let cues = try SubtitleFile.parse(srt)
        XCTAssertEqual(cues.count, 2)
        XCTAssertEqual(cues[0], .init(start: 1, end: 2.5, text: "Hello\nworld"))
        XCTAssertEqual(cues[1].text, "上に")
        XCTAssertEqual(cues[1].start, 3)
        XCTAssertThrowsError(try SubtitleFile.parse("not subtitles"))
    }

    func testJobSummary() {
        XCTAssertEqual(VideoJobStatus(id: "v1", state: .rendering, progress: 0.426, output: "/o.mp4").summary,
                       "v1 rendering 43%: /o.mp4")
        XCTAssertEqual(VideoJobStatus(id: "v1", state: .failed, progress: 0, output: "/o.mp4", error: "boom").summary,
                       "v1 failed: boom")
        XCTAssertTrue(VideoJobStatus(id: "v1", state: .done, progress: 1, output: "/o.mp4", duration: 12.4).summary
            .hasPrefix("v1 done: /o.mp4 (12.4 s"))
    }

    func testDraftFromThePreviewPane() throws {
        var draft = VideoEditDraft(source: "/v/talk.mov")
        XCTAssertEqual(draft.suggestedName(), "talk-edit.mp4")
        // Untouched: the whole file to an H.264 mp4, nothing else.
        let plain = draft.edit(output: "/v/talk-edit.mp4", overwrite: false)
        XCTAssertEqual(plain, VideoEdit(clips: [.init(source: "/v/talk.mov")],
                                        output: .init(path: "/v/talk-edit.mp4", format: .mp4, codec: .h264)))
        XCTAssertNoThrow(try plain.validate())
        draft.clips[0].start = 1.5
        draft.clips.append(.init(source: "/v/b.mp4"))
        draft.text = "  Hello  "
        draft.shape = "9:16"
        draft.fit = .fill
        draft.target = .gif
        draft.volume = 0.5
        draft.removeSilence = true
        draft.music = "/v/m.m4a"
        let edit = draft.edit(output: "/v/talk-edit.gif", overwrite: true)
        XCTAssertNoThrow(try edit.validate())
        XCTAssertEqual(edit.texts, [.init(text: "Hello", position: .bottom, background: true)])
        XCTAssertEqual(edit.output.aspect, "9:16")
        XCTAssertEqual(edit.output.fit, .fill)
        XCTAssertNil(edit.output.codec)
        XCTAssertEqual(edit.output.overwrite, true)
        XCTAssertEqual(edit.volume, 0.5)
        XCTAssertEqual(edit.music, .init(path: "/v/m.m4a", volume: 0.3))
        XCTAssertNotNil(edit.removeSilence)
        XCTAssertEqual(draft.suggestedName(), "talk-edit.gif")
    }

    func testContactSheetTimesGridAndTiles() {
        XCTAssertEqual(VideoFrames.times(duration: 10, count: 4), [1.25, 3.75, 6.25, 8.75])
        XCTAssertEqual(VideoFrames.times(duration: 10, count: 100).count, VideoFrames.maxCount)
        XCTAssertEqual(VideoFrames.times(duration: 10, count: 0), [5])
        XCTAssertEqual(VideoFrames.times(duration: .nan, count: 9), [0])
        XCTAssertTrue(VideoFrames.grid(count: 9) == (3, 3))
        XCTAssertTrue(VideoFrames.grid(count: 10) == (4, 3))
        XCTAssertTrue(VideoFrames.grid(count: 1) == (1, 1))
        XCTAssertTrue(VideoFrames.tileSize(width: 1920, height: 1080) == (360, 203))
        XCTAssertTrue(VideoFrames.tileSize(width: 1080, height: 1920) == (203, 360))
        XCTAssertTrue(VideoFrames.tileSize(width: 1, height: 100_000) == (16, 360))
    }

    func testWebVTTSubtitles() throws {
        let vtt = """
        WEBVTT - talk
        Kind: captions
        Language: en

        STYLE
        ::cue { color: yellow }

        NOTE written by hand
        two lines

        intro
        00:01.000 --> 00:02.500 align:start position:10%
        <v Roger Bingham>Hello &amp; welcome</v>

        00:00:03.000 --> 00:00:04.000 line:0
        <c.yellow>Tom &lt;3 Jerry</c>&nbsp;<00:00:03.500><i>too</i>

        00:00:05.000 --> 00:00:06.000
        caf&#233; &#x2713;
        """
        let cues = try SubtitleFile.parse(vtt)
        XCTAssertEqual(cues, [
            .init(start: 1, end: 2.5, text: "Hello & welcome"),
            .init(start: 3, end: 4, text: "Tom <3 Jerry\u{00A0}too"),
            .init(start: 5, end: 6, text: "café ✓"),
        ])
        // Character references in SubRip too; a stray ampersand stays.
        XCTAssertEqual(try SubtitleFile.parse("1\n00:00:01,000 --> 00:00:02,000\nA &amp; B & C\n").first?.text, "A & B & C")
        XCTAssertEqual(try SubtitleFile.parse("00:01.000 --> 00:02.000\na&#0;b &#x1F; &unknown; &#xZZ;").first?.text,
                       "a&#0;b &#x1F; &unknown; &#xZZ;")
        // A tab before the cue settings; a line of spaces between cues.
        XCTAssertEqual(try SubtitleFile.parse("00:01.000 --> 00:02.000\talign:start\nA\n  \n00:03.000 --> 00:04.000\nB").map(\.text),
                       ["A", "B"])
        // The error names both formats.
        XCTAssertThrowsError(try SubtitleFile.parse("WEBVTT\n\nNOTE nothing here\n")) { error in
            XCTAssertTrue((error as? VideoEditError)?.message.contains("WebVTT") == true)
        }
    }

    func testGIFFrameTiming() {
        XCTAssertEqual(VideoFrames.gifDelay(nil), 0.1)
        XCTAssertEqual(VideoFrames.gifDelay(0), 0.1)
        XCTAssertEqual(VideoFrames.gifDelay(0.01), 0.1)
        XCTAssertEqual(VideoFrames.gifDelay(0.04), 0.04)
        let delays = [0.5, 0.5, 1.0]
        XCTAssertEqual(VideoFrames.frameIndex(at: 0, delays: delays), 0)
        XCTAssertEqual(VideoFrames.frameIndex(at: 0.5, delays: delays), 1)
        XCTAssertEqual(VideoFrames.frameIndex(at: 1.99, delays: delays), 2)
        XCTAssertEqual(VideoFrames.frameIndex(at: 5, delays: delays), 2)
        XCTAssertEqual(VideoFrames.frameIndex(at: 1, delays: []), 0)
    }

    func testGIFFramesDuringRange() {
        let delays = [0.5, 0.5, 1.0, 1.0]   // starts 0, 0.5, 1, 2; ends at 3
        XCTAssertTrue(VideoFrames.frames(during: 0, 3, delays: delays)! == (0, 3, 0))
        XCTAssertTrue(VideoFrames.frames(during: 0.6, 1.5, delays: delays)! == (1, 2, 0.5))
        XCTAssertTrue(VideoFrames.frames(during: 1, 2, delays: delays)! == (2, 2, 1))
        XCTAssertNil(VideoFrames.frames(during: 3, 4, delays: delays))
        XCTAssertNil(VideoFrames.frames(during: 1, 1, delays: delays))
    }

    func testNotShownNote() {
        XCTAssertNil(VideoTimeline.notShownNote([0, 5, nil], kind: "subtitle cue", plural: "subtitle cues", total: 6))
        XCTAssertEqual(VideoTimeline.notShownNote([1, 7, 8, 9], kind: "subtitle cue", plural: "subtitle cues", total: 6),
                       "3 of 4 subtitle cues start after the end (6.0 s) and are not shown")
        XCTAssertEqual(VideoTimeline.notShownNote([1, 7], kind: "text", plural: "texts", total: 6),
                       "1 of 2 texts starts after the end (6.0 s) and is not shown")
        XCTAssertEqual(VideoTimeline.notShownNote([9], kind: "text", plural: "texts", total: 6.25),
                       "The text starts after the end (6.2 s) and is not shown")
        XCTAssertEqual(VideoTimeline.notShownNote([7, 8], kind: "text", plural: "texts", total: 6),
                       "All 2 texts start after the end (6.0 s) and are not shown")
    }

    func testFramesAtGivenTimes() throws {
        XCTAssertEqual(try VideoFrames.checked([4.2, 1.5, 0], duration: 6), [4.2, 1.5, 0])
        XCTAssertEqual(try VideoFrames.checked([6], duration: 6), [5.98])
        XCTAssertThrowsError(try VideoFrames.checked([6.5], duration: 6)) { error in
            XCTAssertEqual((error as? VideoEditError)?.message, "times: 6.5 s is outside the video (0 to 6.00 s)")
        }
        XCTAssertThrowsError(try VideoFrames.checked([-1], duration: 6))
        XCTAssertThrowsError(try VideoFrames.checked([.nan], duration: 6))
        XCTAssertThrowsError(try VideoFrames.checked([], duration: 6))
        XCTAssertThrowsError(try VideoFrames.checked(Array(repeating: 1, count: 25), duration: 6))
        XCTAssertEqual(VideoFrames.parseTimes("1.5, 4.2"), [1.5, 4.2])
        XCTAssertEqual(VideoFrames.parseTimes("0:01.5,1:02"), [1.5, 62])
        XCTAssertNil(VideoFrames.parseTimes("1.5,x"))
        XCTAssertNil(VideoFrames.parseTimes("nan"))
        XCTAssertNil(VideoFrames.parseTimes(""))
        for bad in ["-0:01", "1:90", "1.5,", "1:", ":5", "1:2:3:4", "-1", "1e2"] { XCTAssertNil(VideoFrames.parseTimes(bad), bad) }
        XCTAssertEqual(VideoFrames.parseTimes("1:02:03.5"), [3723.5])
    }
}
