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

/// An agent's avatar: its picture when there is one, otherwise a colored shape (Desktop's circle, squircle, pill, triangle,
/// hexagon, cloud, drop or a generated face) carrying an emoji or the name's initials.
struct AvatarView: View {
    var name: String
    var image: UIImage?
    var color: Color?
    var size: CGFloat = 44
    var shape: AvatarShape = .circle
    /// Shown instead of the initials.
    var emoji: String?
    /// What the default color and a generated face's body derive from (the profile name); `name` when empty.
    var seed = ""

    init(
        name: String,
        image: UIImage?,
        color: Color?,
        size: CGFloat = 44,
        shape: AvatarShape = .circle,
        emoji: String? = nil,
        seed: String = ""
    ) {
        self.name = name
        self.image = image
        self.color = color
        self.size = size
        self.shape = shape
        self.emoji = emoji
        self.seed = seed
    }

    init(name: String, image: UIImage?, look: AvatarLook, size: CGFloat = 44) {
        self.init(name: name, image: image, color: look.color, size: size, shape: look.shape, emoji: look.emoji, seed: look.seed)
    }

    init(badge: AgentBadge, size: CGFloat) {
        self.init(
            name: badge.name, image: badge.image, color: badge.color, size: size, shape: badge.shape, emoji: badge.emoji, seed: badge.seed
        )
    }

    private var outlineSeed: String { seed.isEmpty ? name : seed }
    /// A picture always sits in a rounded square, as in Desktop.
    private var outline: AvatarOutline { AvatarOutline(shape: image == nil ? shape : .squircle, seed: outlineSeed) }

    var body: some View {
        // The colored shape is always there; the picture fades in over it once it has decoded (no jump).
        ZStack {
            (color ?? Color.avatarColor(for: outlineSeed))
            glyph
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity)
            }
        }
        .frame(width: size, height: size)
        .clipShape(outline)
        .overlay(outline.stroke(.primary.opacity(0.08), lineWidth: 0.5))
        .animation(.easeOut(duration: 0.2), value: image != nil)
        .accessibilityHidden(true)
    }

    @ViewBuilder private var glyph: some View {
        if let emoji, !emoji.isEmpty {
            Text(emoji)
                .font(.system(size: size * 0.5))
                .offset(y: glyphOffset)
        } else if shape.isFace {
            eyes
        } else {
            Text(initials)
                .font(.system(size: size * (initials.count > 1 ? 0.36 : 0.44), weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .offset(y: glyphOffset)
        }
    }

    /// The two eyes of a generated face.
    private var eyes: some View {
        HStack(spacing: size * 0.2) {
            Circle().fill(Color.black.opacity(0.75)).frame(width: size * 0.13, height: size * 0.17)
            Circle().fill(Color.black.opacity(0.75)).frame(width: size * 0.13, height: size * 0.17)
        }
        .offset(y: -size * 0.02)
    }

    /// Triangles and drops carry their weight low: the glyph sits on the centroid.
    private var glyphOffset: CGFloat {
        switch shape {
        case .triangle: size * 0.1
        case .drop: size * 0.08
        case .cloud: size * 0.04
        default: 0
        }
    }

    /// One letter for a single word, two for several ("Research Buddy" → "RB").
    private var initials: String {
        let words = name.split(whereSeparator: \.isWhitespace)
        guard let first = words.first?.first else { return "?" }
        if words.count > 1, let second = words[1].first { return String(first).uppercased() + String(second).uppercased() }
        return String(first).uppercased()
    }
}

#Preview {
    HStack {
        AvatarView(name: "Hermes", image: nil, color: nil)
        AvatarView(name: "researcher", image: nil, color: .teal, size: 56, shape: .hexagon)
        AvatarView(name: "Research Buddy", image: nil, color: .orange, size: 56, shape: .cloud, emoji: "🔎")
        AvatarView(name: "Face", image: nil, color: .pink, size: 56, shape: .face(seed: "x1", kind: .organic))
    }
    .padding()
}
