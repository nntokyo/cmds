#if canImport(Metal)
import Metal

/// The images of one terminal on the GPU: those of its last frame, and of the others the ones shown last, as long as the terminal
/// has them, so that an image that comes and goes is not sent each time.
final class VTImageTextures {
    private struct Kept {
        /// The terminal's; gone when that let go of it.
        weak var image: VTImage?
        var texture: MTLTexture
        var bytes: Int
        /// The last one that showed it.
        var frame: Int
    }

    private var kept: [ObjectIdentifier: Kept] = [:]
    private var frame = 0
    private let unseenLimit: Int

    /// `unseenLimit`: the most bytes of images that the last frame does not show.
    init(unseenLimit: Int = 64 << 20) { self.unseenLimit = unseenLimit }

    var count: Int { kept.count }

    /// Another image may have the identifier of one that is gone.
    subscript(image: VTImage) -> MTLTexture? { kept[ObjectIdentifier(image)].flatMap { $0.image === image ? $0.texture : nil } }

    /// Sends the images of a frame that are new.
    func prepare(_ images: [VTImage], _ device: MTLDevice) {
        guard !images.isEmpty || !kept.isEmpty else { return }
        frame += 1
        for image in images {
            let id = ObjectIdentifier(image)
            if self[image] != nil {
                kept[id]!.frame = frame
            } else {
                kept[id] = Self.texture(image, device).map { Kept(image: image, texture: $0, bytes: image.pixels.count, frame: frame) }
            }
        }
        kept = kept.filter { $0.value.image != nil }
        var unseen = 0
        for (id, old) in kept.filter({ $0.value.frame < frame }).sorted(by: { $0.value.frame > $1.value.frame }) {
            unseen += old.bytes
            if unseen > unseenLimit { kept[id] = nil }
        }
    }

    func removeAll() { kept = [:] }

    private static func texture(_ image: VTImage, _ device: MTLDevice) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: image.width, height: image.height,
                                                                  mipmapped: false)
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        image.pixels.withUnsafeBytes {
            texture.replace(region: MTLRegionMake2D(0, 0, image.width, image.height), mipmapLevel: 0, withBytes: $0.baseAddress!,
                            bytesPerRow: image.width * 4)
        }
        return texture
    }
}
#endif
