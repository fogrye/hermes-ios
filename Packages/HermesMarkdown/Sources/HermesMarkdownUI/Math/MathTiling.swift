import CoreGraphics

/// Cuts the box of a formula into pieces a web view can show whole, and puts the pictures of the pieces back together.
///
/// The formula is drawn in a `WKWebView` that sits in the app's window, and WebKit only paints what lies inside that
/// window: a snapshot of a formula wider than the window comes out cut off at the window's edge (an inline formula of a
/// sentence, `\sum_{k=0}^{n-1} d_k = d_0 (2^n - 1)`, lost its last `1)` at three pixels per CSS pixel). So the box is taken
/// in pieces no larger than the window, the page moved under the view for each, and the pieces joined.
nonisolated enum MathTiling {
    /// A piece: its offset inside the box and its size, in pixels.
    struct Tile: Equatable {
        var x: Int
        var y: Int
        var width: Int
        var height: Int
    }

    /// The pieces of a `width × height` box, left to right, top to bottom, none larger than `maxWidth × maxHeight`, together
    /// exactly the box.
    static func tiles(width: Int, height: Int, maxWidth: Int, maxHeight: Int) -> [Tile] {
        guard width > 0, height > 0, maxWidth > 0, maxHeight > 0 else { return [] }
        var result: [Tile] = []
        for y in stride(from: 0, to: height, by: maxHeight) {
            for x in stride(from: 0, to: width, by: maxWidth) {
                result.append(Tile(x: x, y: y, width: min(maxWidth, width - x), height: min(maxHeight, height - y)))
            }
        }
        return result
    }

    /// The pictures of `pieces` drawn at their places into one `width × height` picture on white (the page is black on white
    /// and a snapshot has no alpha). A piece is drawn at its own pixel size, so a rounding of one pixel in a snapshot's
    /// size shifts nothing after it.
    static func stitch(_ pieces: [(tile: Tile, image: CGImage)], width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .none
        for (tile, image) in pieces {
            // Core Graphics counts rows from the bottom.
            let rect = CGRect(x: tile.x, y: height - tile.y - image.height, width: image.width, height: image.height)
            context.draw(image, in: rect)
        }
        return context.makeImage()
    }
}
