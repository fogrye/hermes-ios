import CoreGraphics
import Foundation
import ImageIO

// Animated pictures (GIF, animated WebP, APNG, HEICS) through ImageIO only. Nothing here touches UIKit, so all of it runs and
// is tested on macOS:
//   - `AnimationReader` reads what a file is from its headers (frame count, canvas, delays, loops) without decoding a frame;
//   - `AnimationLimits` / `AnimationPlan` decide, from those facts alone, whether a file is played or stays a still;
//   - `AnimationFrames` decodes one frame at a time, already scaled to the size it is shown at;
//   - `AnimationTimeline` says which frame is up at a time;
//   - `AnimationPlayback` plays a timeline with a bounded window of decoded frames (never the whole animation unless that
//     fits the budget), decoding off the main thread, and stops when told to.

// MARK: - What a file is

/// The facts of an animated picture, read from its headers.
public struct AnimationInfo: Equatable, Sendable {
    public enum Format: String, Sendable, CaseIterable {
        case gif, webp, apng, heics

        /// The short label of a still frame of this kind ("GIF").
        public var badge: String {
            switch self {
            case .gif: "GIF"
            case .webp: "WebP"
            case .apng: "APNG"
            case .heics: "HEICS"
            }
        }

        init?(typeIdentifier: String) {
            switch typeIdentifier {
            case "com.compuserve.gif": self = .gif
            case "org.webmproject.webp": self = .webp
            // A PNG with more than one frame is an APNG; the reader only asks for a format once it counted the frames.
            case "public.png": self = .apng
            case "public.heics": self = .heics
            default: return nil
            }
        }

        fileprivate var keys: (dictionary: CFString, delay: CFString, unclamped: CFString, loopCount: CFString) {
            switch self {
            case .gif:
                (
                    kCGImagePropertyGIFDictionary, kCGImagePropertyGIFDelayTime,
                    kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFLoopCount
                )
            case .webp:
                (
                    kCGImagePropertyWebPDictionary, kCGImagePropertyWebPDelayTime,
                    kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPLoopCount
                )
            case .apng:
                (
                    kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGDelayTime,
                    kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGLoopCount
                )
            case .heics:
                (
                    kCGImagePropertyHEICSDictionary, kCGImagePropertyHEICSDelayTime,
                    kCGImagePropertyHEICSUnclampedDelayTime, kCGImagePropertyHEICSLoopCount
                )
            }
        }
    }

    public var format: Format
    /// The canvas: every frame is this size.
    public var pixelSize: CGSize
    /// How long each frame stays up, in seconds, already clamped (`AnimationReader.clampedDelay`).
    public var delays: [TimeInterval]
    /// How many times the animation plays; 0 is forever (also what a missing or absurd count means).
    public var loopCount: Int

    public init(format: Format, pixelSize: CGSize, delays: [TimeInterval], loopCount: Int = 0) {
        self.format = format
        self.pixelSize = pixelSize
        self.delays = delays
        self.loopCount = loopCount
    }

    public var frameCount: Int { delays.count }
    /// Seconds of one pass through all frames.
    public var duration: TimeInterval { delays.reduce(0, +) }
}

/// What may be played. A file over a limit stays a still (its first frame); `requested` is what a person who asked to play
/// it gets.
public struct AnimationLimits: Equatable, Sendable {
    public var maxFrames: Int
    /// The canvas, in pixels (width × height): ImageIO composites each frame at this size before it is scaled down.
    public var maxFramePixels: Int

    public init(maxFrames: Int, maxFramePixels: Int) {
        self.maxFrames = maxFrames
        self.maxFramePixels = maxFramePixels
    }

    /// Played without being asked: thumbnails and the viewer's first look.
    public static let automatic = Self(maxFrames: 400, maxFramePixels: 12_000_000)
    /// Played because a person tapped Play on a still that was over the automatic limits.
    public static let requested = Self(maxFrames: 2_000, maxFramePixels: 40_000_000)
}

public enum AnimationStillReason: Equatable, Sendable {
    case tooManyFrames
    case tooLarge
}

/// What to do with the bytes of a picture.
public enum AnimationPlan: Equatable, Sendable {
    case notAnimated
    case animated(AnimationInfo)
    /// Animated, but over the limits: the first frame, with a way to ask for the animation.
    case still(AnimationInfo, AnimationStillReason)

    public var info: AnimationInfo? {
        switch self {
        case .notAnimated: nil
        case let .animated(info), let .still(info, _): info
        }
    }
}

