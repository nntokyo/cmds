import Accelerate
import CoreGraphics
import CVTPTY
import Foundation
import ImageIO
import zlib

/// An image a program sent (Kitty graphics), decoded. It never changes while anybody has it: another one is another object, though
/// it may have taken over the pixels of one nobody else had (`put`).
final class VTImage: @unchecked Sendable {
    let width: Int
    let height: Int
    /// RGBA, premultiplied, row by row from the top. libghostty keeps three-byte RGB, and multiplies only
    /// when it draws.
    private(set) var pixels: [UInt8]

    init(width: Int, height: Int, pixels: [UInt8]) { (self.width, self.height, self.pixels) = (width, height, pixels) }

    /// The pixels of an image that is about to go: only for its last holder.
    fileprivate func givenUpPixels() -> [UInt8] {
        var given: [UInt8] = []
        swap(&given, &pixels)
        return given
    }

    /// Changes the pixels of `image`, which becomes another object. In place when nobody else has it, so a small change of a large
    /// image costs little.
    static func change(_ image: inout VTImage, _ body: (UnsafeMutableBufferPointer<UInt8>) -> Void) {
        var pixels = isKnownUniquelyReferenced(&image) ? image.givenUpPixels() : image.pixels
        pixels.withUnsafeMutableBufferPointer { body($0) }
        image = VTImage(width: image.width, height: image.height, pixels: pixels)
    }
}

/// Why an image cannot be used, as the program is told.
enum VTImageError: String, Error {
    case dataTooShort = "ENODATA: insufficient data"
    case invalidData = "EINVAL: invalid data"
    case decompressionFailed = "EINVAL: decompression failed"
    case notInTemporaryDirectory = "EINVAL: temporary file not in temp dir"
    case wrongTemporaryName = "EINVAL: temporary file not named correctly"
    case unsupportedFormat = "EINVAL: unsupported format"
    case dimensionsRequired = "EINVAL: dimensions required"
    case dimensionsTooLarge = "EINVAL: dimensions too large"
}

/// An image, or a frame of one, on its way in: its data comes with the command, in parts with several, or from a file or
/// shared memory the command names. After libghostty's `LoadingImage` (graphics_image.zig), which follows Kitty.
struct VTImageLoader: Sendable {
    /// The most pixels an image has on a side.
    static let maxSide = 10000
    /// The most bytes an image has, as sent and decoded.
    static let maxBytes = 400 << 20

    private let sent: VTGraphicsCommand.Transmission
    private let limit: Int
    private var data: [UInt8] = []

    init(_ sent: VTGraphicsCommand.Transmission, payload: [UInt8], temporaryDirectory: String = NSTemporaryDirectory(),
         limit: Int = Self.maxBytes) throws {
        (self.sent, self.limit) = (sent, limit)
        if sent.format == .unknown { throw VTImageError.unsupportedFormat }
        if sent.medium == .direct {
            try add(payload)
            return
        }
        // The payload is a name. One with a NUL would be cut there.
        guard !payload.isEmpty, !payload.contains(0) else { throw VTImageError.invalidData }
        let name = String(decoding: payload, as: UTF8.self)
        data = switch sent.medium {
        case .direct: []
        case .file: try file(name, temporaryIn: nil)
        case .temporaryFile: try file(name, temporaryIn: temporaryDirectory)
        case .sharedMemory: try sharedMemory(name)
        }
    }

    /// The next part of the data.
    mutating func add(_ part: [UInt8]) throws {
        guard data.count + part.count <= limit else { throw VTImageError.invalidData }
        if data.isEmpty { data = part } else { data += part }
    }

    /// The image, all of its data being there. `isFrame`: of an animation, which may bring more than it needs.
    consuming func image(isFrame: Bool = false) throws -> VTImage {
        let expected = sent.format == .png ? nil : try pixelBytes()
        if sent.isCompressed { data = try Self.inflated(data, limit: expected ?? limit) }
        guard let expected else {
            guard data.count <= limit else { throw VTImageError.decompressionFailed }
            return try Self.png(data)
        }
        guard data.count >= expected else { throw isFrame ? VTImageError.dataTooShort : .invalidData }
        guard isFrame || data.count == expected else { throw VTImageError.invalidData }
        return VTImage(width: Int(sent.width), height: Int(sent.height), pixels: premultiplied())
    }

