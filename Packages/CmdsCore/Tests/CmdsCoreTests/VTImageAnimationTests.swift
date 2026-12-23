@testable import CmdsCore
import XCTest

/// Animations of Kitty graphics: their frames, how they play and what is drawn of them. After the tests of libghostty's
/// graphics_exec.zig and graphics_storage.zig.
final class VTImageAnimationTests: XCTestCase {
    private var terminal = VTTerminal(rows: 5, columns: 10)
    private let red: [UInt8] = [255, 0, 0, 255], blue: [UInt8] = [0, 0, 255, 255], green: [UInt8] = [0, 255, 0, 255]

    override func setUp() { make() }

    private func make() {
        terminal = VTTerminal(rows: 5, columns: 10, scrollbackLimit: 100)
        terminal.resize(rows: 5, columns: 10, cellSize: (10, 20))
    }

    private func feed(_ text: String) -> String {
        terminal.feed(Array(text.replacingOccurrences(of: "~", with: "\u{1B}").utf8)).compactMap { event -> String? in
            guard case .reply(let bytes) = event else { return nil }
            return String(decoding: bytes.dropFirst(3).dropLast(2), as: UTF8.self)
        }.joined()
    }

    /// A command with pixels; its answer.
    @discardableResult
    private func send(_ keys: String, _ pixels: [UInt8]...) -> String {
        feed("~_G\(keys);\(Data(pixels.joined()).base64EncodedString())~\\")
    }

    private var stored: VTImageStore.Stored { terminal.screen.images.images[1]! }
    private var animation: VTImageAnimation { stored.animation }
    private var frames: [[UInt8]] { (0..<animation.count).map { stored.frame($0)!.pixels } }
    private var gaps: [UInt32] { (0..<animation.count).map { animation.gap($0) } }

    /// Image 1, one pixel, red; and frames with these gaps, blue and green in turn.
    private func start(_ gaps: Int...) {
        send("i=1,s=1,v=1,q=2", red)
        for (index, gap) in gaps.enumerated() { send("a=f,i=1,s=1,v=1,z=\(gap),q=2", index % 2 == 0 ? blue : green) }
    }

    // MARK: Frames

    func testNewFrames() {
        start()
        XCTAssertEqual(send("a=f,i=1,s=1,v=1", blue), "i=1,r=2;OK")
        XCTAssertEqual(send("a=f,i=1,s=1,v=1,z=100", green), "i=1,r=3;OK")
        XCTAssertEqual(send("a=f,i=1,s=1,v=1,z=-1,r=9", green), "i=1,r=4;OK")
        XCTAssertEqual(frames, [red, blue, green, green])
        XCTAssertEqual(gaps, [0, 40, 100, 0])
        XCTAssertEqual(terminal.screen.images.bytes, 16)
        // What shows does not change by itself.
        XCTAssertEqual(stored.shown.pixels, red)
        // By number too, with more data than it needs.
        send("I=5,s=1,v=1,q=2", red)
        XCTAssertEqual(send("a=f,I=5,s=1,v=1", blue, green), "i=2,I=5,r=2;OK")
        XCTAssertEqual(terminal.screen.images.images[2]?.frame(1)?.pixels, blue)
    }

    func testComposing() {
        // Two by two. A pixel on a background, half transparent red.
        send("i=1,s=2,v=2,q=2", red, red, red, red)
        send("a=f,i=1,s=1,v=1,x=1,y=1,Y=4278190208,q=2", blue)
        let half: [UInt8] = [128, 0, 0, 128]
        XCTAssertEqual(frames[1], half + half + half + blue)
        // On another frame; what does not fit is left out.
        send("a=f,i=1,s=2,v=1,x=1,y=0,c=2,q=2", green, red)
        XCTAssertEqual(frames[2], half + green + half + blue)
        send("a=f,i=1,s=1,v=1,x=2,y=0,c=2,q=2", green)
        XCTAssertEqual(frames[3], frames[1])
        // Laid over, or in place.
        send("a=f,i=1,s=1,v=1,c=1,q=2", [0, 0, 255, 128])
        XCTAssertEqual(Array(frames[4][..<4]), [127, 0, 128, 255])
        send("a=f,i=1,s=1,v=1,c=1,X=1,q=2", [0, 0, 255, 128])
        XCTAssertEqual(Array(frames[5][..<4]), [0, 0, 128, 128])
        // Nothing of it with alpha 0.
        send("a=f,i=1,s=1,v=1,c=1,q=2", [9, 9, 9, 0])
        XCTAssertEqual(frames[6], frames[0])
        // On the frame itself.
        send("a=f,i=1,s=1,v=1,r=2,q=2", green)
        XCTAssertEqual(frames[1], green + half + half + blue)
        // A part of another one, laid over or in place.
        for (keys, pixel) in [("Y=1", blue), ("Y=0", [128, 0, 127, 255]), ("Y=0,C=1", half)] {
            send("a=c,i=1,r=2,c=1,w=1,h=1,X=1,q=2,\(keys)")
            XCTAssertEqual(frames[0], pixel + red + red + red, keys)
        }
        XCTAssertEqual(send("a=c,i=1,r=1,c=1,h=1,y=1"), "i=1;OK")
    }

