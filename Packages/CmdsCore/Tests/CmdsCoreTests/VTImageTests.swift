@testable import CmdsCore
import CoreGraphics
import CVTPTY
import ImageIO
import UniformTypeIdentifiers
import XCTest

/// Images that come with Kitty graphics commands: libghostty's graphics_image.zig tests, and a few more.
final class VTImageTests: XCTestCase {
    private typealias Transmission = VTGraphicsCommand.Transmission

    /// What becomes of an image: `2x1 01020304…`, or the error the program is told.
    private func load(_ sent: Transmission, _ parts: [UInt8]..., isFrame: Bool = false, in directory: String = NSTemporaryDirectory(),
                      limit: Int = VTImageLoader.maxBytes) -> String {
        do {
            var loader = try VTImageLoader(sent, payload: parts.first ?? [], temporaryDirectory: directory, limit: limit)
            for part in parts.dropFirst() { try loader.add(part) }
            let image = try loader.image(isFrame: isFrame)
            XCTAssertEqual(image.pixels.count, image.width * image.height * 4)
            return "\(image.width)x\(image.height) " + image.pixels.map { String(format: "%02x", $0) }.joined()
        } catch { return (error as? VTImageError)?.rawValue ?? "\(error)" }
    }

    private let invalid = "EINVAL: invalid data"

    // MARK: Pixels

    func testPixels() {
        XCTAssertEqual(load(.init(format: .rgb, width: 2, height: 1), [1, 2, 3, 4, 5, 6]), "2x1 010203ff040506ff")
        XCTAssertEqual(load(.init(format: .rgb, width: 1, height: 2), [1, 2, 3], [4, 5, 6]), "1x2 010203ff040506ff")
        // The colours are multiplied by the alpha.
        XCTAssertEqual(load(.init(width: 1, height: 3), [255, 100, 0, 255, 255, 100, 0, 51, 9, 9, 9, 0]), "1x3 ff6400ff3314003300000000")
    }

    func testSizes() {
        XCTAssertEqual(load(.init(height: 1), [1, 2, 3, 4]), "EINVAL: dimensions required")
        XCTAssertEqual(load(.init(width: 1), [1, 2, 3, 4]), "EINVAL: dimensions required")
        XCTAssertEqual(load(.init(width: 10001, height: 1), [1]), "EINVAL: dimensions too large")
        XCTAssertEqual(load(.init(width: 1, height: 10001), [1]), "EINVAL: dimensions too large")
        XCTAssertEqual(load(.init(width: 10000, height: 1), [UInt8](repeating: 0, count: 40000)).prefix(8), "10000x1 ")
        XCTAssertEqual(load(.init(width: 1, height: 10000), [UInt8](repeating: 0, count: 40000)).prefix(8), "1x10000 ")
        for count in [0, 3, 5] { XCTAssertEqual(load(.init(width: 1, height: 1), [UInt8](repeating: 1, count: count)), invalid) }
        XCTAssertEqual(load(.init(format: .unknown, width: 1, height: 1), [1, 2, 3, 4]), "EINVAL: unsupported format")
    }

    func testAFrameMayBringMore() {
        XCTAssertEqual(load(.init(format: .rgb, width: 1, height: 1), [1, 2, 3, 4], isFrame: true), "1x1 010203ff")
        XCTAssertEqual(load(.init(format: .rgb, width: 1, height: 1), [1, 2], isFrame: true), "ENODATA: insufficient data")
    }

    func testTooMuch() throws {
        XCTAssertEqual(VTImageLoader.maxBytes, 400 << 20)
        let sent = Transmission(width: 1, height: 1), pixel: [UInt8] = [1, 2, 3, 255], shown = "1x1 010203ff"
        XCTAssertEqual(load(sent, [1, 2], [3, 255], [], limit: 4), shown)
        XCTAssertEqual(load(sent, [1, 2], [3, 255], limit: 3), invalid)
        let path = Array(try file("image", pixel).path.utf8)
        for (medium, name) in [(Transmission.Medium.file, { path }), (.sharedMemory, { Array(try self.shared(pixel).utf8) })] {
            for size in [0, 4] as [UInt32] {
                let sent = Transmission(medium: medium, width: 1, height: 1, size: size)
                XCTAssertEqual(load(sent, try name(), limit: 4), shown)
                XCTAssertEqual(load(sent, try name(), limit: 3), invalid)
            }
        }
    }