    /// The bytes the pixels take as they are sent (not PNG).
    private func pixelBytes() throws -> Int {
        guard sent.width > 0, sent.height > 0 else { throw VTImageError.dimensionsRequired }
        guard sent.width <= Self.maxSide, sent.height <= Self.maxSide else { throw VTImageError.dimensionsTooLarge }
        return Int(sent.width) * Int(sent.height) * (sent.format == .rgb ? 3 : 4)
    }

    private func premultiplied() -> [UInt8] {
        let width = Int(sent.width), height = Int(sent.height), row = width * (sent.format == .rgb ? 3 : 4)
        return [UInt8](unsafeUninitializedCapacity: width * height * 4) { target, count in
            data.withUnsafeBytes { source in
                var from = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: source.baseAddress!), height: vImagePixelCount(height),
                                         width: vImagePixelCount(width), rowBytes: row)
                var to = vImage_Buffer(data: target.baseAddress!, height: vImagePixelCount(height), width: vImagePixelCount(width),
                                       rowBytes: width * 4)
                if sent.format == .rgb {
                    vImageConvert_RGB888toRGBA8888(&from, nil, 255, &to, false, vImage_Flags(kvImageNoFlags))
                } else {
                    vImagePremultiplyData_RGBA8888(&from, &to, vImage_Flags(kvImageNoFlags))
                }
            }
            count = width * height * 4
        }
    }
}

// MARK: - Decoding

extension VTImageLoader {
    /// `data` without its zlib compression, at most one byte more than `limit`.
    private static func inflated(_ data: [UInt8], limit: Int) throws -> [UInt8] {
        // Grows with what comes: a few bytes can name any size.
        var out: [UInt8] = []
        try inflate(data) { piece in
            out += piece.prefix(limit + 1 - out.count)
            return out.count <= limit
        }
        return out
    }

    /// Gives `take` what is in the zlib stream `data`, piece by piece, until its end or `take` wants no more.
    private static func inflate(_ data: [UInt8], _ take: (UnsafeBufferPointer<UInt8>) -> Bool) throws {
        var stream = z_stream()
        guard inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw VTImageError.decompressionFailed
        }
        defer { inflateEnd(&stream) }
        let size = 1 << 16
        let isWhole = data.withUnsafeBufferPointer { input in
            withUnsafeTemporaryAllocation(of: UInt8.self, capacity: size) { piece in
                stream.next_in = UnsafeMutablePointer(mutating: input.baseAddress)
                stream.avail_in = UInt32(input.count)
                while true {
                    (stream.next_out, stream.avail_out) = (piece.baseAddress, UInt32(size))
                    let status = zlib.inflate(&stream, Z_NO_FLUSH)
                    guard status == Z_OK || status == Z_STREAM_END else { return false }
                    let isWanted = take(UnsafeBufferPointer(rebasing: piece[..<(size - Int(stream.avail_out))]))
                    if status == Z_STREAM_END || !isWanted { return true }
                }
            }
        }
        guard isWhole else { throw VTImageError.decompressionFailed }
    }

    /// Whether all rows of a PNG are there, undamaged: ImageIO also shows what it has of one that is cut off.
    private static func isWholePNG(_ data: [UInt8]) -> Bool {
        func number(_ at: Int) -> Int { data[at..<(at + 4)].reduce(0) { $0 << 8 | Int($1) } }
        var at = 8, header: ArraySlice<UInt8> = [], packed: [UInt8] = []
        // Chunks: the length, the name, as much data, and the checksum of name and data.
        while at + 12 <= data.count {
            let length = number(at), name = String(decoding: data[(at + 4)..<(at + 8)], as: UTF8.self)
            guard at + 12 + length <= data.count else { return false }
            let sum = data[(at + 4)..<(at + 8 + length)].withUnsafeBufferPointer { crc32(0, $0.baseAddress, UInt32($0.count)) }
            guard Int(sum) == number(at + 8 + length) else { return false }
            let body = data[(at + 8)..<(at + 8 + length)]
            if name == "IHDR" { header = body } else if name == "IDAT" { packed += body } else if !packed.isEmpty { break }
            at += 12 + length
        }
        guard header.count == 13 else { return false }
        let start = header.startIndex, width = number(start), height = number(start + 4), isInterlaced = header[start + 12] == 1
        let bits = Int(header[start + 8]) * ([2: 3, 4: 2, 6: 4][header[start + 9]] ?? 1)
        // Each row has a byte for its filter; an interlaced image is seven small ones: from which row and column, every how many.
        let passes = isInterlaced ? [(0, 0, 8, 8), (0, 4, 8, 8), (4, 0, 8, 4), (0, 2, 4, 4), (2, 0, 4, 2), (0, 1, 2, 2), (1, 0, 2, 1)]
            : [(0, 0, 1, 1)]
        let expected = passes.reduce(0) { sum, pass in
            let rows = (height - pass.0 + pass.2 - 1) / pass.2, columns = (width - pass.1 + pass.3 - 1) / pass.3
            return columns > 0 ? sum + max(rows, 0) * (1 + (columns * bits + 7) / 8) : sum
        }
        var count = 0
        try? inflate(packed) { count += $0.count; return count < expected }
        return count >= expected
    }

    private static func png(_ data: [UInt8]) throws -> VTImage {
        guard let source = CGImageSourceCreateWithData(Data(data) as CFData, nil), CGImageSourceGetType(source) == "public.png" as CFString,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { throw VTImageError.invalidData }
        // Before anything of this size is made.
        guard width <= maxSide, height <= maxSide else { throw VTImageError.dimensionsTooLarge }
        guard isWholePNG(data),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              image.width == width, image.height == height,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { throw VTImageError.invalidData }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let isDrawn = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .none
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard isDrawn else { throw VTImageError.invalidData }
        return VTImage(width: width, height: height, pixels: pixels)
    }
}