    func testChangingAFrame() {
        start(77)
        XCTAssertEqual(send("a=f,i=1,s=1,v=1,r=2", green), "i=1,r=2;OK")
        XCTAssertEqual([frames[1], frames[0]], [green, red])
        XCTAssertEqual(gaps, [0, 77])
        send("a=f,i=1,s=1,v=1,r=2,z=-1,q=2", green)
        XCTAssertEqual(gaps, [0, 0])
        XCTAssertEqual(send("a=f,i=1,s=1,v=1,r=1,z=5", blue), "i=1,r=1;OK")
        XCTAssertEqual(frames, [blue, green])
        XCTAssertEqual(gaps, [5, 0])
        XCTAssertEqual(terminal.screen.images.bytes, 8)
    }

    func testFrameErrors() {
        let cases: [(keys: String, answer: String)] = [
            ("a=f,s=1,v=1", ""), ("a=f,i=9,s=1,v=1,r=3", "i=9,r=3;ENOENT: image not found"),
            ("a=f,i=1,s=2,v=1", "i=1;EINVAL: frame dimensions exceed image"),
            ("a=f,i=1,s=1,v=1,c=5", "i=1,r=2;EINVAL: base frame not found"),
            ("a=f,i=1", "i=1;EINVAL: dimensions required"),
        ]
        start()
        for (keys, answer) in cases { XCTAssertEqual(send(keys, red, red), answer, keys) }
        XCTAssertEqual(send("a=f,i=1,s=1,v=1"), "i=1;ENODATA: insufficient data")
        XCTAssertEqual(frames, [red])
        XCTAssertNil(terminal.screen.images.loading)
    }

    func testFramesInParts() {
        start()
        // Whatever the later parts say they are for.
        for next in ["a=f,m=0", "m=0", "a=T,m=0"] {
            XCTAssertEqual(send("a=f,i=1,s=1,v=1,z=60,m=1", [0, 0]), "")
            XCTAssertEqual(send(next, [255, 255]).suffix(3), ";OK", next)
        }
        XCTAssertEqual(frames, [red, blue, blue, blue])
        XCTAssertEqual(gaps[1], 60)
        XCTAssertEqual(terminal.screen.images.placements.count, 0)
        // A part of a frame's kind goes on with an image.
        send("i=2,s=1,v=1,m=1,q=2", [0, 0])
        send("a=f,i=1,m=0", [255, 255])
        XCTAssertEqual(terminal.screen.images.images[2]?.image.pixels, blue)
        // The image is gone when the last part comes.
        start()
        send("a=f,i=1,s=1,v=1,m=1", [0, 0])
        _ = feed("~[2J")
        XCTAssertEqual(send("m=0", [255, 255]), "i=1;ENOENT: image not found")
        // A reset ends the transfer too.
        start()
        send("a=f,i=1,s=1,v=1,m=1", [0, 0])
        _ = feed("~c")
        XCTAssertNil(terminal.screen.images.loading)
        // So does something that is not sent in the commands themselves.
        start()
        send("a=f,i=1,s=1,v=1,m=1", [0, 0])
        send("a=f,i=1,s=1,v=1,t=f", Array("/nowhere".utf8))
        XCTAssertNil(terminal.screen.images.loading)
        XCTAssertEqual(frames, [red])
    }

