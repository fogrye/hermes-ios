import ImageIO
import SwiftUI
import UIKit

/// Downsampled avatar decoding. Runs off the main actor; callers keep the result so views never decode in `body`.
enum AvatarThumbnail {
    /// The picture's centered square, as Desktop crops it (see `AvatarSquare`), at most 256 px on a side. A stored picture
    /// that is not square (an older upload, another client's) shows the same region as on Desktop, whichever way the
    /// avatar is laid out.
    @concurrent
    static func make(from data: Data) async -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let square = AvatarSquare.image(from: source, edge: 256)
        else { return nil }
        return UIImage(cgImage: square)
    }

    /// Identifies the bytes a thumbnail was decoded from (off the main actor: a picture is up to 2 MB).
    @concurrent
    static func digest(of data: Data) async -> String { AgentLookPersistence.digest(of: data) }

    /// Desktop stores a 160 × 160 px PNG of every generated face or shape as the agent's server-side picture (for notices
    /// and other devices). It is not a photo: the shape is drawn from its look instead. (Desktop's `isBackfilledFacePng`.)
    nonisolated static func isFaceRaster(_ data: Data) -> Bool {
        let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        guard data.count >= 24, data.prefix(8).elementsEqual(signature) else { return false }
        let bytes = [UInt8](data[data.startIndex + 16..<data.startIndex + 24])
        func value(_ offset: Int) -> UInt32 { bytes[offset..<offset + 4].reduce(0) { $0 << 8 | UInt32($1) } }
        return value(0) == 160 && value(4) == 160
    }
}

/// An agent's avatar: its picture when there is one, otherwise a colored shape (Desktop's circle, squircle, pill, triangle,
/// hexagon, cloud, drop or a generated face) carrying an emoji or the name's initials.
///
/// A picture is drawn alone in a rounded square, as Desktop does: nothing sits behind it, so a transparent PNG shows the
/// row's own background and never the agent's color, initials or eyes. While a picture is on its way (`hasPhoto`, no
/// `image` yet) a neutral rounded square stands in, so the real picture fades in over it instead of replacing a loud
/// colored placeholder. An agent that was never seen (`placeholder`) is a neutral shape without a glyph: no initials flash
/// before its real look arrives.
///
/// The avatar never changes by itself: it is drawn from the look it is given. When that look truly changes (a recolor, a new
/// photo, a rename) the old and the new avatar crossfade in place; nothing morphs and nothing moves.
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
    /// The agent has a picture, loaded or not.
    var hasPhoto = false
    /// The agent is not known yet: a neutral shape without initials stands in until it is.
    var placeholder = false
    /// Hermes itself, uncustomised: the Hermes mark instead of a shape and initials.
    var isHermes = false

    init(
        name: String,
        image: UIImage?,
        color: Color?,
        size: CGFloat = 44,
        shape: AvatarShape = .circle,
        emoji: String? = nil,
        seed: String = "",
        hasPhoto: Bool = false,
        placeholder: Bool = false,
        isHermes: Bool = false
    ) {
        self.name = name
        self.image = image
        self.color = color
        self.size = size
        self.shape = shape
        self.emoji = emoji
        self.seed = seed
        self.hasPhoto = hasPhoto
        self.placeholder = placeholder
        self.isHermes = isHermes
    }

    init(name: String, image: UIImage?, look: AvatarLook, size: CGFloat = 44) {
        self.init(
            name: name, image: image, color: look.color, size: size, shape: look.shape, emoji: look.emoji, seed: look.seed,
            hasPhoto: look.hasPhoto, isHermes: look.isHermes
        )
    }

    init(badge: AgentBadge, size: CGFloat) {
        self.init(
            name: badge.name, image: badge.image, color: badge.color, size: size, shape: badge.shape, emoji: badge.emoji,
            seed: badge.seed, hasPhoto: badge.hasPhoto, placeholder: badge.placeholder, isHermes: badge.isHermes
        )
    }

    private var outlineSeed: String { seed.isEmpty ? name : seed }
    private var showsPhoto: Bool { image != nil || hasPhoto }
    /// A picture fills the whole frame in a plain rounded square with a 22 % radius, as Desktop draws it
    /// (`border-radius: 22%`, `object-fit: cover`): not the inset superellipse of the flat squircle, whose smaller box and
    /// continuous corners would cut the picture's edges and corners away.
    private var outline: AnyShape {
        showsPhoto
            ? AnyShape(RoundedRectangle(cornerRadius: size * 0.22, style: .circular))
            : AnyShape(AvatarOutline(shape: shape, seed: outlineSeed))
    }

    /// What the drawn avatar is made of: when it differs, the old avatar fades out and the new one in.
    private struct Identity: Hashable {
        var name: String
        var shape: AvatarShape
        var color: Color?
        var emoji: String?
        var seed: String
        var picture: ObjectIdentifier?
        var showsPhoto: Bool
        var placeholder: Bool
        var isHermes: Bool
    }

    private var identity: Identity {
        Identity(
            name: name, shape: shape, color: color, emoji: emoji, seed: seed, picture: image.map(ObjectIdentifier.init),
            showsPhoto: showsPhoto, placeholder: placeholder, isHermes: isHermes
        )
    }

    var body: some View {
        ZStack { drawing.id(identity).transition(.opacity) }
            .frame(width: size, height: size)
            .animation(.easeOut(duration: 0.2), value: identity)
            .accessibilityHidden(true)
    }

    private var drawing: some View { flatDrawing }

    private var flatDrawing: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else if hasPhoto {
                Color.primary.opacity(0.06)
            } else if placeholder {
                Color(.systemGray5)
            } else {
                (color ?? Color.avatarColor(for: outlineSeed))
                glyph
            }
        }
        .frame(width: size, height: size)
        .clipShape(outline)
        .overlay { if !showsPhoto { outline.stroke(.primary.opacity(0.08), lineWidth: 0.5) } }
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

    /// The two eyes of a generated face: Desktop's blobatar draws two tall, slightly tilted slits close together and no
    /// mouth. They are dark on a light body and light on a dark one.
    private var eyes: some View {
        HStack(spacing: size * 0.1) {
            Capsule().fill(eyeColor).frame(width: size * 0.085, height: size * 0.24).rotationEffect(.degrees(-3))
            Capsule().fill(eyeColor).frame(width: size * 0.085, height: size * 0.24).rotationEffect(.degrees(3))
        }
        .offset(y: size * eyeLift)
    }

    private var eyeColor: Color {
        let body = UIColor(color ?? Color.avatarColor(for: outlineSeed))
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
        body.getRed(&red, green: &green, blue: &blue, alpha: nil)
        let luminance = 0.299 * red + 0.587 * green + 0.114 * blue
        return luminance < 0.4 ? Color(white: 0.96, opacity: 0.95) : Color(white: 0.08, opacity: 0.88)
    }

    /// Bodies that carry their weight low (triangle, drop, cloud) get their eyes lower, as the flat shapes' glyphs.
    private var eyeLift: CGFloat {
        guard case let .face(faceSeed, kind) = shape else { return 0 }
        switch kind ?? AvatarOutline.faceKind(for: faceSeed.isEmpty ? outlineSeed : faceSeed) {
        case .triangle: return 0.1
        case .droplet: return 0.08
        case .cloud: return 0.04
        case .nub: return 0.03
        default: return 0
        }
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
