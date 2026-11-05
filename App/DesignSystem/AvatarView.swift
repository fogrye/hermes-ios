import ImageIO
import SwiftUI
import UIKit

/// Downsampled avatar decoding. Runs off the main actor; callers keep the result so views never decode in `body`.
enum AvatarThumbnail {
    @concurrent
    static func make(from data: Data) async -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 256,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        return UIImage(cgImage: thumbnail)
    }
}

/// Round avatar: the bot's picture when there is one, otherwise a colored circle with the name's initial.
struct AvatarView: View {
    var name: String
    var image: UIImage?
    var color: Color?
    var size: CGFloat = 44

    var body: some View {
        // The colored initial is always there; the picture fades in over it once it has decoded (same circle, no jump).
        ZStack {
            (color ?? Color.avatarColor(for: name))
            Text(initial)
                .font(.system(size: size * 0.44, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(.primary.opacity(0.08), lineWidth: 0.5))
        .animation(.easeOut(duration: 0.2), value: image != nil)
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
