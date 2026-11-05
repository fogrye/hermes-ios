import ImageIO
import UniformTypeIdentifiers
import UIKit

/// Turns a picked photo into what `profiles.set_asset` takes (PNG, JPEG or WebP up to 2 MB): a square-bounded JPEG.
enum AvatarImageEncoder {
    static let mimeType = "image/jpeg"

    /// The photo scaled down to at most `maxPixel` on its long side (orientation applied) as JPEG.
    @concurrent
    static func jpeg(from data: Data, maxPixel: Int = 512, quality: Double = 0.85) async -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
