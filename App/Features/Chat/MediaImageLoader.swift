import HermesChat
import HermesCore
import HermesMedia
import ImageIO
import UIKit

/// Loads and caches attachment images for the transcript: the local preview first, otherwise `GET /api/media`.
/// Decoded images live in a cost-limited `NSCache`, so opening a few full-size photos never grows without bound.
@MainActor
final class MediaImageLoader {
    /// Decoded bytes the cache may hold before it starts evicting (about two full-screen photos plus thumbnails).
    nonisolated static let cacheByteLimit = 48 * 1024 * 1024

    let dashboard: any DashboardServicing
    /// The agent the chat runs under: the scope of the host files its replies show.
    let profile: String?
    /// What a reply's `MEDIA:` tags and `::preview` directives are drawn with; one instance, so the environment value never
    /// changes identity.
    private(set) lazy var mediaProvider = ChatMediaProvider(dashboard: dashboard, profile: profile, images: self)
    /// The picture whose viewer is being prepared after a tap: its thumbnail shows a spinner meanwhile.
    let opening = FileOpeningState()
    private let cache = NSCache<NSString, Picture>()
    private var inflight: [String: Task<Picture, any Error>] = [:]
    /// Aspect of every attachment seen so far (the decoded size, which keeps the original's proportions).
    private var sizes: [String: CGSize] = [:]
    /// The box each thumbnail was first laid out in (see `box(for:maxSide:)`).
    private var boxes: [String: CGSize] = [:]

    init(dashboard: any DashboardServicing, profile: String? = nil) {
        self.dashboard = dashboard
        self.profile = profile
        cache.totalCostLimit = Self.cacheByteLimit
    }

    /// A downsampled image fit for `maxPixel` on its long edge; `nil` when the bytes cannot be loaded or decoded.
    func image(for attachment: MessageAttachment, maxPixel: CGFloat) async -> UIImage? {
        try? await loadImage(for: attachment, maxPixel: maxPixel)
    }

    /// `image(for:maxPixel:)` with the reason it failed: the dashboard's error, or `PictureLoadError.undecodable`.
    func loadImage(for attachment: MessageAttachment, maxPixel: CGFloat) async throws -> UIImage {
        try await loadPicture(for: attachment, maxPixel: maxPixel).image
    }

    /// The picture: its still, and the animation when it has one. The same reasons as `loadImage` when it cannot be had.
    func loadPicture(for attachment: MessageAttachment, maxPixel: CGFloat) async throws -> Picture {
        let key = Self.key(for: attachment, maxPixel: maxPixel)
        if let cached = cache.object(forKey: key as NSString) { return cached }
        if let task = inflight[key] { return try await task.value }
        let dashboard = dashboard
        let task = Task { () throws -> Picture in
            let data: Data
            if let preview = attachment.localPreview {
                data = preview
            } else {
                data = try await dashboard.media(path: attachment.path)
            }
            guard let picture = await Self.decode(data, maxPixel: maxPixel) else { throw PictureLoadError.undecodable }
            return picture
        }
        inflight[key] = task
        defer { inflight[key] = nil }
        let picture = try await task.value
        cache.setObject(picture, forKey: key as NSString, cost: picture.cost)
        sizes[attachment.path] = picture.image.size
        return picture
    }

    /// The cached picture, if any (lets rows render without a placeholder flash when scrolled back).
    func cachedPicture(for attachment: MessageAttachment, maxPixel: CGFloat) -> Picture? {
        cache.object(forKey: Self.key(for: attachment, maxPixel: maxPixel) as NSString)
    }

    /// The still of the cached picture.
    func cachedImage(for attachment: MessageAttachment, maxPixel: CGFloat) -> UIImage? {
        cachedPicture(for: attachment, maxPixel: maxPixel)?.image
    }

    /// The picture's own bytes (not downsampled): what Copy, Save to Photos and Share hand on.
    func originalData(for attachment: MessageAttachment) async -> Data? {
        if let preview = attachment.localPreview { return preview }
        return try? await dashboard.media(path: attachment.path)
    }

    /// Width and height of the picture when it is known before it loads: from the local bytes of an image sent from
    /// this device (header only, no decoding), or from an earlier decode of the same attachment. Lets a row reserve
    /// the exact box for the thumbnail.
    func knownSize(of attachment: MessageAttachment) -> CGSize? {
        if let size = sizes[attachment.path] { return size }
        guard let data = attachment.localPreview, let size = Self.pixelSize(ofImageData: data) else { return nil }
        sizes[attachment.path] = size
        return size
    }

    /// The box of an attachment's thumbnail: the picture's proportions when they were known the first time the row was laid
    /// out (the bytes of a picture sent from this device, an earlier decode), else a square of `maxSide`; the same box from
    /// then on, so a row never moves when its picture arrives or when its cell is made again. The picture fills it.
    func box(for attachment: MessageAttachment, maxSide: CGFloat) -> CGSize {
        let key = "\(attachment.path)|\(Int(maxSide))"
        if let box = boxes[key] { return box }
        let box = knownSize(of: attachment).map { AttachmentThumbnail.boxSize(aspect: $0, maxSide: maxSide) }
            ?? CGSize(width: maxSide, height: maxSide)
        boxes[key] = box
        return box
    }

    nonisolated static func pixelSize(ofImageData data: Data) -> CGSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
              let height = properties[kCGImagePropertyPixelHeight] as? CGFloat,
              width > 0, height > 0
        else { return nil }
        return CGSize(width: width, height: height)
    }

    nonisolated private static func key(for attachment: MessageAttachment, maxPixel: CGFloat) -> String {
        "\(attachment.path)|\(Int(maxPixel))"
    }

    /// Decoded size in bytes (RGBA).
    nonisolated static func cost(of image: UIImage) -> Int {
        Int(image.size.width * image.scale * image.size.height * image.scale) * 4
    }

    /// The longest edge an animation's frames are decoded at: an animation is shown at about the screen's size, a still may
    /// go up to the 4096 the artifact page asks for.
    nonisolated static let animationMaxPixel: CGFloat = 1600

    /// The picture in `data` at `maxPixel` on its long edge (never scaled up): a still, or an animation as its first frame
    /// plus what it takes to play it (`limits`: past them an animation is a still with a way to ask for it).
    @concurrent static func decode(_ data: Data, maxPixel: CGFloat, limits: AnimationLimits = .automatic) async -> Picture? {
        let plan = AnimationReader.plan(for: data, limits: limits)
        if let info = plan.info {
            let pixel = Int(min(maxPixel, animationMaxPixel))
            if let first = AnimationFrames(data: data, maxPixel: pixel)?.frame(at: 0) {
                let source = AnimatedSource(data: data, info: info, maxPixel: pixel)
                let still = UIImage(cgImage: first)
                if case let .still(_, reason) = plan { return Picture(image: still, motion: .deferred(source, reason)) }
                return Picture(image: still, motion: .animated(source))
            }
        }
        guard let image = UIImage(data: data) else { return nil }
        let longEdge = max(image.size.width, image.size.height) * image.scale
        guard longEdge > maxPixel else { return Picture(image: await image.byPreparingForDisplay() ?? image) }
        let ratio = maxPixel / longEdge
        let target = CGSize(width: image.size.width * image.scale * ratio, height: image.size.height * image.scale * ratio)
        return Picture(image: await image.byPreparingThumbnail(ofSize: target) ?? image)
    }
}