    func testRoomForFrames() {
        terminal.screen.images.limit = 16
        send("i=2,s=1,v=1,q=2", red)
        send("i=3,s=1,v=1,q=2", red)
        start()
        // Others go, never the image itself.
        XCTAssertEqual(send("a=f,i=1,s=1,v=1", blue), "i=1,r=2;OK")
        XCTAssertEqual(terminal.screen.images.images.keys.sorted(), [1, 2, 3])
        XCTAssertEqual(send("a=f,i=1,s=1,v=1", blue), "i=1,r=3;OK")
        XCTAssertEqual(terminal.screen.images.images.keys.sorted(), [1, 3])
        XCTAssertEqual(send("a=f,i=1,s=1,v=1", blue), "i=1,r=4;OK")
        XCTAssertEqual(send("a=f,i=1,s=1,v=1", blue), "i=1,r=5;ENOSPC: animation frame storage full")
        XCTAssertEqual([terminal.screen.images.bytes, animation.count], [16, 4])
        // Another image with the id begins without them.
        send("i=1,s=1,v=1,q=2", green)
        XCTAssertEqual(frames, [green])
        XCTAssertEqual(terminal.screen.images.bytes, 4)
        // Nor when it is the oldest.
        make()
        terminal.screen.images.limit = 12
        start()
        send("i=2,s=1,v=1,q=2", red)
        send("i=3,s=1,v=1,q=2", red)
        XCTAssertEqual(send("a=f,i=1,s=1,v=1", blue), "i=1,r=2;OK")
        XCTAssertEqual(terminal.screen.images.images.keys.sorted(), [1, 3])
    }

    func testPuttingOneFrameOnAnother() {
        send("i=1,s=2,v=1,q=2", red, red)
        send("a=f,i=1,s=2,v=1,q=2", blue, green)
        XCTAssertEqual(send("a=c,i=1,r=2,c=1,w=1,h=1,X=1,x=0"), "i=1;OK")
        XCTAssertEqual(frames, [green + red, blue + green])
        XCTAssertEqual(send("a=c,i=1,r=1,c=2"), "i=1;OK")
        XCTAssertEqual(frames, [green + red, green + red])
        // Within one.
        XCTAssertEqual(send("a=c,i=1,r=1,c=1,w=1,h=1,X=0,x=1"), "i=1;OK")
        XCTAssertEqual(frames[0], green + green)
        let errors: [(String, String)] = [
            ("i=9,r=1,c=1", "i=9;ENOENT: image not found"), ("i=1,r=3,c=1", "i=1;ENOENT: source frame not found"),
            ("i=1,c=1", "i=1;ENOENT: source frame not found"), ("i=1,r=1,c=3", "i=1;ENOENT: destination frame not found"),
            ("i=1,r=1", "i=1;ENOENT: destination frame not found"),
            ("i=1,r=1,c=2,x=1", "i=1;EINVAL: destination rectangle out of bounds"),
            ("i=1,r=1,c=2,w=1,Y=1", "i=1;EINVAL: source rectangle out of bounds"),
            ("i=1,r=1,c=2,w=4294967295,x=4294967295", "i=1;EINVAL: destination rectangle out of bounds"),
            ("i=1,r=1,c=1", "i=1;EINVAL: source and destination rectangles overlap"),
        ]
        for (keys, answer) in errors { XCTAssertEqual(send("a=c,\(keys)"), answer, keys) }
    }

    func testDeletingFrames() {
        start(10, 20, 30)
        send("a=a,i=1,c=3")
        // The second becomes the first; what shows stays.
        send("a=d,d=f,i=1")
        XCTAssertEqual(frames, [blue, green, blue])
        XCTAssertEqual(gaps, [10, 20, 30])
        XCTAssertEqual(animation.playback.current, 1)
        send("a=d,d=f,i=1,r=9")
        XCTAssertEqual(frames, [blue, green])
        XCTAssertEqual(animation.playback.current, 1)
        // The one that shows: the one before, as there is none after it.
        send("a=d,d=f,i=1,r=2")
        XCTAssertEqual(frames, [blue])
        XCTAssertEqual(stored.shown.pixels, blue)
        XCTAssertEqual(terminal.screen.images.bytes, 4)
        // The last one stays, or goes with the image.
        send("a=d,d=f,i=1")
        XCTAssertEqual(frames, [blue])
        send("a=d,d=F,i=1")
        XCTAssertEqual(terminal.screen.images.images.count, 0)
        XCTAssertEqual(terminal.screen.images.bytes, 0)
        // The one that shows, with one after it. The image stays as long as it has two.
        start(10, 20)
        send("a=a,i=1,c=2")
        send("a=d,d=f,i=1,r=2")
        XCTAssertEqual(stored.shown.pixels, green)
        send("a=d,d=F,i=1,r=2")
        XCTAssertEqual(frames, [red])
        send("a=p,i=1,C=1,q=2")
        send("a=d,d=F,i=1")
        XCTAssertTrue(terminal.screen.images.images.isEmpty)
        XCTAssertTrue(terminal.screen.images.placements.isEmpty)
    }