public enum AnimationReader {
    /// Browsers (and ImageIO's own clamped delay) treat a frame delay of 10 ms or less as "not specified" and show the frame
    /// for this long instead: 0 and 0.01 become 0.1 s, 0.02 stays 0.02 s.
    public static let defaultDelay: TimeInterval = 0.1
    public static let minimumDelay: TimeInterval = 0.011
    /// A loop count of 1 is what ImageIO reports for a GIF with no loop extension (browsers play those once), and some files
    /// say 65 536: a picture in a chat that stopped after one pass would look broken, so only a count from 2 up to this is kept
    /// and every other animation loops forever.
    static let foreverLoopCount = 1_000

    static func normalizedLoopCount(_ raw: Int?) -> Int {
        guard let raw, raw >= 2, raw < foreverLoopCount else { return 0 }
        return raw
    }

    public static func clampedDelay(_ raw: TimeInterval?) -> TimeInterval {
        guard let raw, raw >= minimumDelay else { return defaultDelay }
        return raw
    }

    /// The animation `data` holds, `nil` for a still picture or anything ImageIO cannot read. Headers only.
    public static func info(of data: Data) -> AnimationInfo? {
        guard let source = makeSource(data) else { return nil }
        return info(of: source)
    }

    public static func plan(for data: Data, limits: AnimationLimits = .automatic) -> AnimationPlan {
        guard let info = info(of: data) else { return .notAnimated }
        return plan(for: info, limits: limits)
    }

    public static func plan(for info: AnimationInfo, limits: AnimationLimits) -> AnimationPlan {
        if info.frameCount > limits.maxFrames { return .still(info, .tooManyFrames) }
        if Int(info.pixelSize.width) * Int(info.pixelSize.height) > limits.maxFramePixels { return .still(info, .tooLarge) }
        return .animated(info)
    }

    static func makeSource(_ data: Data) -> CGImageSource? {
        // Decoded frames are kept by us (a few of them), not by ImageIO behind our back.
        CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
    }

