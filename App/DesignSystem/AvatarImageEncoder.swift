import ImageIO
import UniformTypeIdentifiers
import UIKit

/// The centered square of a picture, as Desktop's `normalizeAvatarImage` cuts it before `profiles.set_asset`: the side is the
/// picture's shorter side (orientation applied) and the square sits in the middle of the longer one. Every client draws an
/// avatar from that region, so a picture looks the same on all of them.
nonisolated enum AvatarSquare {
    /// The centered square of the first image in `source`, at most `edge` px on a side (never scaled up).
    static func image(from source: CGImageSource, edge: Int) -> CGImage? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0
        else { return nil }
        // ImageIO bounds the longer side, whichever way the orientation turns the picture: scale it so that the shorter
        // side lands on `target`.
        let shorter = min(width, height), longer = max(width, height)
        let target = min(edge, shorter)
        let maxPixel = min(Int((Double(longer) * Double(target) / Double(shorter)).rounded(.up)), 8192)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let scaled = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let side = min(scaled.width, scaled.height)
        let square = CGRect(x: (scaled.width - side) / 2, y: (scaled.height - side) / 2, width: side, height: side)
        return scaled.cropping(to: square)
    }
}

/// Turns a picked photo into what `profiles.set_asset` takes (PNG, JPEG or WebP up to 2 MB): its centered square, as Desktop
/// stores it, downscaled; a JPEG, or a PNG when the picture has transparency (a JPEG would flatten it onto black).
enum AvatarImageEncoder {
    struct Encoded: Sendable {
        var data: Data
        var mimeType: String
    }

    /// The most `profiles.set_asset` accepts.
    nonisolated private static let byteLimit = 2_000_000

    /// The centered square of the photo (orientation applied), at most `edge` px on a side.
    @concurrent
    static func encode(from data: Data, edge: Int = 512, quality: Double = 0.85) async -> Encoded? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let hasAlpha = properties?[kCGImagePropertyHasAlpha] as? Bool ?? false
        let type = hasAlpha ? UTType.png : UTType.jpeg
        var edge = edge
        while edge >= 128 {
            guard let image = AvatarSquare.image(from: source, edge: edge) else { return nil }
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
