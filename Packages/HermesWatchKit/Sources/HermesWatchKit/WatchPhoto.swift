import CoreGraphics
import Foundation
import HermesCore
import ImageIO
import UniformTypeIdentifiers

/// An agent's photo as the Watch draws it: the picture's centred square at most `edge` px on a side, as PNG (it keeps
/// transparency; the avatar is drawn over the row's own background).
enum WatchPhoto {
    static let edge = 96

    /// Desktop stores a 160 × 160 px PNG of every generated face or shape as the agent's server-side picture. It is not a photo:
    /// the look draws the agent instead.
    static func isFaceRaster(_ data: Data) -> Bool {
        let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        guard data.count >= 24, data.prefix(8).elementsEqual(signature) else { return false }
        let bytes = [UInt8](data[data.startIndex + 16..<data.startIndex + 24])
        func value(_ offset: Int) -> UInt32 { bytes[offset..<offset + 4].reduce(0) { $0 << 8 | UInt32($1) } }
        return value(0) == 160 && value(4) == 160
    }

    /// A custom photo rides in `ui_meta["hermes-bots"].image` as a data URL.
    static func embeddedImage(in bot: BotProfile) -> Data? {
        guard let image = bot.meta?.image, image.hasPrefix("data:"), let comma = image.firstIndex(of: ",") else { return nil }
        return Data(base64Encoded: String(image[image.index(after: comma)...]), options: .ignoreUnknownCharacters)
    }

    /// Decodes and downsamples off the main actor.
    @concurrent
    static func thumbnail(from data: Data) async -> Data? {
        makeThumbnail(from: data)
    }

    static func makeThumbnail(from data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: edge * 2,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let side = min(image.width, image.height)
        let crop = CGRect(x: (image.width - side) / 2, y: (image.height - side) / 2, width: side, height: side)
        guard side > 0, let square = image.cropping(to: crop) else { return nil }
        let size = min(edge, side)
        guard let context = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(square, in: CGRect(x: 0, y: 0, width: size, height: size))
        guard let scaled = context.makeImage() else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, scaled, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