    // MARK: Playing

    func testControl() {
        start(10)
        XCTAssertEqual(send("a=a,i=1,r=1,z=50,c=2,s=3,v=3"), "")
        XCTAssertEqual(gaps, [50, 10])
        XCTAssertEqual(animation.playback, .init(current: 1, state: .running, maxLoops: 2))
        XCTAssertEqual(stored.shown.pixels, blue)
        send("a=a,i=1,r=2,z=-1")
        XCTAssertEqual(gaps, [50, 0])
        send("a=a,i=1,s=2,v=1")
        XCTAssertEqual(animation.playback, .init(current: 1, state: .waiting))
        send("a=a,i=1,r=3,z=9,c=3")
        send("a=a,i=1,c=4294967295,r=4294967295,z=5")
        XCTAssertEqual(gaps, [50, 0])
        XCTAssertEqual(animation.playback.current, 1)
        send("a=a,i=1,s=1")
        XCTAssertEqual(animation.playback.state, .stopped)
        XCTAssertEqual(send("a=a,i=9,s=3"), "i=9;ENOENT: image not found")
        // The loops are counted anew, unless the state makes no sense.
        terminal.screen.images.updateAnimation(1) { $0.playback.loops = 2 }
        send("a=a,i=1,s=7")
        XCTAssertEqual(animation.playback.loops, 2)
        send("a=a,i=1,s=3")
        XCTAssertEqual(animation.playback.loops, 0)
    }

    /// Looks at the animation at these times: the frame that shows (from 0), and when it is due again.
    private func play(_ animation: inout VTImageAnimation, _ times: UInt64...) -> [[Int]] {
        times.map { now in
            let (playback, delay) = animation.played(at: now)
            animation.playback = playback
            return [playback.current] + (delay.map { [Int($0)] } ?? [])
        }
    }

    private func animation(_ gaps: UInt32..., state: VTImageAnimation.State = .running, loops: UInt32 = 0) -> VTImageAnimation {
        let pixel = VTImage(width: 1, height: 1, pixels: red)
        var animation = VTImageAnimation(frames: gaps.dropFirst().map { .init(image: pixel, gap: $0) }, firstGap: gaps[0])
        (animation.playback.state, animation.playback.maxLoops) = (state, loops)
        return animation
    }

    func testPlaying() {
        var plain = animation(10, 20, 30)
        XCTAssertEqual(play(&plain, 100, 105, 110, 129, 130, 160), [[0, 10], [0, 5], [1, 20], [1, 1], [2, 30], [0, 10]])
        // Late: one frame on, not more. A clock that began anew.
        XCTAssertEqual(play(&plain, 9000, 9001, 5), [[1, 20], [1, 19], [1, 20]])
        // Frames without a gap are passed over, also the first.
        var gaps = animation(0, 10, 0, 0, 20, 0)
        XCTAssertEqual(play(&gaps, 0, 10, 30, 40), [[1, 10], [4, 20], [1, 10], [4, 20]])
        // To the end of its loops, then never again.
        var twice = animation(10, 10, loops: 2)
        XCTAssertEqual(play(&twice, 0, 10, 20, 30, 40, 50), [[0, 10], [1, 10], [0, 10], [1, 10], [1], [1]])
        // Waits at the end for more.
        var waiting = animation(10, 10, state: .waiting)
        XCTAssertEqual(play(&waiting, 0, 10, 20, 30), [[0, 10], [1, 10], [1], [1]])
        waiting.frames.append(waiting.frames[0])
        XCTAssertEqual(play(&waiting, 40), [[2, 10]])
        // Nothing to play.
        for still in [animation(10, 10, state: .stopped), animation(10), animation(0, 0)] {
            var still = still
            XCTAssertEqual(play(&still, 0, 1000), [[0], [0]])
        }
    }

