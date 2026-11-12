import HermesMedia
import SwiftUI
import UIKit

/// Draws a `Picture`: its still, and when the picture is an animation, its frames in turn. The one view every animated picture
/// of the app is drawn with (a thumbnail in the transcript, a chip in the composer, the artifact page).
///
/// Each frame is handed to the layer as a decoded image; nothing else happens per frame (no layout, no SwiftUI). The
/// animation runs only while it can be seen: it stops (and gives its decoded frames back) when the view leaves its window, is
/// paused while the view is scrolled out of the window or the app is in the background, and does not run at all with Reduce
/// Motion on (the still stays) unless the person asked for it (`forcesPlayback`). The decoding is `AnimationPlayback`'s: off the
/// main thread, a few frames ahead.
final class AnimatedImageView: UIView {
    enum Fit {
        /// The picture fills the view and is cropped to it (thumbnails).
        case fill
        /// The whole picture is inside the view (the artifact page).
        case fit
    }

    private(set) var picture: Picture?
    private(set) var isPlaying = false
    /// What the decoded frames of the animation may take, in bytes.
    private let frameCacheBytes: Int
    private let scheduling: AnimationScheduling

    /// Whether Reduce Motion is on (the system's setting; a test stands in for it).
    var reducesMotion: () -> Bool = { UIAccessibility.isReduceMotionEnabled } {
        didSet { refresh() }
    }
    private(set) var playback: AnimationPlayback?
    private var poll: DispatchWorkItem?
    private var observers: [any NSObjectProtocol] = []

    /// False: the still only.
    var allowsPlayback = true {
        didSet { if allowsPlayback != oldValue { refresh() } }
    }

    /// Play even with Reduce Motion on: the person pressed Play.
    var forcesPlayback = false {
        didSet { if forcesPlayback != oldValue { refresh() } }
    }

    init(fit: Fit, frameCacheBytes: Int, scheduling: AnimationScheduling = .live) {
        self.frameCacheBytes = frameCacheBytes
        self.scheduling = scheduling
        super.init(frame: .zero)
        layer.contentsGravity = fit == .fill ? .resizeAspectFill : .resizeAspect
        layer.masksToBounds = true
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { nil }

    /// Shows `picture`: its still at once, its animation as soon as the view can be seen.
    func show(_ picture: Picture) {
        guard picture !== self.picture else { return }
        playback?.stop()
        playback = nil
        self.picture = picture
        layer.contents = picture.image.cgImage
        if let source = picture.animation { playback = makePlayback(source, firstFrame: picture.image.cgImage) }
        refresh()
    }

    /// Stops for good: no timer, no decoding, no frames held (the view may go on being shown as its still).
    func tearDown() {
        playback?.stop()
        isPlaying = false
        poll?.cancel()
        poll = nil
        removeObservers()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { removeObservers() } else { addObservers() }
        refresh()
    }

    private func makePlayback(_ source: AnimatedSource, firstFrame: CGImage?) -> AnimationPlayback? {
        guard let frames = AnimationFrames(data: source.data, maxPixel: source.maxPixel) else { return nil }
        let size = AnimationFrames.frameSize(of: source.info, maxPixel: source.maxPixel)
        return AnimationPlayback(
            timeline: AnimationTimeline(source.info), frames: frames, firstFrame: firstFrame,
            frameBytes: Int(size.width * size.height) * 4, cacheBudget: frameCacheBytes, scheduling: scheduling
        ) { [weak self] image, _ in self?.display(image) }
    }

    private func display(_ image: CGImage) {
        layer.contents = image
        // Scrolled out of the window between two frames: stop drawing for nobody.
        if !isOnScreen { refresh() }
    }

    /// Starts, pauses or stops the playback to match what can be seen now.
    private func refresh() {
        guard let playback else {
            isPlaying = false
            return
        }
        guard window != nil else {
            playback.stop()
            isPlaying = false
            cancelPoll()
            return
        }
        guard allowsPlayback, forcesPlayback || !reducesMotion() else {
            playback.stop()
            isPlaying = false
            cancelPoll()
            return
        }
        guard UIApplication.shared.applicationState != .background else {
            playback.pause()
            isPlaying = false
            cancelPoll()
            return
        }
        if isOnScreen {
            cancelPoll()
            playback.start()
            isPlaying = playback.isPlaying
        } else {
            playback.pause()
            isPlaying = false
            armPoll()
        }
    }

    private var isOnScreen: Bool {
        guard let window, !isHidden, alpha > 0.01 else { return false }
        return convert(bounds, to: window).intersects(window.bounds)
    }

    /// While paused out of view the view asks again twice a second whether it is back (a scroll view tells it nothing).
    private func armPoll() {
        guard poll == nil else { return }
        let item = DispatchWorkItem { [weak self] in
            self?.poll = nil
            self?.refresh()
        }
        poll = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: item)
    }

