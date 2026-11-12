import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import HermesMedia

/// Animated pictures: what a file says about itself, what may be played, which frame is up when, and a playback that holds a
/// bounded number of frames, follows the clock and lets go of everything when it is stopped.
enum AnimatedFixtures {
    /// An animated file of `delays.count` flat-colour frames (frame `i` is a different colour).
    static func animated(
        _ type: UTType, delays: [Double], width: Int = 24, height: Int = 16, loopCount: Int? = 0
    ) -> Data {
        let output = NSMutableData()
        let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, delays.count, nil)!
        let (container, delayKey, loopKey): (CFString, CFString, CFString) = switch type {
        case .gif: (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFDelayTime, kCGImagePropertyGIFLoopCount)
        case .png: (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGDelayTime, kCGImagePropertyAPNGLoopCount)
        default: (kCGImagePropertyHEICSDictionary, kCGImagePropertyHEICSDelayTime, kCGImagePropertyHEICSLoopCount)
        }
        if let loopCount {
            CGImageDestinationSetProperties(destination, [container: [loopKey: loopCount]] as CFDictionary)
        }
        for (index, delay) in delays.enumerated() {
            let image = frame(index, width: width, height: height)
            CGImageDestinationAddImage(destination, image, [container: [delayKey: delay]] as CFDictionary)
        }
        #expect(CGImageDestinationFinalize(destination))
        return output as Data
    }

    static func frame(_ index: Int, width: Int, height: Int) -> CGImage {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: CGFloat(index % 6) / 5, green: 0.25, blue: 1 - CGFloat(index % 6) / 5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    /// Three 8 × 6 frames of 70, 120 and 70 ms, made with `img2webp` (ImageIO cannot write WebP).
    static let webp = Data(base64Encoded: """
    UklGRsYAAABXRUJQVlA4WAoAAAACAAAABwAABQAAQU5JTQYAAAD/////AABBTk1GLgAAAAAAAAAAAAcAAAUAAEYAAAJWUDhMFQAAAC8HQAEAB9C06H//AwBB+N82E\
    dH/EABBTk1GLgAAAAAAAAAAAAcAAAUAAHgAAABWUDhMFgAAAC8HQAEAB9CxTlay/wGAIPxvm4jofwhBTk1GLgAAAAAAAAAAAAcAAAUAAEYAAABWUDhMFQAAAC8HQAEAB1\
    Cy/kf/AwBB+N82EdH/EAA=
    """)!

    /// The colour of the middle pixel as 0...255 red, so a test can tell which frame it holds.
    static func red(of image: CGImage) -> Int {
        let context = CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.draw(image, in: CGRect(x: -image.width / 2, y: -image.height / 2, width: image.width, height: image.height))
        return Int(context.data!.load(as: UInt8.self))
    }
}

@Suite("AnimationReader")
struct AnimationReaderTests {
    @Test("a delay of 10 ms or less is unspecified and becomes 0.1 s; 0.02 s stays")
    func clamp() {
        #expect(AnimationReader.clampedDelay(nil) == 0.1)
        #expect(AnimationReader.clampedDelay(0) == 0.1)
        #expect(AnimationReader.clampedDelay(0.01) == 0.1)
        #expect(AnimationReader.clampedDelay(0.02) == 0.02)
        #expect(AnimationReader.clampedDelay(0.5) == 0.5)
    }

    @Test("a GIF: frame count, canvas, delays (tiny ones clamped), forever")
    func gif() throws {
        let data = AnimatedFixtures.animated(.gif, delays: [0.05, 0.2, 0.0, 0.01, 0.02])
        let info = try #require(AnimationReader.info(of: data))
        #expect(info.format == .gif)
        #expect(info.frameCount == 5)
        #expect(info.pixelSize == CGSize(width: 24, height: 16))
        #expect(info.delays == [0.05, 0.2, 0.1, 0.1, 0.02])
        #expect(info.loopCount == 0)
        #expect(abs(info.duration - 0.47) < 0.0001)
    }

