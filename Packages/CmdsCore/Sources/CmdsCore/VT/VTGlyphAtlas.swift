import Foundation

/// A square texture's bytes with glyphs packed into it (#1047 stage 4 step 4), as libghostty's `font/Atlas.zig`: the
/// skyline bottom-left packing of "A Thousand Ways to Pack the Bin", with a border of one pixel kept empty so
/// sampling at a glyph's edge finds nothing of the texture's edge.
public struct VTGlyphAtlas {
    public enum Format: Sendable {
        /// One byte a pixel: coverage.
        case grayscale
        /// Four bytes a pixel, premultiplied: emoji.
        case bgra

        public var depth: Int { self == .grayscale ? 1 : 4 }
    }

    public struct Region: Equatable, Sendable {
        public var x: Int
        public var y: Int
        public var width: Int
        public var height: Int
    }

    /// The top edge of what is used, over `width` columns from `x`.
    private struct Node {
        var x: Int
        var y: Int
        var width: Int
    }

    public let format: Format
    public private(set) var size: Int
    /// Row-major, `size × size × format.depth`.
    public private(set) var data: [UInt8]
    /// Counts up with every change of the bytes: the texture has to be sent again. Starts at 0 with an empty texture,
    /// which has to be sent once too.
    public private(set) var modified = 0
    /// Counts up with every change of the size: the texture has to be made again.
    public private(set) var resized = 0
    /// What `set` wrote since the atlas was made, grown or cleared, in order: a texture that has the first ones takes
    /// only the rest.
    public private(set) var written: [Region] = []
    private var nodes: [Node] = []

    /// The largest side: every Mac GPU's texture limit is at least this.
    public static let maximumSize = 8192

    /// `size` includes the border (3 to `maximumSize`, so there is a pixel to use).
    public init(size: Int, format: Format) {
        self.size = min(max(size, 3), Self.maximumSize)
        self.format = format
        data = [UInt8](repeating: 0, count: self.size * self.size * format.depth)
        nodes = [Node(x: 1, y: 1, width: self.size - 2)]
    }

    /// Room for `width × height` pixels; nil when it does not fit (`grow` makes more). An empty size takes no room.
    public mutating func reserve(width: Int, height: Int) -> Region? {
        guard width > 0, height > 0 else { return Region(x: 0, y: 0, width: max(width, 0), height: max(height, 0)) }
        guard width <= size - 2, height <= size - 2 else { return nil }
        var best: (index: Int, y: Int, bottom: Int, nodeWidth: Int)?
        for index in nodes.indices {
            guard let y = fit(index, width: width, height: height) else { continue }
            let nodeWidth = nodes[index].width
            if let found = best {
                guard y + height < found.bottom || (y + height == found.bottom && nodeWidth < found.nodeWidth) else {
                    continue
                }
            }
            best = (index, y, y + height, nodeWidth)
        }
        guard let best else { return nil }
        let region = Region(x: nodes[best.index].x, y: best.y, width: width, height: height)
        nodes.insert(Node(x: region.x, y: region.y + height, width: width), at: best.index)
        // The nodes now under the new one give up what it covers.
        let next = best.index + 1, end = region.x + width
        while next < nodes.count, nodes[next].x < end {
            let covered = end - nodes[next].x
            if nodes[next].width > covered {
                nodes[next].x += covered
                nodes[next].width -= covered
                break
            }
            nodes.remove(at: next)
        }
        merge()
        return region
    }

    /// The y at which the rectangle rests when its left edge is at node `index`; nil when it passes the border.
    private func fit(_ index: Int, width: Int, height: Int) -> Int? {
        guard nodes[index].x + width <= size - 1 else { return nil }
        var y = nodes[index].y, left = width, i = index
        while left > 0, i < nodes.count {
            y = max(y, nodes[i].y)
            guard y + height <= size - 1 else { return nil }
            left -= nodes[i].width
            i += 1
        }
        return y
    }

    /// Neighbours at the same height become one.
    private mutating func merge() {
        var i = 0
        while i + 1 < nodes.count {
            if nodes[i].y == nodes[i + 1].y {
                nodes[i].width += nodes[i + 1].width
                nodes.remove(at: i + 1)
            } else {
                i += 1
            }
        }
    }

    /// Writes a reserved region's pixels from `source`, a bitmap of `sourceWidth` pixels a row, starting at its
    /// (`sourceX`, `sourceY`). What does not hold the whole region is refused: nothing is written.
    public mutating func set(_ region: Region, from source: [UInt8], sourceWidth: Int, sourceX: Int = 0,
                             sourceY: Int = 0) {
        let depth = format.depth
        guard region.width > 0, region.height > 0, region.x >= 0, region.y >= 0, sourceX >= 0, sourceY >= 0,
              region.width <= size, region.x <= size - region.width,
              region.height <= size, region.y <= size - region.height,
              region.width <= sourceWidth, sourceX <= sourceWidth - region.width,
              // Whole rows of the source, divided rather than multiplied: no overflow.
              source.count / depth / sourceWidth - region.height >= sourceY else { return }
        let bytes = region.width * depth
        data.withUnsafeMutableBytes { target in
            source.withUnsafeBytes { from in
                guard let target = target.baseAddress, let from = from.baseAddress else { return }
                for row in 0..<region.height {
                    memcpy(target + ((region.y + row) * size + region.x) * depth,
                           from + ((sourceY + row) * sourceWidth + sourceX) * depth, bytes)
                }
            }
        }
        modified += 1
        written.append(region)
    }

    /// Makes the texture larger, up to `maximumSize`; what is in it stays where it is.
    public mutating func grow(to newSize: Int) {
        let newSize = min(newSize, Self.maximumSize)
        guard newSize > size else { return }
        let old = data, oldSize = size
        size = newSize
        data = [UInt8](repeating: 0, count: newSize * newSize * format.depth)
        set(Region(x: 0, y: 0, width: oldSize, height: oldSize), from: old, sourceWidth: oldSize)
        // The columns gained on the right, from the old border's.
        nodes.append(Node(x: oldSize - 1, y: 1, width: newSize - oldSize))
        merge()
        resized += 1
        written = []
    }

    /// Empties the texture at its size.
    public mutating func clear() {
        data = [UInt8](repeating: 0, count: data.count)
        nodes = [Node(x: 1, y: 1, width: size - 2)]
        modified += 1
        resized += 1 // a texture of what was there is of no use either
        written = []
    }
}
