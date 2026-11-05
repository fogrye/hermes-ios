import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Image fixtures generated in code (CoreGraphics + ImageIO only).
enum TestImages {
    /// Left half red, right half blue, so orientation mistakes are detectable.
    static func twoTone(width: Int, height: Int, opaque: Bool = true) -> CGImage {
        let info = opaque ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info
        )!
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: opaque ? 1 : 0.5))
        context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        return context.makeImage()!
    }

    /// Incompressible RGBA noise (valid premultiplied pixels), so the encoded PNG is large.
    /// With `transparentLeftHalf` the left half is fully transparent.
    static func noise(side: Int, transparentLeftHalf: Bool = false) -> CGImage {
        var generator = SystemRandomNumberGenerator()
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        for index in stride(from: 0, to: pixels.count, by: 4) {
            if transparentLeftHalf, (index / 4) % side < side / 2 { continue }
            let alpha = UInt8.random(in: 128...255, using: &generator)
            pixels[index] = UInt8.random(in: 0...alpha, using: &generator)
            pixels[index + 1] = UInt8.random(in: 0...alpha, using: &generator)
            pixels[index + 2] = UInt8.random(in: 0...alpha, using: &generator)
            pixels[index + 3] = alpha
        }
        let context = pixels.withUnsafeMutableBytes { buffer in
            CGContext(
                data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!.makeImage()!
        }
        return context
    }

    static func encode(_ image: CGImage, as type: UTType, orientation: Int? = nil) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else { return nil }
        var properties: [CFString: Any] = [:]
        if let orientation { properties[kCGImagePropertyOrientation] = orientation }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    /// Pixel size and type of encoded image data as ImageIO reports them (orientation NOT applied to the size).
    static func inspect(_ data: Data) -> (width: Int, height: Int, type: String?, hasAlpha: Bool, orientation: Int?)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (width, height, CGImageSourceGetType(source) as String?, props[kCGImagePropertyHasAlpha] as? Bool ?? false,
                props[kCGImagePropertyOrientation] as? Int)
    }

    /// RGB of the pixel at `point` (top-left origin) after decoding.
    static func pixel(_ data: Data, x: Int, y: Int) -> (r: Int, g: Int, b: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let context = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let base = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let offset = y * context.bytesPerRow + x * 4
        return (Int(base[offset]), Int(base[offset + 1]), Int(base[offset + 2]))
    }
}
