import CoreGraphics

/// A click or drag on a device's live view, as the input it becomes on an Android emulator (#861). Points are in the
/// picture's pixels with the origin at the top left (a screenshot's, and `adb shell input`'s, coordinates).
public enum DevicePointer: Equatable, Sendable {
    case tap(x: Int, y: Int)
    case swipe(x1: Int, y1: Int, x2: Int, y2: Int, milliseconds: Int)

    /// A press that moved less than this many points on screen is a tap (a hand never holds still).
    public static let tapSlop: CGFloat = 6

    /// The input for a press at `start` and a release at `end` (picture pixels, origin top left) that took `seconds`,
    /// on a picture of `size` pixels. `screenDistance`: how far the pointer moved on screen, in points (the picture
    /// is usually shown smaller than its pixels). nil when the press began outside the picture; an end outside it is
    /// pulled to its edge.
    public static func gesture(start: CGPoint, end: CGPoint, seconds: Double, size: CGSize,
                               screenDistance: CGFloat) -> DevicePointer? {
        guard size.width >= 1, size.height >= 1,
              start.x >= 0, start.y >= 0, start.x < size.width, start.y < size.height else { return nil }
        func pixel(_ point: CGPoint) -> (Int, Int) {
            (Int(min(max(point.x, 0), size.width - 1)), Int(min(max(point.y, 0), size.height - 1)))
        }
        let (x1, y1) = pixel(start)
        guard screenDistance >= tapSlop else { return .tap(x: x1, y: y1) }
        let (x2, y2) = pixel(end)
        let ms = Int((seconds * 1000).rounded())
        return .swipe(x1: x1, y1: y1, x2: x2, y2: y2,
                      milliseconds: min(max(ms, 50), AndroidInput.maxSwipeMilliseconds))
    }
}
