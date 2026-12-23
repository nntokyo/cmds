import Accelerate
import CoreGraphics
import CVTPTY
import Foundation
import ImageIO
import zlib

/// An image a program sent (Kitty graphics), decoded.
struct VTImage: Equatable, Sendable {
    var width: Int
    var height: Int
    /// RGBA, premultiplied, row by row from the top. libghostty keeps RGB as it is and multiplies when it draws.
    var pixels: [UInt8]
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
    private var data: [UInt8] = []

    init(_ sent: VTGraphicsCommand.Transmission, payload: [UInt8], temporaryDirectory: String = NSTemporaryDirectory()) throws {
        self.sent = sent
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
        case .file: try Self.file(name, sent, temporaryIn: nil)
        case .temporaryFile: try Self.file(name, sent, temporaryIn: temporaryDirectory)
        case .sharedMemory: try sharedMemory(name)
        }
    }

    /// The next part of the data.
    mutating func add(_ part: [UInt8]) throws {
        guard data.count + part.count <= Self.maxBytes else { throw VTImageError.invalidData }
        if data.isEmpty { data = part } else { data += part }
    }

    /// The image, all of its data being there. `isFrame`: of an animation, which may bring more than it needs.
    consuming func image(isFrame: Bool = false) throws -> VTImage {
        if sent.isCompressed { data = try Self.inflated(data, expected: sent.format == .png ? nil : try? pixelBytes()) }
        if sent.format == .png { return try Self.png(data) }
        let expected = try pixelBytes()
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
    /// `data` without its zlib compression. `expected`: how much that is, when known.
    private static func inflated(_ data: [UInt8], expected: Int?) throws -> [UInt8] {
        var stream = z_stream()
        guard inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw VTImageError.decompressionFailed
        }
        defer { inflateEnd(&stream) }
        // One more than expected, so that the end is found without growing.
        var out = [UInt8](repeating: 0, count: expected.map { $0 + 1 } ?? min(max(data.count * 4, 4096), maxBytes))
        var used = 0
        let status = data.withUnsafeBufferPointer { input in
            stream.next_in = UnsafeMutablePointer(mutating: input.baseAddress)
            stream.avail_in = UInt32(input.count)
            while true {
                let room = out.count - used
                let status = out.withUnsafeMutableBufferPointer { buffer in
                    stream.next_out = buffer.baseAddress! + used
                    stream.avail_out = UInt32(room)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                used += room - Int(stream.avail_out)
                guard status == Z_OK, stream.avail_out == 0, out.count <= maxBytes else { return status }
                out += [UInt8](repeating: 0, count: min(out.count, maxBytes + 1 - out.count))
            }
        }
        guard status == Z_STREAM_END, used <= maxBytes else { throw VTImageError.decompressionFailed }
        out.removeSubrange(used...)
        return out
    }

    private static func png(_ data: [UInt8]) throws -> VTImage {
        guard let source = CGImageSourceCreateWithData(Data(data) as CFData, nil), CGImageSourceGetType(source) == "public.png" as CFString,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { throw VTImageError.invalidData }
        // Before anything of this size is made.
        guard width <= maxSide, height <= maxSide else { throw VTImageError.dimensionsTooLarge }
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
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
    private static func file(_ name: String, _ sent: VTGraphicsCommand.Transmission, temporaryIn directory: String?) throws -> [UInt8] {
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
            guard isTemporary(path, in: directory) else { throw VTImageError.notInTemporaryDirectory }
            guard path.contains("tty-graphics-protocol") else { throw VTImageError.wrongTemporaryName }
        }
        defer { if directory != nil { unlink(path) } }

        var status = stat()
        guard fstat(file, &status) == 0, status.st_mode & S_IFMT == S_IFREG else { throw VTImageError.invalidData }
        let there = max(0, Int(status.st_size) - Int(sent.offset)), size = sent.size > 0 ? Int(sent.size) : there
        guard size <= there, size <= maxBytes else { throw VTImageError.invalidData }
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
        let real = realpath(directory, nil)
        defer { free(real) }
        return ["/private/tmp", directory, real.map { String(cString: $0) } ?? ""].contains { place in
            let place = place.hasSuffix("/") ? String(place.dropLast()) : place
            return !place.isEmpty && path.hasPrefix(place + "/")
        }
    }

    /// Shared memory, which is removed then. It is as large as whole pages: how much counts the size of the image says.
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
        guard there >= 0, size <= there, size <= Self.maxBytes else { throw VTImageError.invalidData }
        guard let map = mmap(nil, all, PROT_READ, MAP_SHARED, memory, 0), map != MAP_FAILED else { throw VTImageError.invalidData }
        defer { munmap(map, all) }
        return [UInt8](UnsafeRawBufferPointer(start: map + Int(sent.offset), count: size))
    }
}