    @Test("a loop count from 2 up is kept; none, 0, 1 (ImageIO's \"no loop extension\") and absurd ones mean forever")
    func loops() throws {
        #expect(try #require(AnimationReader.info(of: AnimatedFixtures.animated(.gif, delays: [0.1, 0.1], loopCount: 3))).loopCount == 3)
        #expect(try #require(AnimationReader.info(of: AnimatedFixtures.animated(.gif, delays: [0.1, 0.1], loopCount: 0))).loopCount == 0)
        #expect(try #require(AnimationReader.info(of: AnimatedFixtures.animated(.gif, delays: [0.1, 0.1], loopCount: nil))).loopCount == 0)
        #expect([nil, 0, 1, 1_000, 65_535, 65_536].map(AnimationReader.normalizedLoopCount) == [0, 0, 0, 0, 0, 0])
        #expect([2, 3, 999].map(AnimationReader.normalizedLoopCount) == [2, 3, 999])
    }

    @Test("an APNG, an animated WebP and a HEICS are read the same way")
    func otherFormats() throws {
        let apng = try #require(AnimationReader.info(of: AnimatedFixtures.animated(.png, delays: [0.075, 0.075, 0.2])))
        #expect(apng.format == .apng)
        #expect(zip(apng.delays, [0.075, 0.075, 0.2]).allSatisfy { abs($0 - $1) < 0.0001 })

        let webp = try #require(AnimationReader.info(of: AnimatedFixtures.webp))
        #expect(webp.format == .webp)
        #expect(webp.frameCount == 3)
        #expect(zip(webp.delays, [0.07, 0.12, 0.07]).allSatisfy { abs($0 - $1) < 0.0001 })
        #expect(webp.pixelSize == CGSize(width: 8, height: 6))

        let heicsData = AnimatedFixtures.animated(UTType("public.heics")!, delays: [0.1, 0.3], width: 64, height: 64)
        let heics = try #require(AnimationReader.info(of: heicsData))
        #expect(heics.format == .heics)
        #expect(heics.frameCount == 2)
    }

    @Test("still pictures and other bytes are not animated")
    func stills() throws {
        let png = NSMutableData()
        let destination = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, AnimatedFixtures.frame(0, width: 8, height: 8), nil)
        #expect(CGImageDestinationFinalize(destination))
        #expect(AnimationReader.info(of: png as Data) == nil)
        #expect(AnimationReader.plan(for: png as Data) == .notAnimated)

        let oneFrameGIF = AnimatedFixtures.animated(.gif, delays: [0.1])
        #expect(AnimationReader.info(of: oneFrameGIF) == nil)
        #expect(AnimationReader.info(of: Data("not a picture".utf8)) == nil)
        #expect(AnimationReader.info(of: Data()) == nil)
    }

    @Test("a file over the limits stays a still, and says why; asking for it raises the limits")
    func limits() {
        let delays = [TimeInterval](repeating: 0.1, count: 3)
        let small = AnimationInfo(format: .gif, pixelSize: CGSize(width: 400, height: 300), delays: delays)
        #expect(AnimationReader.plan(for: small, limits: .automatic) == .animated(small))

        let long = AnimationInfo(
            format: .gif, pixelSize: CGSize(width: 400, height: 300),
            delays: [TimeInterval](repeating: 0.1, count: AnimationLimits.automatic.maxFrames + 1)
        )
        #expect(AnimationReader.plan(for: long, limits: .automatic) == .still(long, .tooManyFrames))
        #expect(AnimationReader.plan(for: long, limits: .requested) == .animated(long))

        let huge = AnimationInfo(format: .gif, pixelSize: CGSize(width: 5_000, height: 4_000), delays: delays)
        #expect(AnimationReader.plan(for: huge, limits: .automatic) == .still(huge, .tooLarge))
        #expect(AnimationReader.plan(for: huge, limits: .requested) == .animated(huge))
        #expect(AnimationReader.plan(for: huge, limits: .automatic).info == huge)

        let absurd = AnimationInfo(
            format: .gif, pixelSize: CGSize(width: 9_000, height: 9_000), delays: [TimeInterval](repeating: 0.1, count: 3_000)
        )
        #expect(AnimationReader.plan(for: absurd, limits: .requested) != .animated(absurd))
    }
}

