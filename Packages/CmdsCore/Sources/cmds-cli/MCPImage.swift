import CmdsCore
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// An image for an MCP tool result that an agent can take in (#745): a model API refuses an image much over 5 MB of
/// base64 or with a side over 8000 pixels, and a screenshot of a busy page (a game, photos) or a long full page can be
/// more. Such a PNG is sent as a JPEG (on white, for transparent parts), scaled down until it fits.
/// An agent pays for an image by its pixels, on every turn that still holds it: a page captured at 2× is sent at one
/// pixel per CSS pixel unless the full resolution is asked for (#1434).
enum MCPImage {
    /// Largest image sent, in bytes (about 4.7 MB of base64).
    static let maxBytes = 3_500_000
    /// Longest side sent, in pixels.
    static let maxSide = 8000

    /// The image as MCP content, and a note when it was changed to fit. With `cssWidth`, a wider image is first scaled
    /// down to that many pixels (no note: the picture is then in CSS pixels, as the tool says).
    static func content(png: Data, cssWidth: Int? = nil) -> (json: JSONValue, note: String?) {
        content(asked: cssWidth.flatMap { scaled(png: png, toWidth: $0) } ?? png)
    }

    private static func content(asked png: Data) -> (json: JSONValue, note: String?) {
        let asIs: JSONValue = .object(["type": "image", "data": .string(png.base64EncodedString()), "mimeType": "image/png"])
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return (asIs, nil) }
        guard png.count > maxBytes || max(image.width, image.height) > maxSide else { return (asIs, nil) }
        guard let fitted = fitted(image) else {
            return (.object(["type": "text", "text": .string("The screenshot (\(megabytes(png.count)) MB, \(image.width)×\(image.height) pixels) is too large to send, and it could not be made smaller. Capture a smaller area (selector) or the visible page.")]), nil)
        }
        let json: JSONValue = .object(["type": "image", "data": .string(fitted.data.base64EncodedString()),
                                       "mimeType": "image/jpeg"])
        let scaled = fitted.width != image.width ? " scaled to \(fitted.width)×\(fitted.height) pixels" : ""
        return (json, "(The PNG was \(megabytes(png.count)) MB, \(image.width)×\(image.height) pixels: sent as a JPEG\(scaled), to fit an agent's image limits.)")
    }

    /// A JPEG of `image` within `maxBytes` and `maxSide`: at most `maxSide`, then halved until it fits (the last try
    /// at 256 pixels is returned as it is). nil when it cannot be drawn or encoded.
    static func fitted(_ image: CGImage) -> (data: Data, width: Int, height: Int)? {
        var scale = min(1, Double(maxSide) / Double(max(image.width, image.height)))
        while true {
            let width = max(1, Int((Double(image.width) * scale).rounded()))
            let height = max(1, Int((Double(image.height) * scale).rounded()))
            guard let jpeg = jpeg(image, width: width, height: height) else { return nil }
            if jpeg.count <= maxBytes || max(width, height) <= 256 { return (jpeg, width, height) }
            scale /= 2
        }
    }

    /// `png` at `width` pixels, still a PNG (text stays sharp); nil when it is not wider or cannot be read.
    static func scaled(png: Data, toWidth width: Int) -> Data? {
        guard width > 0, let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil), image.width > width else { return nil }
        let height = max(1, Int((Double(image.height) * Double(width) / Double(image.width)).rounded()))
        return encoded(image, width: width, height: height, as: .png)
    }

    /// `image` drawn at `width`×`height` on white, as a JPEG.
    private static func jpeg(_ image: CGImage, width: Int, height: Int) -> Data? {
        encoded(image, width: width, height: height, as: .jpeg)
    }

    private static func encoded(_ image: CGImage, width: Int, height: Int, as type: UTType) -> Data? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let drawn = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, drawn, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    private static func megabytes(_ bytes: Int) -> String { String(format: "%.1f", Double(bytes) / 1_000_000) }
}
