import ImageIO
import SwiftUI
import UIKit

/// Decodes avatar bytes once, at thumbnail size, and shares the result across rows and re-renders.
enum AvatarImageCache {
    private static let cache: NSCache<NSData, UIImage> = {
        let cache = NSCache<NSData, UIImage>()
        cache.countLimit = 64
        return cache
    }()

    static func image(for data: Data) -> UIImage? {
        let key = data as NSData
        if let cached = cache.object(forKey: key) { return cached }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 256,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        let image = UIImage(cgImage: thumbnail)
        cache.setObject(image, forKey: key)
        return image
    }
}

/// Round avatar: the bot's picture when there is one, otherwise a colored circle with the name's initial.
struct AvatarView: View {
    var name: String
    var image: Data?
    var color: Color?
    var size: CGFloat = 44

    var body: some View {
        Group {
            if let image, let uiImage = AvatarImageCache.image(for: image) {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    (color ?? Color.avatarColor(for: name))
                    Text(initial)
                        .font(.system(size: size * 0.44, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(.primary.opacity(0.08), lineWidth: 0.5))
        .accessibilityHidden(true)
    }

    private var initial: String {
        name.trimmingCharacters(in: .whitespaces).first.map { String($0).uppercased() } ?? "?"
    }
}

#Preview {
    HStack {
        AvatarView(name: "Hermes", image: nil, color: nil)
        AvatarView(name: "researcher", image: nil, color: .teal, size: 56)
    }
    .padding()
}
