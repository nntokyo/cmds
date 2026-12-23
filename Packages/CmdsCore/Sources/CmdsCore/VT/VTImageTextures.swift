#if canImport(Metal)
import Metal

/// The images of one terminal's last frame on the GPU. An image that shows again later is sent again.
final class VTImageTextures {
    // With the image, so that no other one gets its identifier meanwhile.
    private var kept: [ObjectIdentifier: (image: VTImage, texture: MTLTexture)] = [:]

    var count: Int { kept.count }

    subscript(image: VTImage) -> MTLTexture? { kept[ObjectIdentifier(image)]?.texture }

    /// Sends those of a frame that are new and lets the others go.
    func prepare(_ images: [VTImage], _ device: MTLDevice) {
        guard !images.isEmpty || !kept.isEmpty else { return }
        let old = kept
        kept = [:]
        for image in images where kept[ObjectIdentifier(image)] == nil {
            guard let texture = old[ObjectIdentifier(image)]?.texture ?? Self.texture(image, device) else { continue }
            kept[ObjectIdentifier(image)] = (image, texture)
        }
    }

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