    static func info(of source: CGImageSource) -> AnimationInfo? {
        guard let identifier = CGImageSourceGetType(source) as String?,
              let format = AnimationInfo.Format(typeIdentifier: identifier)
        else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 1,
              let first = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (first[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (first[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0
        else { return nil }
        let keys = format.keys
        var delays: [TimeInterval] = []
        delays.reserveCapacity(count)
        for index in 0..<count {
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            let frame = properties?[keys.dictionary] as? [CFString: Any]
            let raw = (frame?[keys.unclamped] as? NSNumber)?.doubleValue ?? (frame?[keys.delay] as? NSNumber)?.doubleValue
            delays.append(clampedDelay(raw))
        }
        let container = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
        let loops = ((container?[keys.dictionary] as? [CFString: Any])?[keys.loopCount] as? NSNumber)?.intValue ?? 0
        return AnimationInfo(
            format: format, pixelSize: CGSize(width: width, height: height), delays: delays,
            loopCount: normalizedLoopCount(loops)
        )
    }
}

// MARK: - Frames

/// Anything that can produce frame `index`. Called off the main thread, one call at a time.
public protocol AnimationFrameProviding: Sendable {
    func frame(at index: Int) -> CGImage?
}

/// The frames of one file, decoded one at a time at the size they are shown at (`maxPixel` on the long edge, never scaled up).
/// ImageIO composites every frame onto the canvas, so a frame is the whole picture whatever the file's disposal rules.
/// Not thread-safe by itself: a playback calls it from one queue.
public final class AnimationFrames: AnimationFrameProviding, @unchecked Sendable { // one queue at a time, by contract (above)
    private let source: CGImageSource
    public let maxPixel: Int

    public init?(data: Data, maxPixel: Int) {
        guard maxPixel > 0, let source = AnimationReader.makeSource(data),
              CGImageSourceGetStatus(source) == .statusComplete, CGImageSourceGetCount(source) > 0
        else { return nil }
        self.source = source
        self.maxPixel = maxPixel
    }

    public func frame(at index: Int) -> CGImage? {
        guard index >= 0, index < CGImageSourceGetCount(source) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, index, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            // Decoded here, on this queue: the main thread never pays for it when the layer first draws the frame.
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ] as CFDictionary)
    }

    /// The pixel size of a frame of `info` at `maxPixel` (what `frame(at:)` returns; never larger than the canvas).
    public static func frameSize(of info: AnimationInfo, maxPixel: Int) -> CGSize {
        let longEdge = max(info.pixelSize.width, info.pixelSize.height)
        guard longEdge > 0 else { return .zero }
        let scale = min(1, CGFloat(maxPixel) / longEdge)
        return CGSize(width: max(1, (info.pixelSize.width * scale).rounded()), height: max(1, (info.pixelSize.height * scale).rounded()))
    }
}

// MARK: - Time

/// Which frame is up `elapsed` seconds after the animation began.
public struct AnimationTimeline: Equatable, Sendable {
    public struct Position: Equatable, Sendable {
        public var frame: Int
        /// When (in the same elapsed seconds) the next frame comes; `nil` once the last loop has ended and the last frame
        /// stays.
        public var changesAt: TimeInterval?
    }

    public let delays: [TimeInterval]
    public let loopCount: Int
    /// The time at which each frame ends, from the start of a pass.
    private let ends: [TimeInterval]

    public init(delays: [TimeInterval], loopCount: Int) {
        self.delays = delays
        self.loopCount = loopCount
        var total: TimeInterval = 0
        ends = delays.map { delay in
            total += delay
            return total
        }
    }

    public init(_ info: AnimationInfo) {
        self.init(delays: info.delays, loopCount: info.loopCount)
    }

    public var passDuration: TimeInterval { ends.last ?? 0 }

    public func position(at elapsed: TimeInterval) -> Position {
        guard let total = ends.last, total > 0 else { return Position(frame: 0, changesAt: nil) }
        let elapsed = max(0, elapsed)
        if loopCount > 0, elapsed >= total * Double(loopCount) {
            return Position(frame: ends.count - 1, changesAt: nil)
        }
        let pass = (elapsed / total).rounded(.down)
        let inPass = elapsed - pass * total
        // The first frame that has not ended yet.
        var low = 0
        var high = ends.count - 1
        while low < high {
            let middle = (low + high) / 2
            if ends[middle] > inPass { high = middle } else { low = middle + 1 }
        }
        return Position(frame: low, changesAt: pass * total + ends[low])
    }
}

// MARK: - Playing

/// How a playback gets time, work off the main thread and its results back. The live one uses the main queue and a global
/// queue; tests drive their own.
public struct AnimationScheduling: Sendable {
    /// Seconds on a monotonic clock.
    public var now: @Sendable () -> TimeInterval
    /// Runs `work` on the main thread after `delay`; the returned closure cancels it.
    public var after: @MainActor @Sendable (TimeInterval, @escaping @MainActor @Sendable () -> Void) -> @MainActor @Sendable () -> Void
    /// Runs `work` off the main thread and hands its result to `done` on the main thread.
    public var decode: @Sendable (@escaping @Sendable () -> CGImageBox?, @escaping @MainActor @Sendable (CGImageBox?) -> Void) -> Void

    public init(
        now: @escaping @Sendable () -> TimeInterval,
        after: @escaping @MainActor @Sendable (TimeInterval, @escaping @MainActor @Sendable () -> Void) -> @MainActor @Sendable () -> Void,
        decode: @escaping @Sendable (@escaping @Sendable () -> CGImageBox?, @escaping @MainActor @Sendable (CGImageBox?) -> Void) -> Void
    ) {
        self.now = now
        self.after = after
        self.decode = decode
    }

    public static let live = Self(
        now: { ProcessInfo.processInfo.systemUptime },
        after: { delay, work in
            let item = DispatchWorkItem { MainActor.assumeIsolated { work() } }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
            return { item.cancel() }
        },
        decode: { work, done in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = work()
                DispatchQueue.main.async { MainActor.assumeIsolated { done(result) } }
            }
        }
    )
}

/// A decoded frame on its way between threads (a `CGImage` is immutable).
public struct CGImageBox: @unchecked Sendable { // a CGImage is immutable
    public let image: CGImage

    public init(_ image: CGImage) { self.image = image }
}

/// The frames a decode job may still skip: asked for and not yet overtaken by the clock.
private final class WantedFrames: @unchecked Sendable { // every access holds `lock`
    private let lock = NSLock()
    private var indices: Set<Int> = []

    func replace(with indices: Set<Int>) {
        lock.withLock { self.indices = indices }
    }

    func contains(_ index: Int) -> Bool {
        lock.withLock { indices.contains(index) }
    }
}

/// Plays one animation: shows each frame when its time comes and keeps only the frames around the current one decoded (all
/// of them when the whole animation fits `cacheBudget`, which makes later loops free). A frame that is not decoded when its
/// time comes is skipped: the clock decides, never the decoder. Starts and stops on request; stopped, it holds no timer and
/// no decode in flight that it would use, and drops every frame but the first.
@MainActor
public final class AnimationPlayback {
    public typealias FrameHandler = @MainActor (CGImage, Int) -> Void

    private let timeline: AnimationTimeline
    private let frames: any AnimationFrameProviding
    private let scheduling: AnimationScheduling
    private let onFrame: FrameHandler
    private let firstFrame: CGImage?
    /// How many frames after the current one are decoded ahead.
    public let lookahead: Int
    /// Whether the whole animation is kept decoded once it was played through.
    public let cachesAll: Bool

