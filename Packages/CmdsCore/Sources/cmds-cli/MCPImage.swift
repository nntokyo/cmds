import CmdsCore
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// An image for an MCP tool result, small enough for an agent to take in (#745): a model API refuses an image much
/// over 5 MB of base64, and a large screenshot of a busy page (a game, photos) can be more as a PNG. Such a PNG is
/// sent as a JPEG, scaled down when that is still too large.
enum MCPImage {
    /// Largest image sent as it is, in bytes (about 4.7 MB of base64).
    static let maxBytes = 3_500_000

    /// The image as MCP content: `data` (base64), `mimeType`, and a note when it was changed to fit.
    static func content(png: Data) -> (json: JSONValue, note: String?) {
        guard png.count > maxBytes, let fitted = fitted(png) else {
            return (.object(["type": "image", "data": .string(png.base64EncodedString()), "mimeType": "image/png"]), nil)
        }
        let json: JSONValue = .object(["type": "image", "data": .string(fitted.data.base64EncodedString()),
                                       "mimeType": "image/jpeg"])
        return (json, "(The PNG was \(png.count / 1_000_000) MB: sent as a JPEG\(fitted.scaled ? " scaled to \(fitted.width)×\(fitted.height) pixels" : ""), to fit an agent's image size limit.)")
    }

    /// A JPEG of `png` under `maxBytes`: full size first, then halved until it fits. nil when it cannot be read.
    static func fitted(_ png: Data) -> (data: Data, width: Int, height: Int, scaled: Bool)? {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let full = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        var maxSide = max(full.width, full.height)
        var image = full
        for _ in 0..<6 {
            if let jpeg = jpeg(image), jpeg.count <= maxBytes || maxSide <= 512 {
                return (jpeg, image.width, image.height, image.width != full.width)
            }
            maxSide /= 2
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                            kCGImageSourceThumbnailMaxPixelSize: maxSide,
                                            kCGImageSourceCreateThumbnailWithTransform: true]
            guard let smaller = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            image = smaller
        }
        return nil
    }

    private static func jpeg(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
