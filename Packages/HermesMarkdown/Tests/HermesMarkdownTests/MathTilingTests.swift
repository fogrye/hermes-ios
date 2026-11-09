import CoreGraphics
import Testing
@testable import HermesMarkdownUI

/// A formula wider than the window used to come out cut off (`\sum … d_0 (2^n - 1)` lost its `1)`): its box is now snapshotted
/// in pieces no larger than the window and the pieces are joined.
@Suite("Math tiling")
struct MathTilingTests {
    @Test("a box that fits the window is one piece")
    func single() {
        #expect(MathTiling.tiles(width: 300, height: 90, maxWidth: 402, maxHeight: 874) == [.init(x: 0, y: 0, width: 300, height: 90)])
    }

    @Test("a wide box is cut left to right, the last piece is what is left")
    func wide() {
        let tiles = MathTiling.tiles(width: 1000, height: 90, maxWidth: 402, maxHeight: 874)
        #expect(tiles == [
            .init(x: 0, y: 0, width: 402, height: 90), .init(x: 402, y: 0, width: 402, height: 90),
            .init(x: 804, y: 0, width: 196, height: 90),
        ])
    }

    @Test("a box larger than the window both ways is a grid whose pieces add up to the box exactly")
    func grid() {
        let tiles = MathTiling.tiles(width: 900, height: 2000, maxWidth: 400, maxHeight: 800)
        #expect(tiles.count == 9)
        #expect(tiles.allSatisfy { $0.width <= 400 && $0.height <= 800 && $0.width > 0 && $0.height > 0 })
        #expect(tiles.reduce(0) { $0 + $1.width * $1.height } == 900 * 2000)
        #expect(Set(tiles.map { "\($0.x),\($0.y)" }).count == tiles.count, "no piece twice")
    }

    @Test("nothing to cut, nothing returned")
    func empty() {
        #expect(MathTiling.tiles(width: 0, height: 10, maxWidth: 400, maxHeight: 800).isEmpty)
        #expect(MathTiling.tiles(width: 10, height: 10, maxWidth: 0, maxHeight: 800).isEmpty)
    }

    /// A picture of one flat color.
    private func solid(_ gray: UInt8, width: Int, height: Int) -> CGImage {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: CGFloat(gray) / 255, green: CGFloat(gray) / 255, blue: CGFloat(gray) / 255, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    /// The red channel of the pixel at (`x`, `y`), counting from the top left.
    private func gray(_ image: CGImage, _ x: Int, _ y: Int) -> UInt8 {
        let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        return bytes[y * context.bytesPerRow + x * 4]
    }

    @Test("pieces are put back where they were cut from")
    func stitching() throws {
        let tiles = MathTiling.tiles(width: 10, height: 6, maxWidth: 4, maxHeight: 4)
        let pieces = tiles.enumerated().map { (tile: $1, image: solid(UInt8(40 * ($0 + 1)), width: $1.width, height: $1.height)) }
        let image = try #require(MathTiling.stitch(pieces, width: 10, height: 6))
        #expect(image.width == 10 && image.height == 6)
        for (index, tile) in tiles.enumerated() {
            let expected = Int(40 * (index + 1))
            // Colour management moves a flat gray by a few levels; the pieces are 40 apart.
            let topLeft = Int(gray(image, tile.x, tile.y))
            let bottomRight = Int(gray(image, tile.x + tile.width - 1, tile.y + tile.height - 1))
            #expect(abs(topLeft - expected) < 20, "top-left of piece \(index): \(topLeft)")
            #expect(abs(bottomRight - expected) < 20, "bottom-right of piece \(index): \(bottomRight)")
        }
    }

    @Test("what no piece covers stays white")
    func gaps() throws {
        let piece = (tile: MathTiling.Tile(x: 2, y: 0, width: 2, height: 2), image: solid(0, width: 2, height: 2))
        let image = try #require(MathTiling.stitch([piece], width: 6, height: 2))
        #expect(gray(image, 0, 0) == 255 && gray(image, 5, 1) == 255)
        #expect(gray(image, 2, 0) == 0 && gray(image, 3, 1) == 0)
    }
}
