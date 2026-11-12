import HermesMedia
import UIKit

/// The bytes of an animated picture and what was read from them: all a view needs to play it. The bytes are the file's own
/// (shared with whoever loaded them, not copied); frames are decoded from them one at a time while the picture plays.
nonisolated struct AnimatedSource: Sendable {
    let data: Data
    let info: AnimationInfo
    /// The long edge, in pixels, every frame is decoded at (the size the still was decoded at).
    let maxPixel: Int
}

/// A decoded picture: the still every place can draw (the picture itself, or an animation's first frame) and, when it is
/// animated, what it takes to play it. Immutable; one instance is shared by every view of the same picture and held by the
/// image cache.
nonisolated final class Picture: Equatable, Sendable {
    nonisolated enum Motion: Sendable {
        case still
        /// Plays when it is shown (unless Reduce Motion is on).
        case animated(AnimatedSource)
        /// Animated, but over the limits of an animation nobody asked for: drawn as its first frame; Play decodes it with the
        /// limits of an animation somebody asked for.
        case deferred(AnimatedSource, AnimationStillReason)
    }

    let image: UIImage
    let motion: Motion

    init(image: UIImage, motion: Motion = .still) {
        self.image = image
        self.motion = motion
    }

    /// The animation, when it plays by itself.
    var animation: AnimatedSource? {
        if case let .animated(source) = motion { source } else { nil }
    }

    /// The animation, when it is waiting to be asked for.
    var deferredAnimation: AnimatedSource? {
        if case let .deferred(source, _) = motion { source } else { nil }
    }

    var isAnimated: Bool {
        if case .still = motion { false } else { true }
    }

    /// The short label of an animated picture ("GIF"), `nil` for a still one.
    var badge: String? {
        switch motion {
        case .still: nil
        case let .animated(source), let .deferred(source, _): source.info.format.badge
        }
    }

    /// What the image cache charges for it: the decoded still, and the bytes an animation keeps to play from.
    var cost: Int {
        let still = Int(image.size.width * image.scale * image.size.height * image.scale) * 4
        switch motion {
        case .still: return still
        case let .animated(source), let .deferred(source, _): return still + source.data.count
        }
    }

    nonisolated static func == (lhs: Picture, rhs: Picture) -> Bool { lhs === rhs }
}
