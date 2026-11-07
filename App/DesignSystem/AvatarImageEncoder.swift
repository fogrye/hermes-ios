import ImageIO
import UniformTypeIdentifiers
import UIKit

/// Turns a picked photo into what `profiles.set_asset` takes (PNG, JPEG or WebP up to 2 MB): a downscaled JPEG, or a PNG
/// when the picture has transparency (a JPEG would flatten it onto black).
enum AvatarImageEncoder {
    struct Encoded: Sendable {
        var data: Data
        var mimeType: String
    }

    /// The most `profiles.set_asset` accepts.
    nonisolated private static let byteLimit = 2_000_000

    /// The photo scaled down to at most `maxPixel` on its long side (orientation applied).
    @concurrent
    static func encode(from data: Data, maxPixel: Int = 512, quality: Double = 0.85) async -> Encoded? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let hasAlpha = properties?[kCGImagePropertyHasAlpha] as? Bool ?? false
        var edge = maxPixel
        while edge >= 128 {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: edge,
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            let type = hasAlpha ? UTType.png : UTType.jpeg
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { return nil }
            if output.length <= byteLimit { return Encoded(data: output as Data, mimeType: type.preferredMIMEType ?? "image/jpeg") }
            edge /= 2
        }
        return nil
    }
}