// MARK: - Files and shared memory

extension VTImageLoader {
    /// What the command asks for of a file: `S` bytes (0: all there are) from `O` on. With `temporaryIn` it is a temporary
    /// file, in a place for those and with the protocol's name in its path; it is removed then.
    private func file(_ name: String, temporaryIn directory: String?) throws -> [UInt8] {
        // Not waiting for a pipe that nobody writes to, and never the app's own terminal.
        let file = open(name, O_RDONLY | O_NONBLOCK | O_NOCTTY | O_CLOEXEC)
        guard file >= 0 else { throw VTImageError.invalidData }
        defer { close(file) }
        // The path of what is open now: a name could mean another file a moment later.
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(file, F_GETPATH, &buffer) == 0 else { throw VTImageError.invalidData }
        let path = String(cString: buffer)
        guard !path.hasPrefix("/dev/") else { throw VTImageError.invalidData }
        if let directory {
            guard Self.isTemporary(path, in: directory) else { throw VTImageError.notInTemporaryDirectory }
            guard path.contains("tty-graphics-protocol") else { throw VTImageError.wrongTemporaryName }
        }
        defer { if directory != nil { unlink(path) } }

        var status = stat()
        guard fstat(file, &status) == 0, status.st_mode & S_IFMT == S_IFREG else { throw VTImageError.invalidData }
        let there = max(0, Int(status.st_size) - Int(sent.offset)), size = sent.size > 0 ? Int(sent.size) : there
        guard size <= there, size <= limit else { throw VTImageError.invalidData }
        var bytes = [UInt8](repeating: 0, count: size), used = 0
        while used < size {
            let count = bytes.withUnsafeMutableBytes { pread(file, $0.baseAddress! + used, size - used, off_t(sent.offset) + off_t(used)) }
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { throw VTImageError.invalidData }
            used += count
        }
        return bytes
    }

    static func isTemporary(_ path: String, in directory: String) -> Bool {
        // `path` has no links in it, so neither may the directory.
        let real = realpath(directory, nil)
        defer { free(real) }
        return path.hasPrefix("/private/tmp/") || real.map { path.hasPrefix(String(cString: $0) + "/") } == true
    }

    /// What shared memory holds; it is removed then. It is as large as whole pages, so without `S` the size of the image says how
    /// much to read (compressed or PNG: all of it).
    private func sharedMemory(_ name: String) throws -> [UInt8] {
        guard name != "/" else { throw VTImageError.invalidData }
        let memory = cmds_vt_shm_open(name)
        guard memory >= 0 else { throw VTImageError.invalidData }
        defer {
            close(memory)
            shm_unlink(name)
        }
        var status = stat()
        guard fstat(memory, &status) == 0, status.st_size > 0 else { throw VTImageError.invalidData }
        let all = Int(status.st_size), there = all - Int(sent.offset)
        let size: Int
        if sent.size > 0 {
            size = Int(sent.size)
        } else if sent.isCompressed || sent.format == .png {
            size = there
        } else {
            size = try pixelBytes()
        }
        guard there >= 0, size <= there, size <= limit else { throw VTImageError.invalidData }
        guard let map = mmap(nil, all, PROT_READ, MAP_SHARED, memory, 0), map != MAP_FAILED else { throw VTImageError.invalidData }
        defer { munmap(map, all) }
        return [UInt8](UnsafeRawBufferPointer(start: map + Int(sent.offset), count: size))
    }
}