    private var cache: [Int: CGImage] = [:]
    private var requested: Set<Int> = []
    private let wanted = WantedFrames()
    private var shown: Int?
    private var isTicking = false
    private var origin: TimeInterval = 0
    private var pausedAt: TimeInterval = 0
    private var cancelTimer: (@MainActor @Sendable () -> Void)?
    public private(set) var isPlaying = false

    /// - Parameters:
    ///   - frameBytes: the decoded size of one frame (width × height × 4).
    ///   - cacheBudget: the most decoded frames may take, in bytes (the first frame is not counted).
    ///   - firstFrame: the first frame when it is already decoded (the still the picture is drawn with).
    public init(
        timeline: AnimationTimeline,
        frames: any AnimationFrameProviding,
        firstFrame: CGImage? = nil,
        frameBytes: Int,
        cacheBudget: Int,
        scheduling: AnimationScheduling = .live,
        onFrame: @escaping FrameHandler
    ) {
        self.timeline = timeline
        self.frames = frames
        self.firstFrame = firstFrame
        self.scheduling = scheduling
        self.onFrame = onFrame
        let count = timeline.delays.count
        let perFrame = max(1, frameBytes)
        cachesAll = count * perFrame <= cacheBudget
        lookahead = max(0, min(count - 1, min(6, max(1, cacheBudget / perFrame - 1))))
        if let firstFrame { cache[0] = firstFrame }
    }

    /// The frame on screen now (`nil` before the first one was handed over).
    public var currentFrame: Int? { shown }
    /// How many frames are held decoded.
    public var cachedFrameCount: Int { cache.count }

    /// Plays from where it was paused (from the start the first time, and after `stop()`).
    public func start() {
        guard !isPlaying, timeline.passDuration > 0, timeline.delays.count > 1 else { return }
        isPlaying = true
        origin = scheduling.now() - pausedAt
        tick()
    }

    /// Holds the current frame and gives back the timer; `start()` goes on from here.
    public func pause() {
        guard isPlaying else { return }
        pausedAt = scheduling.now() - origin
        halt()
    }

    /// Stops for good: back to the first frame (handed over again when another was showing) with only that frame kept.
    public func stop() {
        halt()
        pausedAt = 0
        cache = firstFrame.map { [0: $0] } ?? [:]
        if let shown, shown != 0, let firstFrame {
            self.shown = 0
            onFrame(firstFrame, 0)
        }
    }

    private func halt() {
        isPlaying = false
        cancelTimer?()
        cancelTimer = nil
        wanted.replace(with: [])
    }

    private func tick() {
        cancelTimer?()
        cancelTimer = nil
        guard isPlaying else { return }
        isTicking = true
        defer { isTicking = false }
        let elapsed = scheduling.now() - origin
        let position = timeline.position(at: elapsed)
        present(position.frame)
        prefetch(from: position.frame)
        // A frame that was decoded in the call above (a scheduler that decodes at once) is on time too.
        present(position.frame)
        // A frame handler may have paused or stopped the playback (the view scrolled out of sight): nothing more is armed then.
        guard isPlaying, let changesAt = position.changesAt else { return }
        // A frame still being decoded is waited for by `received`, which ticks again; otherwise the next frame's time.
        cancelTimer = scheduling.after(max(changesAt - elapsed, 0.001)) { [weak self] in self?.tick() }
    }

    private func present(_ frame: Int) {
        guard shown != frame, let image = cache[frame] else { return }
        shown = frame
        onFrame(image, frame)
    }

    private func prefetch(from frame: Int) {
        let count = timeline.delays.count
        var window: Set<Int> = []
        for step in 0...lookahead { window.insert((frame + step) % count) }
        wanted.replace(with: window)
        if !cachesAll {
            for index in cache.keys where !window.contains(index) && index != 0 { cache[index] = nil }
        }
        for index in window where cache[index] == nil && !requested.contains(index) {
            requested.insert(index)
            let (frames, wanted) = (frames, wanted)
            scheduling.decode({
                guard wanted.contains(index), let image = frames.frame(at: index) else { return nil }
                return CGImageBox(image)
            }, { [weak self] box in self?.received(box?.image, index: index) })
        }
    }

    private func received(_ image: CGImage?, index: Int) {
        requested.remove(index)
        guard isPlaying, let image else { return }
        cache[index] = image
        // The frame the clock is on and nothing showed yet: show it now rather than at the next tick (a tick in progress
        // does that itself).
        guard !isTicking else { return }
        let elapsed = scheduling.now() - origin
        if timeline.position(at: elapsed).frame == index, shown != index { tick() }
    }
}