@Suite("AnimationFrames")
struct AnimationFramesTests {
    @Test("each frame is decoded at the shown size, never larger than the canvas, and is its own picture")
    func frames() throws {
        let data = AnimatedFixtures.animated(.gif, delays: [0.1, 0.1, 0.1], width: 120, height: 80)
        let info = try #require(AnimationReader.info(of: data))
        let scaled = try #require(AnimationFrames(data: data, maxPixel: 60))
        let first = try #require(scaled.frame(at: 0))
        #expect(first.width == 60 && first.height == 40)
        #expect(AnimationFrames.frameSize(of: info, maxPixel: 60) == CGSize(width: 60, height: 40))

        let native = try #require(AnimationFrames(data: data, maxPixel: 4_000))
        #expect(try #require(native.frame(at: 2)).width == 120)
        #expect(AnimationFrames.frameSize(of: info, maxPixel: 4_000) == CGSize(width: 120, height: 80))

        let reds = try (0..<3).map { AnimatedFixtures.red(of: try #require(native.frame(at: $0))) }
        #expect(Set(reds).count == 3)
        #expect(native.frame(at: 3) == nil)
        #expect(native.frame(at: -1) == nil)
        #expect(AnimationFrames(data: Data("x".utf8), maxPixel: 10) == nil)
    }
}

@Suite("AnimationTimeline")
struct AnimationTimelineTests {
    @Test("the frame at a time, and when the next one comes")
    func positions() {
        let timeline = AnimationTimeline(delays: [0.1, 0.2, 0.1], loopCount: 0)
        #expect(timeline.position(at: 0) == .init(frame: 0, changesAt: 0.1))
        #expect(timeline.position(at: 0.099) == .init(frame: 0, changesAt: 0.1))
        #expect(timeline.position(at: 0.1) == .init(frame: 1, changesAt: 0.30000000000000004))
        #expect(timeline.position(at: 0.35).frame == 2)
        #expect(timeline.position(at: -3) == .init(frame: 0, changesAt: 0.1))
        // The second pass.
        #expect(timeline.position(at: 0.4).frame == 0)
        #expect(abs((timeline.position(at: 0.45).changesAt ?? 0) - 0.5) < 0.0001)
        #expect(timeline.position(at: 4.05).frame == 0)
    }

    @Test("a finite loop count ends on the last frame, which then stays")
    func finite() {
        let timeline = AnimationTimeline(delays: [0.1, 0.2, 0.1], loopCount: 2)
        #expect(timeline.position(at: 0.79).frame == 2)
        #expect(timeline.position(at: 0.8) == .init(frame: 2, changesAt: nil))
        #expect(timeline.position(at: 100) == .init(frame: 2, changesAt: nil))
    }

    @Test("no duration is a single still frame")
    func empty() {
        #expect(AnimationTimeline(delays: [], loopCount: 0).position(at: 5) == .init(frame: 0, changesAt: nil))
    }
}

/// Time, timers and decoding under the test's control.
final class ManualScheduling: @unchecked Sendable { // every access holds `lock`; the tests run on the main thread
    typealias Job = (work: @Sendable () -> CGImageBox?, done: @MainActor @Sendable (CGImageBox?) -> Void)
    private let lock = NSLock()
    private var time: TimeInterval = 0
    private var timers: [(id: Int, due: TimeInterval, work: @MainActor @Sendable () -> Void)] = []
    private var nextID = 0
    private var jobs: [Job] = []
    /// Decode as soon as asked (otherwise jobs wait for `runJobs()`).
    var decodesImmediately = true

    var pendingTimers: Int { lock.withLock { timers.count } }
    var pendingJobs: Int { lock.withLock { jobs.count } }

    var scheduling: AnimationScheduling {
        AnimationScheduling(
            now: { [self] in lock.withLock { time } },
            after: { [self] delay, work in
                let id = lock.withLock { () -> Int in
                    nextID += 1
                    timers.append((nextID, time + delay, work))
                    return nextID
                }
                return { [self] in lock.withLock { timers.removeAll { $0.id == id } } }
            },
            decode: { [self] work, done in
                if decodesImmediately {
                    MainActor.assumeIsolated { done(work()) }
                } else {
                    lock.withLock { jobs.append((work, done)) }
                }
            }
        )
    }

    /// Moves the clock forward, running the timers that fall due on the way, in order.
    @MainActor func advance(by seconds: TimeInterval) {
        let target = lock.withLock { time } + seconds
        while true {
            let next = lock.withLock { () -> (id: Int, due: TimeInterval, work: @MainActor @Sendable () -> Void)? in
                guard let first = timers.filter({ $0.due <= target + 1e-9 }).min(by: { $0.due < $1.due }) else { return nil }
                timers.removeAll { $0.id == first.id }
                time = max(time, first.due)
                return first
            }
            guard let next else { break }
            next.work()
        }
        lock.withLock { time = target }
    }

    @MainActor func runJobs() {
        let batch = lock.withLock { () -> [Job] in
            defer { jobs.removeAll() }
            return jobs
        }
        for job in batch { job.done(job.work()) }
    }
}

/// Frames of a made-up animation: frame `i` is a 2 × 2 image whose red is `i * 10`; counts how often each was decoded.
final class CountingFrames: AnimationFrameProviding, @unchecked Sendable { // every access holds `lock`
    private let lock = NSLock()
    private var counts: [Int: Int] = [:]

    func frame(at index: Int) -> CGImage? {
        lock.withLock { counts[index, default: 0] += 1 }
        return AnimatedFixtures.frame(index, width: 2, height: 2)
    }

    func decodes(of index: Int) -> Int { lock.withLock { counts[index, default: 0] } }
    var totalDecodes: Int { lock.withLock { counts.values.reduce(0, +) } }
}

@MainActor
@Suite("AnimationPlayback")
struct AnimationPlaybackTests {
    private func make(
        delays: [TimeInterval],
        loops: Int = 0,
        budget: Int = 1_000_000,
        frameBytes: Int = 16,
        clock: ManualScheduling,
        frames: CountingFrames = CountingFrames(),
        firstFrame: CGImage? = nil,
        onFrame: @escaping @MainActor (CGImage, Int) -> Void
    ) -> AnimationPlayback {
        AnimationPlayback(
            timeline: AnimationTimeline(delays: delays, loopCount: loops), frames: frames, firstFrame: firstFrame,
            frameBytes: frameBytes, cacheBudget: budget, scheduling: clock.scheduling, onFrame: onFrame
        )
    }

    @Test("frames come in order, when their time comes, and loop")
    func plays() {
        let clock = ManualScheduling()
        var shown: [Int] = []
        let playback = make(delays: [0.1, 0.2, 0.1], clock: clock) { _, index in shown.append(index) }
        playback.start()
        #expect(shown == [0])
        clock.advance(by: 0.05)
        #expect(shown == [0])
        clock.advance(by: 0.06)
        #expect(shown == [0, 1])
        clock.advance(by: 0.2)
        #expect(shown == [0, 1, 2])
        clock.advance(by: 0.1)
        #expect(shown == [0, 1, 2, 0])
        playback.stop()
    }

    @Test("a finite animation ends on its last frame and leaves no timer behind")
    func finishes() {
        let clock = ManualScheduling()
        var shown: [Int] = []
        let playback = make(delays: [0.1, 0.1], loops: 2, clock: clock) { _, index in shown.append(index) }
        playback.start()
        clock.advance(by: 1)
        #expect(shown == [0, 1, 0, 1])
        #expect(clock.pendingTimers == 0)
        #expect(playback.currentFrame == 1)
    }

    @Test("a frame that is not decoded when its time comes is skipped, the picture never jumps back")
    func skipsWhenLate() {
        let clock = ManualScheduling()
        clock.decodesImmediately = false
        var shown: [Int] = []
        let first = AnimatedFixtures.frame(0, width: 2, height: 2)
        let playback = make(delays: [0.1, 0.1, 0.1, 0.1], clock: clock, firstFrame: first) { _, index in
            shown.append(index)
        }
        playback.start()
        #expect(shown == [0])
        clock.advance(by: 0.25)
        // Frames 1 and 2 were asked for and not decoded in time: the picture stays on 0 until one of them arrives.
        #expect(shown == [0])
        clock.runJobs()
        #expect(shown == [0, 2])
        playback.stop()
    }

    @Test("memory is bounded: a big animation keeps a window of frames, a small one keeps them all")
    func bounded() {
        let clock = ManualScheduling()
        let frames = CountingFrames()
        let delays = [TimeInterval](repeating: 0.1, count: 200)
        // 200 frames of 1 000 bytes against a 4 000 byte budget.
        let big = make(delays: delays, budget: 4_000, frameBytes: 1_000, clock: clock, frames: frames) { _, _ in }
        #expect(!big.cachesAll)
        #expect(big.lookahead == 3)
        big.start()
        clock.advance(by: 15)
        #expect(big.cachedFrameCount <= big.lookahead + 2)

        let small = make(delays: [0.1, 0.1, 0.1], budget: 4_000, frameBytes: 1_000, clock: clock) { _, _ in }
        #expect(small.cachesAll)
        small.start()
        clock.advance(by: 1)
        #expect(small.cachedFrameCount == 3)
        big.stop()
        small.stop()
    }

    @Test("a small animation is decoded once for all its loops")
    func decodedOnce() {
        let clock = ManualScheduling()
        let frames = CountingFrames()
        let playback = make(delays: [0.1, 0.1, 0.1], clock: clock, frames: frames) { _, _ in }
        playback.start()
        clock.advance(by: 3)
        #expect((0..<3).allSatisfy { frames.decodes(of: $0) == 1 })
        playback.stop()
    }

    @Test("stopping holds no timer, no frames but the first and nothing more is shown, even by a late decode")
    func stops() {
        let clock = ManualScheduling()
        clock.decodesImmediately = false
        var shown: [Int] = []
        let first = AnimatedFixtures.frame(0, width: 2, height: 2)
        let playback = make(delays: [0.1, 0.1, 0.1], clock: clock, firstFrame: first) { _, index in shown.append(index) }
        playback.start()
        clock.runJobs()
        clock.advance(by: 0.15)
        #expect(shown.last == 1)
        #expect(clock.pendingTimers == 1)

        playback.stop()
        #expect(clock.pendingTimers == 0)
        #expect(playback.cachedFrameCount == 1)
        #expect(playback.currentFrame == 0)
        #expect(shown.last == 0)
        #expect(!playback.isPlaying)

        let delivered = shown.count
        clock.advance(by: 5)
        clock.runJobs()
        #expect(shown.count == delivered)
        #expect(playback.cachedFrameCount == 1)
        #expect(clock.pendingTimers == 0)
    }

    @Test("pausing keeps the frame and the position; starting again goes on from there")
    func pauses() {
        let clock = ManualScheduling()
        var shown: [Int] = []
        let playback = make(delays: [0.1, 0.1, 0.1, 0.1], clock: clock) { _, index in shown.append(index) }
        playback.start()
        clock.advance(by: 0.15)
        #expect(shown == [0, 1])
        playback.pause()
        #expect(clock.pendingTimers == 0)
        clock.advance(by: 10)
        #expect(shown == [0, 1])
        playback.start()
        #expect(playback.currentFrame == 1)
        clock.advance(by: 0.1)
        #expect(shown == [0, 1, 2])
        playback.stop()
    }

    @Test("a playback that is let go stops by itself: its pending timer does not keep it alive")
    func letGo() {
        let clock = ManualScheduling()
        var shown = 0
        var playback: AnimationPlayback? = make(delays: [0.1, 0.1], clock: clock) { _, _ in shown += 1 }
        weak let weakPlayback = playback
        playback?.start()
        #expect(clock.pendingTimers == 1)
        playback = nil
        #expect(weakPlayback == nil)
        let before = shown
        clock.advance(by: 2)
        #expect(shown == before)
        #expect(clock.pendingTimers == 0)
    }

    @Test("a real file plays through ImageIO frames")
    func realFile() throws {
        let data = AnimatedFixtures.animated(.gif, delays: [0.1, 0.1, 0.1], width: 40, height: 30)
        let info = try #require(AnimationReader.info(of: data))
        let source = try #require(AnimationFrames(data: data, maxPixel: 20))
        let size = AnimationFrames.frameSize(of: info, maxPixel: 20)
        let clock = ManualScheduling()
        var reds: [Int] = []
        let playback = AnimationPlayback(
            timeline: AnimationTimeline(info), frames: source, frameBytes: Int(size.width * size.height) * 4,
            cacheBudget: 1_000_000, scheduling: clock.scheduling
        ) { image, _ in reds.append(AnimatedFixtures.red(of: image)) }
        playback.start()
        clock.advance(by: 0.25)
        #expect(reds.count == 3)
        #expect(Set(reds).count == 3)
        playback.stop()
    }
}

@Suite("Animated upload")
struct AnimatedUploadTests {
    @Test("a small animated GIF is sent as it is, with a still thumbnail")
    func gifPassesThrough() throws {
        let gif = AnimatedFixtures.animated(.gif, delays: [0.1, 0.1, 0.1], width: 300, height: 200)
        let result = try ImagePipeline.process(gif)
        #expect(result.data == gif)
        #expect(result.mimeType == "image/gif")
        #expect(result.fileExtension == "gif")
        #expect(result.pixelSize == CGSize(width: 300, height: 200))
        let thumbnail = try #require(result.thumbnail)
        #expect(TestImages.inspect(thumbnail)?.type == UTType.jpeg.identifier)
        #expect(AnimationReader.info(of: result.data)?.frameCount == 3)
    }

    @Test("an APNG and an animated WebP keep their frames too")
    func otherFormats() throws {
        let apng = AnimatedFixtures.animated(.png, delays: [0.1, 0.1])
        let png = try ImagePipeline.process(apng)
        #expect(png.data == apng && png.mimeType == "image/png" && png.fileExtension == "png")
        let webp = try ImagePipeline.process(AnimatedFixtures.webp)
        #expect(webp.data == AnimatedFixtures.webp && webp.mimeType == "image/webp" && webp.fileExtension == "webp")
    }

    @Test("one wider than the upload limit is a still frame, as before")
    func largeIsStill() throws {
        let wide = AnimatedFixtures.animated(.gif, delays: [0.1, 0.1], width: ImagePipeline.maxLongEdge + 100, height: 40)
        let result = try ImagePipeline.process(wide)
        #expect(result.mimeType != "image/gif")
        #expect(AnimationReader.info(of: result.data) == nil)
        #expect(TestImages.inspect(result.data)?.width == ImagePipeline.maxLongEdge)
    }

    @Test("a single-frame GIF and a HEICS are still re-encoded")
    func stillsAreEncoded() throws {
        let single = try ImagePipeline.process(AnimatedFixtures.animated(.gif, delays: [0.1]))
        #expect(single.mimeType != "image/gif")
        let heics = try ImagePipeline.process(AnimatedFixtures.animated(UTType("public.heics")!, delays: [0.1, 0.1], width: 64, height: 64))
        #expect(heics.mimeType == "image/jpeg" || heics.mimeType == "image/png")
    }

    @Test("the attachment keeps the GIF's name, type and bytes")
    func attachment() throws {
        let gif = AnimatedFixtures.animated(.gif, delays: [0.1, 0.1])
        let pending = try AttachmentLoader.image(from: gif, filename: "dance.gif")
        #expect(pending.filename == "dance.gif")
        #expect(pending.mimeType == "image/gif")
        #expect(pending.data == gif)
        #expect(pending.kind == .image)
    }
}
