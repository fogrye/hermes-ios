import ImageIO
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import Hermes

/// Which part of a picture an avatar shows: Desktop's `normalizeAvatarImage` keeps the centered square (side = the shorter
/// side), and so does everything that stores or draws an avatar here.
@MainActor
struct AvatarImageTests {
    private static let red = UIColor.red, green = UIColor.green, blue = UIColor.blue

    /// A `width` × `height` px bitmap: the three equal bands along its longer side red, green, blue.
    private static func bands(width: Int, height: Int, opaque: Bool = true) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = opaque
        let horizontal = width >= height
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { context in
            for (index, color) in [red, green, blue].enumerated() {
                color.setFill()
                let rect = horizontal
                    ? CGRect(x: width * index / 3, y: 0, width: width / 3 + 1, height: height)
                    : CGRect(x: 0, y: height * index / 3, width: width, height: height / 3 + 1)
                context.fill(rect)
            }
        }
    }

    /// RGBA of one pixel.
    private static func pixel(_ image: CGImage, x: Int, y: Int) -> [Int] {
        var bytes = [UInt8](repeating: 0, count: 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
            context?.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
        }
        return bytes.map(Int.init)
    }

    private static func isGreen(_ rgba: [Int]) -> Bool { rgba[1] > 180 && rgba[0] < 90 && rgba[2] < 90 }
    private static func isRed(_ rgba: [Int]) -> Bool { rgba[0] > 180 && rgba[1] < 90 && rgba[2] < 90 }

    private static func decode(_ data: Data) throws -> CGImage {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    private func assertAllGreen(_ image: CGImage) {
        let last = image.width - 1
        for (x, y) in [(0, 0), (last, 0), (0, last), (last, last), (last / 2, last / 2)] {
            #expect(Self.isGreen(Self.pixel(image, x: x, y: y)), "pixel \(x),\(y) is outside the centered square")
        }
    }

    @Test func aLandscapePictureKeepsItsCenteredSquare() async throws {
        let photo = try #require(Self.bands(width: 600, height: 200).pngData())
        let encoded = try #require(await AvatarImageEncoder.encode(from: photo))
        let image = try Self.decode(encoded.data)
        #expect(image.width == 200 && image.height == 200)
        assertAllGreen(image)
        #expect(encoded.mimeType == "image/jpeg")
    }

    @Test func aPortraitPictureKeepsItsCenteredSquare() async throws {
        let photo = try #require(Self.bands(width: 200, height: 600).pngData())
        let image = try Self.decode(try #require(await AvatarImageEncoder.encode(from: photo)).data)
        #expect(image.width == 200 && image.height == 200)
        assertAllGreen(image)
    }

    @Test func theSquareIsDownscaledToTheEdgeAndNeverScaledUp() async throws {
        let big = try #require(Self.bands(width: 3000, height: 1500).pngData())
        let scaled = try Self.decode(try #require(await AvatarImageEncoder.encode(from: big)).data)
        #expect(scaled.width == 512 && scaled.height == 512)
        let small = try #require(Self.bands(width: 90, height: 60).pngData())
        let kept = try Self.decode(try #require(await AvatarImageEncoder.encode(from: small)).data)
        #expect(kept.width == 60 && kept.height == 60)
    }

    /// A camera stores a portrait as landscape pixels plus an orientation. The square is cut from the picture as it is
    /// seen, and the pixels are turned upright.
    @Test func theOrientationIsAppliedBeforeTheSquareIsCut() async throws {
        // Stored 300 × 100: the middle square has a red top-left quadrant on white, the sides are gray.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let stored = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 100), format: format).image { _ in
            UIColor.gray.setFill()
            UIRectFill(CGRect(x: 0, y: 0, width: 300, height: 100))
            UIColor.white.setFill()
            UIRectFill(CGRect(x: 100, y: 0, width: 100, height: 100))
            UIColor.red.setFill()
            UIRectFill(CGRect(x: 100, y: 0, width: 50, height: 50))
        }
        let output = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil))
        // Orientation 6: displayed rotated 90° clockwise, so the stored top-left lands top-right.
        CGImageDestinationAddImage(
            destination, try #require(stored.cgImage), [kCGImagePropertyOrientation: 6] as CFDictionary
        )
        #expect(CGImageDestinationFinalize(destination))
        let encoded = try #require(await AvatarImageEncoder.encode(from: output as Data))
        let image = try Self.decode(encoded.data)
        #expect(image.width == 100 && image.height == 100)
        #expect(Self.isRed(Self.pixel(image, x: 90, y: 10)), "stored top-left shows top-right")
        let topLeft = Self.pixel(image, x: 10, y: 10)
        #expect(topLeft[0] > 200 && topLeft[1] > 200 && topLeft[2] > 200, "the rest of the square is white")
    }

    @Test func aTransparentPictureStaysAPNGWithItsTransparency() async throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let clear = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 100), format: format).pngData { _ in
            UIColor.green.setFill()
            UIRectFill(CGRect(x: 100, y: 0, width: 50, height: 100))
        }
        let encoded = try #require(await AvatarImageEncoder.encode(from: clear))
        #expect(encoded.mimeType == "image/png")
        let image = try Self.decode(encoded.data)
        #expect(image.width == 100 && image.height == 100)
        #expect(Self.pixel(image, x: 80, y: 50)[3] == 0, "transparent stays transparent")
        #expect(Self.isGreen(Self.pixel(image, x: 10, y: 50)))
    }

    @Test func theThumbnailOfAnyPictureIsItsCenteredSquare() async throws {
        let landscape = try #require(Self.bands(width: 900, height: 300).pngData())
        let thumbnail = try #require(await AvatarThumbnail.make(from: landscape))
        let cgImage = try #require(thumbnail.cgImage)
        #expect(cgImage.width == 256 && cgImage.height == 256, "short side 300 is cut to the 256 px bound")
        assertAllGreen(cgImage)
        let portrait = try #require(Self.bands(width: 100, height: 400).pngData())
        let small = try #require(await AvatarThumbnail.make(from: portrait)?.cgImage)
        #expect(small.width == 100 && small.height == 100, "a small picture is not scaled up")
        assertAllGreen(small)
        #expect(await AvatarThumbnail.make(from: Data([1, 2, 3])) == nil)
    }
}
