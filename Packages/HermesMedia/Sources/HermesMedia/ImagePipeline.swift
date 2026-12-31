import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Result of preparing an image for upload.
struct ProcessedImage: Equatable {
    var data: Data
    var mimeType: String
    var fileExtension: String
    var thumbnail: Data?
    var pixelSize: CGSize
}

/// Downscaling and re-encoding with ImageIO only (CoreGraphics + ImageIO, no UIKit) so it runs and is tested on macOS.
enum ImagePipeline {
    static let maxLongEdge = 2048
    static let thumbnailLongEdge = 160
    static let jpegQuality = 0.85
    static let thumbnailQuality = 0.7
    /// A source with alpha stays PNG when the re-encoded PNG is at most this large.
    static let maxPNGBytes = 1_000_000
    /// An animated GIF, WebP or APNG up to this size (and `maxLongEdge` on its long side) is sent as it is: re-encoding keeps one
    /// frame. A bigger one is a still frame, as every picture was before.
    static let maxAnimatedBytes = 5_000_000

    /// Applies EXIF orientation, limits the long edge to `maxLongEdge`, and encodes JPEG (PNG when alpha is present and small).
    /// A small animated picture is the exception: it is sent unchanged (`maxAnimatedBytes`).
    static func process(_ data: Data) throws -> ProcessedImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else {
            throw AttachmentError.unreadable
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
        guard width > 0, height > 0 else { throw AttachmentError.unreadable }
        let hasAlpha = properties?[kCGImagePropertyHasAlpha] as? Bool ?? false

        // `…FromImageAlways` + `…WithTransform` yields the (possibly full-size) image with orientation applied.
        guard let image = scaledImage(source, maxPixelSize: min(max(width, height), maxLongEdge)),
              let thumbnail = scaledImage(source, maxPixelSize: thumbnailLongEdge) else {
            throw AttachmentError.unreadable
        }
        if let animation = AnimationReader.info(of: data), animation.format != .heics,
           data.count <= maxAnimatedBytes, max(width, height) <= maxLongEdge {
            let (mimeType, fileExtension) = switch animation.format {
            case .gif: ("image/gif", "gif")
            case .webp: ("image/webp", "webp")
            default: ("image/png", "png")
            }
            return ProcessedImage(
                data: data, mimeType: mimeType, fileExtension: fileExtension,
                thumbnail: encode(flattenedOnWhite(thumbnail), as: .jpeg, quality: thumbnailQuality),
                pixelSize: CGSize(width: width, height: height)
            )
        }
        return try encodeForUpload(image, thumbnail: thumbnail, hasAlpha: hasAlpha)
    }

    /// A JPEG of at most `maxBytes` (the smallest size tried when even that is larger).
    static func compact(_ data: Data, maxBytes: Int) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        var smallest: Data?
        for (longEdge, quality) in [(2048, 0.6), (1600, 0.6), (1280, 0.55), (960, 0.5), (640, 0.5)] {
            guard let image = scaledImage(source, maxPixelSize: longEdge),
                  let jpeg = encode(flattenedOnWhite(image), as: .jpeg, quality: quality) else { return smallest }
            if jpeg.count <= maxBytes { return jpeg }
            smallest = jpeg
        }
        return smallest
    }

    /// Same pipeline for an already decoded, upright image (camera capture): resizes, then encodes exactly once.
    static func process(_ original: CGImage) throws -> ProcessedImage {
        let hasAlpha: Bool
        switch original.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: hasAlpha = false
        default: hasAlpha = true
        }
        guard let image = resized(original, maxLongEdge: maxLongEdge, hasAlpha: hasAlpha),
              let thumbnail = resized(original, maxLongEdge: thumbnailLongEdge, hasAlpha: hasAlpha) else {
            throw AttachmentError.unreadable
        }
        return try encodeForUpload(image, thumbnail: thumbnail, hasAlpha: hasAlpha)
    }

    private static func encodeForUpload(_ image: CGImage, thumbnail: CGImage, hasAlpha: Bool) throws -> ProcessedImage {
        var encoded: (data: Data, type: UTType)?
        if hasAlpha, let png = encode(image, as: .png, quality: nil), png.count <= maxPNGBytes {
            encoded = (png, .png)
        }
        if encoded == nil {
            guard let jpeg = encode(flattenedOnWhite(image), as: .jpeg, quality: jpegQuality) else {
                throw AttachmentError.unreadable
            }
            encoded = (jpeg, .jpeg)
        }
        guard let (output, type) = encoded else { throw AttachmentError.unreadable }
        return ProcessedImage(
            data: output,
            mimeType: type.preferredMIMEType ?? "application/octet-stream",
            fileExtension: type == .png ? "png" : "jpg",
            thumbnail: encode(flattenedOnWhite(thumbnail), as: .jpeg, quality: thumbnailQuality),
            pixelSize: CGSize(width: image.width, height: image.height)
        )
    }

    /// `image` scaled down so its long edge is at most `maxLongEdge` (returned unchanged when already small).
    private static func resized(_ image: CGImage, maxLongEdge: Int, hasAlpha: Bool) -> CGImage? {
        let longEdge = max(image.width, image.height)
        guard longEdge > maxLongEdge else { return image }
        let scale = Double(maxLongEdge) / Double(longEdge)
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        let alpha = hasAlpha ? CGImageAlphaInfo.premultipliedLast : CGImageAlphaInfo.noneSkipLast
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: alpha.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// `name.heic` → `name.jpg` (extension follows the encoded format); empty names become `fallback`.
    static func filename(_ original: String, extension fileExtension: String, fallback: String = "image") -> String {
        let base = original.isEmpty ? "" : URL(fileURLWithPath: original).deletingPathExtension().lastPathComponent
        let name = base.isEmpty || base == "/" ? fallback : base
        return "\(name).\(fileExtension)"
    }

    // MARK: - ImageIO

    private static func scaledImage(_ source: CGImageSource, maxPixelSize: Int) -> CGImage? {
        // `…FromImageAlways` + `…WithTransform` yields the (possibly full-size) image with orientation applied.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func encode(_ image: CGImage, as type: UTType, quality: Double?) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else { return nil }
        var options: [CFString: Any] = [:]
        if let quality { options[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    /// JPEG has no alpha; composite transparent pixels over white instead of letting them turn black.
    private static func flattenedOnWhite(_ image: CGImage) -> CGImage {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast:
            return image
        default:
            break
        }
        guard let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return image }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(rect)
        context.draw(image, in: rect)
        return context.makeImage() ?? image
    }
}