    // MARK: Compressed

    private func deflated(_ bytes: [UInt8]) throws -> [UInt8] {
        // zlib's header, the raw stream, and the checksum.
        let raw = try (Data(bytes) as NSData).compressed(using: .zlib) as Data
        var a: UInt32 = 1, b: UInt32 = 0
        for byte in bytes { a = (a + UInt32(byte)) % 65521; b = (b + a) % 65521 }
        return [0x78, 0x9C] + raw + withUnsafeBytes(of: (b << 16 | a).bigEndian, Array.init)
    }

    func testCompressed() throws {
        let pixels = (0..<300).map { UInt8($0 % 250) }
        let sent = Transmission(format: .rgb, width: 10, height: 10, isCompressed: true), small = try deflated(pixels)
        let plain = load(.init(format: .rgb, width: 10, height: 10), pixels)
        XCTAssertEqual(load(sent, small), plain)
        XCTAssertEqual(load(sent, Array(small.prefix(20)), Array(small.dropFirst(20))), plain)
        XCTAssertEqual(load(sent, [], small), plain)
        // More or less than the size says, and what is no zlib stream or a broken one.
        XCTAssertEqual(load(sent, try deflated(pixels + [1])), invalid)
        XCTAssertEqual(load(sent, try deflated(pixels + pixels + pixels)), invalid)
        XCTAssertEqual(load(sent, try deflated(Array(pixels.dropLast()))), invalid)
        for bad in [[], pixels, Array(small.prefix(20)), Array(small.dropLast(6)), Array(small.dropLast()) + [small.last! ^ 1]] {
            XCTAssertEqual(load(sent, bad), "EINVAL: decompression failed")
        }
        XCTAssertEqual(load(.init(isCompressed: true), small), "EINVAL: dimensions required")
    }

    /// A few bytes that become more than an image may have: it is not the size at the end that stops them.
    func testABombIsStopped() throws {
        let sent = Transmission(format: .png, isCompressed: true)
        for (count, result) in [(10000, invalid), (10001, "EINVAL: decompression failed"), (1 << 20, "EINVAL: decompression failed")] {
            XCTAssertEqual(load(sent, try deflated([UInt8](repeating: 0, count: count)), limit: 10000), result, "\(count)")
        }
    }

    /// The colours are those of the file's profile.
    func testAColourProfile() throws {
        let pixels: [UInt8] = [255, 0, 0, 255]
        XCTAssertEqual(load(.init(format: .png), try png(1, 1, pixels, CGColorSpace.sRGB)), "1x1 ff0000ff")
        // A green sRGB cannot show, and a darker one it can.
        XCTAssertEqual(load(.init(format: .png), try png(1, 1, [0, 128, 0, 255], CGColorSpace.displayP3)).suffix(8).prefix(2), "00")
        XCTAssertNotEqual(load(.init(format: .png), try png(1, 1, [100, 128, 100, 255], CGColorSpace.displayP3)), "1x1 648064ff")
    }

    // MARK: PNG