    private func cancelPoll() {
        poll?.cancel()
        poll = nil
    }

    private func addObservers() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            UIAccessibility.reduceMotionStatusDidChangeNotification, UIApplication.didEnterBackgroundNotification,
            UIApplication.willEnterForegroundNotification,
        ]
        observers = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
    }

    private func removeObservers() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
    }
}

/// An `AnimatedImageView` in SwiftUI. The view stops its animation when SwiftUI lets go of it.
struct AnimatedPictureView: UIViewRepresentable {
    let picture: Picture
    var fit: AnimatedImageView.Fit = .fill
    var frameCacheBytes = Self.thumbnailCacheBytes
    var forcesPlayback = false

    /// Decoded frames a thumbnail keeps: a few of them at the size of a bubble.
    static let thumbnailCacheBytes = 6 * 1_024 * 1_024
    /// Decoded frames the artifact page keeps: a few of them at the size of the screen.
    static let pageCacheBytes = 24 * 1_024 * 1_024

    func makeUIView(context: Context) -> AnimatedImageView {
        let view = AnimatedImageView(fit: fit, frameCacheBytes: frameCacheBytes)
        view.forcesPlayback = forcesPlayback
        view.show(picture)
        return view
    }

    func updateUIView(_ view: AnimatedImageView, context: Context) {
        view.forcesPlayback = forcesPlayback
        view.show(picture)
    }

    static func dismantleUIView(_ view: AnimatedImageView, coordinator: ()) {
        view.tearDown()
    }
}

/// A picture of a fixed box: its still, or its animation. A picture that is held still although it moves (Reduce Motion, or one
/// too big to play unasked) carries its kind in a badge, so it does not pass for a plain picture.
struct PictureView: View {
    let picture: Picture
    var fit: AnimatedImageView.Fit = .fill
    var frameCacheBytes = AnimatedPictureView.thumbnailCacheBytes
    /// The box the picture is drawn in, when it may be of another shape than the picture (a host picture whose size was not
    /// known when the box was laid out): an animation is then shown whole, with bars, instead of cropped mid-motion.
    var box: CGSize?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var effectiveFit: AnimatedImageView.Fit {
        guard picture.isAnimated, let box, box.height > 0, picture.image.size.height > 0 else { return fit }
        let shape = (box.width / box.height) / (picture.image.size.width / picture.image.size.height)
        return abs(shape - 1) > 0.05 ? .fit : fit
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if picture.animation != nil {
                AnimatedPictureView(picture: picture, fit: effectiveFit, frameCacheBytes: frameCacheBytes)
            } else {
                switch effectiveFit {
                case .fill: Image(uiImage: picture.image).resizable().scaledToFill()
                case .fit: Image(uiImage: picture.image).resizable().scaledToFit()
                }
            }
            if let badge = picture.badge, reduceMotion || picture.deferredAnimation != nil {
                AnimationBadge(text: badge, showsPlay: picture.deferredAnimation != nil)
            }
        }
    }
}

/// "GIF" on a picture that does not move.
struct AnimationBadge: View {
    let text: String
    var showsPlay = false

    var body: some View {
        HStack(spacing: 3) {
            if showsPlay { Image(systemName: "play.fill") }
            Text(text)
        }
        .font(.system(size: 10, weight: .bold))
        .foregroundStyle(.white)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(.black.opacity(0.6), in: Capsule())
        .padding(6)
        .accessibilityHidden(true)
    }
}
