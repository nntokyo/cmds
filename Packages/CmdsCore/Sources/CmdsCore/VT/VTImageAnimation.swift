import Foundation

/// The frames of an image and how they play, after libghostty's `graphics_animation.zig`. The first frame is the image itself; every
/// frame is kept whole, ready to show.
struct VTImageAnimation: Sendable {
    struct Frame: Sendable {
        var image: VTImage
        /// Milliseconds until the next one; 0: it is passed over.
        var gap: UInt32
    }

    enum State: Sendable {
        /// Only the program changes the frame.
        case stopped
        /// Plays to the last frame and waits there for more.
        case waiting
        case running
    }

    /// Those after the first.
    var frames: [Frame] = []
    /// Of the first frame: none until the program gives it one, so it is passed over.
    var firstGap: UInt32 = 0
    var playback = Playback()

    struct Playback: Equatable, Sendable {
        /// The frame that shows, from 0.
        var current = 0
        var state = State.stopped
        /// 0: for ever.
        var maxLoops: UInt32 = 0
        var loops: UInt32 = 0
        /// When the frame was first shown, in milliseconds; nil: not yet.
        var shownAt: UInt64?
    }

    static let standardGap: UInt32 = 40

    var count: Int { frames.count + 1 }

    func gap(_ index: Int) -> UInt32 { index == 0 ? firstGap : frames[index - 1].gap }

    mutating func setGap(_ gap: UInt32, of index: Int) {
        if index == 0 { firstGap = gap } else { frames[index - 1].gap = gap }
    }

    /// The playback at `now`, and in how many milliseconds the next frame is due; nil: nothing more happens by itself. It goes on by
    /// one frame at most: when it is looked at too seldom it is slower and leaves nothing out.
    func played(at now: UInt64) -> (playback: Playback, delay: UInt64?) {
        var next = playback
        guard next.state != .stopped, !frames.isEmpty, firstGap > 0 || frames.contains(where: { $0.gap > 0 }),
              next.maxLoops == 0 || next.loops < next.maxLoops else { return (next, nil) }
        // A time to come is one of another clock.
        let shownAt = next.shownAt.map { min($0, now) } ?? now
        next.shownAt = shownAt
        let due = shownAt + UInt64(gap(next.current))
        guard now >= due else { return (next, due - now) }
        var index = next.current
        repeat {
            index += 1
            if index == count {
                if next.state == .waiting { return (next, nil) }
                next.loops &+= 1
                if next.maxLoops > 0, next.loops >= next.maxLoops { return (next, nil) }
                index = 0
            }
        } while gap(index) == 0
        (next.current, next.shownAt) = (index, now)
        return (next, UInt64(gap(index)))
    }
}

// MARK: - Pixels

extension VTImage {
    /// All in one colour, 0xRRGGBBAA.
    static func filled(width: Int, height: Int, _ color: UInt32) -> VTImage {
        guard color != 0 else { return VTImage(width: width, height: height, pixels: [UInt8](repeating: 0, count: width * height * 4)) }
        let alpha = color & 0xFF
        let pixel = [24, 16, 8].map { UInt8(((color >> $0 & 0xFF) * alpha + 127) / 255) } + [UInt8(alpha)]
        return VTImage(width: width, height: height, pixels: [UInt8](unsafeUninitializedCapacity: width * height * 4) { bytes, count in
            for index in 0..<width * height * 4 { bytes.initializeElement(at: index, to: pixel[index & 3]) }
            count = width * height * 4
        })
    }

    typealias Rectangle = (x: Int, y: Int, width: Int, height: Int)

    /// Puts a part of another image, or of `image` itself (nil; where it does not overlap), at `x` and `y`: laid over what is there
    /// or, with `overwrites`, in its place. What does not fit is left out.
    static func put(_ other: VTImage?, _ part: Rectangle, on image: inout VTImage, atX x: Int, y: Int, overwrites: Bool) {
        let lineWidth = image.width, otherWidth = other?.width ?? lineWidth
        let width = min(part.width, lineWidth - x), height = min(part.height, image.height - y)
        guard width > 0, height > 0 else { return }
        change(&image) { to in
            func put(_ from: UnsafePointer<UInt8>) {
                for row in 0..<height {
                    let target = to.baseAddress! + ((y + row) * lineWidth + x) * 4
                    let source = from + ((part.y + row) * otherWidth + part.x) * 4
                    if overwrites {
                        target.update(from: source, count: width * 4)
                        continue
                    }
                    for pixel in stride(from: 0, to: width * 4, by: 4) {
                        // Premultiplied, so the same for colours and alpha.
                        let rest = 255 - UInt32(source[pixel + 3])
                        for byte in pixel..<pixel + 4 {
                            target[byte] = UInt8(min(UInt32(source[byte]) + (UInt32(target[byte]) * rest + 127) / 255, 255))
                        }
                    }
                }
            }
            if let other { other.pixels.withUnsafeBufferPointer { put($0.baseAddress!) } } else { put(to.baseAddress!) }
        }
    }
}