    private func png(_ width: Int, _ height: Int, _ pixels: [UInt8], _ space: CFString = CGColorSpace.sRGB, type: UTType = .png) throws -> [UInt8] {
        let image = try XCTUnwrap(CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: XCTUnwrap(CGColorSpace(name: space)), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
            provider: XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData)), decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return [UInt8](data as Data)
    }

    func testPNG() throws {
        // From the top left, whatever size the command says.
        let pixels: [UInt8] = [255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 51]
        let file = try png(2, 2, pixels), expected = "2x2 ff0000ff00ff00ff0000ffff33333333"
        XCTAssertEqual(load(.init(format: .png), file), expected)
        XCTAssertEqual(load(.init(format: .png, width: 7, height: 9), Array(file.prefix(9)), Array(file.dropFirst(9))), expected)
        XCTAssertEqual(load(.init(format: .png, isCompressed: true), try deflated(file)), expected)
        // Cut off, empty, no PNG, too large.
        for bad in [Array(file.prefix(file.count / 2)), [], pixels, try png(2, 2, pixels, type: .tiff)] {
            XCTAssertEqual(load(.init(format: .png), bad), invalid)
        }
        for (width, height) in [(10001, 1), (1, 10001)] {
            let long = try png(width, height, [UInt8](repeating: 255, count: 40004))
            XCTAssertEqual(load(.init(format: .png), long), "EINVAL: dimensions too large")
        }
        XCTAssertEqual(load(.init(format: .png), try png(2, 1, [1, 2, 3, 255, 4, 5, 6, 255])), "2x1 010203ff040506ff")
        let path = try self.file("image", file).path
        XCTAssertEqual(load(.init(format: .png, medium: .file), Array(path.utf8)), expected)
    }

    /// A PNG of `header`'s kind whose rows are `rows` (each with its filter byte).
    private func rawPNG(_ width: UInt8, _ height: UInt8, depth: UInt8, colour: UInt8, interlaced: Bool, _ rows: [UInt8], more: [UInt8] = []) throws -> [UInt8] {
        func chunk(_ name: String, _ body: [UInt8]) -> [UInt8] {
            let content = Array(name.utf8) + body
            var sum = UInt32.max
            for byte in content {
                sum ^= UInt32(byte)
                for _ in 0..<8 { sum = sum & 1 == 1 ? sum >> 1 ^ 0xEDB8_8320 : sum >> 1 }
            }
            return withUnsafeBytes(of: UInt32(body.count).bigEndian, Array.init) + content + withUnsafeBytes(of: (~sum).bigEndian, Array.init)
        }
        return [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
            + chunk("IHDR", [0, 0, 0, width, 0, 0, 0, height, depth, colour, 0, 0, interlaced ? 1 : 0])
            + more + chunk("IDAT", try deflated(rows)) + chunk("IEND", [])
    }

    /// ImageIO shows what there is of a damaged one; here it is none.
    func testADamagedPNG() throws {
        var generator = SystemRandomNumberGenerator()
        let noise = (0..<100 * 100).flatMap { _ in [generator.next(), generator.next(), generator.next(), 255] as [UInt8] }
        let file = try png(100, 100, noise)
        XCTAssertEqual(load(.init(format: .png), file), "100x100 " + noise.map { String(format: "%02x", $0) }.joined())
        for part in [10, 50, 90, 99] { XCTAssertEqual(load(.init(format: .png), Array(file.prefix(file.count * part / 100))), invalid, "\(part)") }
        var flipped = file
        flipped[file.count / 2] ^= 1
        XCTAssertEqual(load(.init(format: .png), flipped), invalid)
    }

    func testKindsOfPNG() throws {
        // Grey, one bit a pixel: a row of ten takes two bytes.
        let bits: [UInt8] = [0, 0b1010_1010, 0b1000_0000]
        XCTAssertEqual(load(.init(format: .png), try rawPNG(10, 1, depth: 1, colour: 0, interlaced: false, bits)),
                       "10x1 " + (0..<10).map { $0 % 2 == 0 ? "ffffffff" : "000000ff" }.joined())
        XCTAssertEqual(load(.init(format: .png), try rawPNG(10, 1, depth: 1, colour: 0, interlaced: false, bits.dropLast())), invalid)
        // Interlaced, 3 by 3, RGB: the passes that have pixels are the 1st, 4th, 5th, 6th and 7th.
        func pixel(_ value: UInt8) -> [UInt8] { [value, value, value] }
        let rows = [0] + pixel(0) + [0] + pixel(2) + [0] + pixel(20) + pixel(22) + [0] + pixel(1) + [0] + pixel(21)
            + [0] + pixel(10) + pixel(11) + pixel(12)
        let shown = [0, 1, 2, 10, 11, 12, 20, 21, 22].map { String(format: "%02x%02x%02xff", $0, $0, $0) }.joined()
        XCTAssertEqual(load(.init(format: .png), try rawPNG(3, 3, depth: 8, colour: 2, interlaced: true, rows)), "3x3 " + shown)
        XCTAssertEqual(load(.init(format: .png), try rawPNG(3, 3, depth: 8, colour: 2, interlaced: true, rows.dropLast())), invalid)
        XCTAssertEqual(load(.init(format: .png), try rawPNG(1, 1, depth: 16, colour: 4, interlaced: false, [0, 9, 0, 255, 255])), "1x1 090909ff")
        XCTAssertEqual(load(.init(format: .png), try rawPNG(1, 1, depth: 16, colour: 6, interlaced: false, [0, 1, 0, 2, 0, 3, 0, 255, 255])), "1x1 010203ff")
    }

    // MARK: Files

    /// A file in a directory of its own, both gone after the test.
    private func file(_ name: String, _ bytes: [UInt8]) throws -> (path: String, directory: String) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("cmds-image-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        try Data(bytes).write(to: directory.appendingPathComponent(name))
        return (directory.appendingPathComponent(name).path, directory.path)
    }

    private func isThere(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    func testFile() throws {
        let (path, directory) = try file("image", [9, 9, 1, 2, 3, 4, 8]), name = Array(path.utf8)
        func sent(_ size: UInt32, _ offset: UInt32) -> Transmission { .init(medium: .file, width: 1, height: 1, size: size, offset: offset) }
        XCTAssertEqual(load(sent(4, 2), name).suffix(8), load(.init(width: 1, height: 1), [1, 2, 3, 4]).suffix(8))
        XCTAssertEqual(load(.init(format: .rgb, medium: .file, width: 1, height: 1, offset: 4), name), "1x1 030408ff")
        // Not as much there as asked for; more than the image has; past the end.
        for (size, offset) in [(6, 2), (0, 2), (0, 7), (4, 100), (0, 100)] as [(UInt32, UInt32)] {
            XCTAssertEqual(load(sent(size, offset), name), invalid, "\(size) \(offset)")
        }
        XCTAssertEqual(load(.init(format: .rgb, medium: .file, width: 1, height: 1, size: 4, offset: 4), name), invalid)
        XCTAssertTrue(isThere(path))
        for bad in [directory, path + "x", "", "/dev/zero", "/dev/null"] { XCTAssertEqual(load(sent(4, 0), Array(bad.utf8)), invalid, bad) }
        XCTAssertEqual(load(sent(4, 0), name + [0]), invalid)
    }

    func testAPipeIsNotWaitedFor() throws {
        let path = try file("image", []).path + "-pipe"
        XCTAssertEqual(mkfifo(path, 0o600), 0)
        XCTAssertEqual(load(.init(medium: .file, width: 1, height: 1), Array(path.utf8)), invalid)
    }

    func testTemporaryFile() throws {
        let sent = Transmission(format: .rgb, medium: .temporaryFile, width: 1, height: 1)
        let (path, directory) = try file("tty-graphics-protocol-1", [1, 2, 3])
        XCTAssertEqual(load(sent, Array(path.utf8), in: directory), "1x1 010203ff")
        XCTAssertFalse(isThere(path))
        // Removed too when it is no image.
        let short = try file("tty-graphics-protocol-1", [1, 2])
        XCTAssertEqual(load(sent, Array(short.path.utf8), in: short.directory), invalid)
        XCTAssertFalse(isThere(short.path))
        let less = try file("tty-graphics-protocol-1", [1, 2, 3])
        XCTAssertEqual(load(.init(format: .rgb, medium: .temporaryFile, width: 1, height: 1, size: 9), Array(less.path.utf8), in: less.directory),
                       invalid)
        XCTAssertFalse(isThere(less.path))
        // Left alone: another name, another place, a link in the right place to a file elsewhere.
        let other = try file("image", [1, 2, 3])
        XCTAssertEqual(load(sent, Array(other.path.utf8), in: other.directory), "EINVAL: temporary file not named correctly")
        let outside = try file("tty-graphics-protocol-1", [1, 2, 3])
        XCTAssertEqual(load(sent, Array(outside.path.utf8), in: directory), "EINVAL: temporary file not in temp dir")
        let link = directory + "/tty-graphics-protocol-2"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: outside.path)
        XCTAssertEqual(load(sent, Array(link.utf8), in: directory), "EINVAL: temporary file not in temp dir")
        XCTAssertTrue(isThere(other.path) && isThere(outside.path))
    }

    func testPlacesForTemporaryFiles() {
        XCTAssertTrue(VTImageLoader.isTemporary("/private/tmp/a", in: "/nowhere"))
        XCTAssertTrue(VTImageLoader.isTemporary("/usr/bin/a", in: "/usr/bin/"))
        XCTAssertTrue(VTImageLoader.isTemporary("/private/var/tmp/a", in: "/var/tmp"))
        for bad in ["/private/tmpx/a", "/usr/binx/a", "/etc/a"] { XCTAssertFalse(VTImageLoader.isTemporary(bad, in: "/usr/bin"), bad) }
        XCTAssertFalse(VTImageLoader.isTemporary("/etc/a", in: ""))
    }

    // MARK: Shared memory

    /// Shared memory that holds `bytes`, and its name.
    private func shared(_ bytes: [UInt8], _ prefix: String = "/cmds-") throws -> String {
        let name = "\(prefix)\(UInt32.random(in: 0 ... .max))"
        addTeardownBlock { shm_unlink(name) }
        let open = try XCTUnwrap(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "shm_open"))
        typealias Open = @convention(c) (UnsafePointer<CChar>, Int32, Int, Int, Int, Int, Int, Int, Int) -> Int32
        // The mode is a variadic argument: the third on Intel, on the stack on arm64.
        let memory = unsafeBitCast(open, to: Open.self)(name, O_RDWR | O_CREAT | O_EXCL, 0o600, 0, 0, 0, 0, 0, 0o600)
        XCTAssertGreaterThanOrEqual(memory, 0)
        defer { close(memory) }
        XCTAssertEqual(ftruncate(memory, off_t(bytes.count)), 0)
        let map = try XCTUnwrap(mmap(nil, bytes.count, PROT_WRITE, MAP_SHARED, memory, 0))
        XCTAssertNotEqual(map, MAP_FAILED)
        bytes.withUnsafeBytes { map.copyMemory(from: $0.baseAddress!, byteCount: bytes.count) }
        munmap(map, bytes.count)
        return name
    }

    func testSharedMemory() throws {
        func sent(_ size: UInt32 = 0, _ offset: UInt32 = 0) -> Transmission {
            .init(format: .rgb, medium: .sharedMemory, width: 1, height: 1, size: size, offset: offset)
        }
        // As much of it as the image has.
        let name = try shared([1, 2, 3, 4, 5, 6])
        XCTAssertEqual(load(sent(), Array(name.utf8)), "1x1 010203ff")
        XCTAssertEqual(load(sent(), Array(name.utf8)), invalid, "it is gone")
        XCTAssertEqual(load(sent(3, 2), Array(try shared([1, 2, 3, 4, 5, 6]).utf8)), "1x1 030405ff")
        // The name as it is given; all there is of compressed data.
        XCTAssertEqual(load(sent(), Array(try shared([1, 2, 3], "cmds.test/").utf8)), "1x1 010203ff")
        XCTAssertEqual(load(.init(format: .rgb, medium: .sharedMemory, width: 1, height: 1, isCompressed: true),
                            Array(try shared(try deflated([1, 2, 3])).utf8)), "1x1 010203ff")
        XCTAssertEqual(load(.init(format: .png, medium: .sharedMemory, offset: 1 << 20), Array(try shared([1]).utf8)), invalid)
        // Whole pages are there; past them there is nothing.
        for (size, offset) in [(0, 1 << 20), (1 << 20, 0)] as [(UInt32, UInt32)] {
            let name = try shared([1, 2, 3])
            XCTAssertEqual(load(sent(size, offset), Array(name.utf8)), invalid)
            XCTAssertLessThan(cmds_vt_shm_open(name), 0, "it is gone")
        }
        XCTAssertEqual(load(.init(medium: .sharedMemory, width: 10001, height: 1), Array(try shared([1]).utf8)), "EINVAL: dimensions too large")
        for bad in ["", "/", "/cmds-none"] { XCTAssertEqual(load(sent(), Array(bad.utf8)), invalid) }
    }

    func testAPNGInSharedMemory() throws {
        let name = try shared(try png(1, 1, [1, 2, 3, 255]))
        XCTAssertEqual(load(.init(format: .png, medium: .sharedMemory), Array(name.utf8)), "1x1 010203ff")
    }
}