    func testOnlyWhatIsSeenPlays() {
        func steps(_ now: UInt64) -> [Int] {
            let (steps, delay) = terminal.screen.imageSteps(at: now)
            terminal.screen.images.play(steps)
            return [animation.playback.current] + (delay.map { [Int($0)] } ?? [])
        }
        start(20)
        XCTAssertFalse(terminal.screen.images.plays)
        send("a=a,i=1,s=3,r=1,z=10")
        XCTAssertTrue(terminal.screen.images.plays)
        // Placed nowhere.
        XCTAssertEqual(steps(0), [0])
        XCTAssertEqual(steps(100), [0])
        send("a=p,i=1,C=1,q=2")
        XCTAssertEqual(steps(200), [0, 10])
        XCTAssertEqual(steps(210), [1, 20])
        XCTAssertEqual(terminal.screen.imageDrawings().map(\.image.pixels), [blue])
        // In the history.
        _ = feed("~[5;1H\n\n")
        XCTAssertEqual(steps(300), [1])
        terminal.screen.scrollViewport(.top)
        XCTAssertEqual(steps(400), [0, 10])
        // Of several the first one due.
        send("i=2,s=1,v=1,q=2", red)
        send("a=f,i=2,s=1,v=1,z=5,q=2", red)
        send("a=a,i=2,s=3,r=1,z=3")
        terminal.screen.scrollViewport(.active)
        send("a=p,i=1,C=1,q=2")
        send("a=p,i=2,C=1,q=2")
        XCTAssertEqual(steps(401), [0, 3])
    }

    func testPlaceholdersPlay() {
        start(20)
        send("a=p,i=1,U=1,c=1,r=1,q=2")
        send("a=a,i=1,c=2,s=3")
        _ = feed("~[38;5;1m\u{10EEEE}\u{305}\u{305}")
        XCTAssertEqual(terminal.screen.imageSteps(at: 0).delay, 20)
        XCTAssertEqual(terminal.screen.imageDrawings().map(\.image.pixels), [blue])
    }

    func testAChangeOfTheFrameThatShowsBeginsItsTime() {
        start(20)
        send("a=a,i=1,s=3,r=1,z=10")
        send("a=p,i=1,C=1,q=2")
        terminal.screen.images.play(terminal.screen.imageSteps(at: 5).steps)
        XCTAssertNotNil(animation.playback.shownAt)
        send("a=f,i=1,s=1,v=1,r=1", green)
        XCTAssertNil(animation.playback.shownAt)
        // Not one of another frame, nor one put together from others: a program that does so all the time would hold it.
        terminal.screen.images.play(terminal.screen.imageSteps(at: 5).steps)
        send("a=f,i=1,s=1,v=1,r=2", green)
        send("a=c,i=1,r=2,c=1")
        send("a=a,i=1,s=3,c=1")
        XCTAssertNotNil(animation.playback.shownAt)
        send("a=a,i=1,s=1")
        send("a=a,i=1,s=3")
        XCTAssertNil(animation.playback.shownAt)
    }

    /// Where the pixels of a frame are.
    private func place(_ index: Int) -> UnsafeRawPointer? {
        terminal.screen.images.images[1]!.frame(index)!.pixels.withUnsafeBytes { $0.baseAddress }
    }

    func testSmallChangesCopyNoFrame() {
        send("i=1,s=2,v=1,q=2", red, red)
        send("a=f,i=1,s=2,v=1,q=2", blue, green)
        let places = [place(0), place(1)]
        send("a=c,i=1,r=2,c=1,w=1,h=1")
        send("a=c,i=1,r=1,c=1,w=1,h=1,X=0,x=1")
        send("a=f,i=1,s=1,v=1,r=2,q=2", red)
        XCTAssertEqual(frames, [blue + blue, red + green])
        XCTAssertEqual([place(0), place(1)], places)
        // One somebody has, as a frame being drawn, stays as it is.
        let seen = stored.image, texture = ObjectIdentifier(seen)
        send("a=c,i=1,r=2,c=1,w=1,h=1")
        XCTAssertEqual(seen.pixels, blue + blue)
        XCTAssertEqual(frames[0], red + blue)
        XCTAssertNotEqual(ObjectIdentifier(stored.image), texture)
    }
}
