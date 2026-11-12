import HermesChat
import HermesCore
import HermesMedia
import ImageIO
import SwiftUI
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import Hermes

/// Animated pictures in the app: what the loader makes of them (the still, and what it takes to play), and the view that plays
/// them: only while it can be seen, never with Reduce Motion (unless asked), nothing left running when it goes, no leak.
@MainActor
@Suite("Animated pictures")
struct AnimatedPictureTests {
    /// A GIF of `frames` flat-colour frames, `delay` seconds each.
    static func gif(frames: Int = 4, delay: Double = 0.05, width: Int = 60, height: Int = 40) -> Data {
        let output = NSMutableData()
        let destination = CGImageDestinationCreateWithData(output, UTType.gif.identifier as CFString, frames, nil)!
        CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for index in 0..<frames {
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            context.setFillColor(CGColor(red: CGFloat(index % 8) / 7, green: 0.2, blue: 1 - CGFloat(index % 8) / 7, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            CGImageDestinationAddImage(
                destination, context.makeImage()!, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary
            )
        }
        precondition(CGImageDestinationFinalize(destination))
        return output as Data
    }

    static func png(width: Int = 60, height: Int = 40) -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: width, height: height)).pngData { _ in }
    }

    private func picture(_ data: Data, maxPixel: CGFloat = 200, limits: AnimationLimits = .automatic) async throws -> Picture {
        try #require(await MediaImageLoader.decode(data, maxPixel: maxPixel, limits: limits))
    }

    private func window() throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 400)
        window.isHidden = false
        return window
    }

    private func animatedView(_ picture: Picture, in window: UIWindow, scheduling: AnimationScheduling = .live) -> AnimatedImageView {
        let view = AnimatedImageView(fit: .fill, frameCacheBytes: 1_000_000, scheduling: scheduling)
        view.frame = CGRect(x: 40, y: 40, width: 120, height: 80)
        view.show(picture)
        window.addSubview(view)
        return view
    }

    // MARK: Loading

    @Test("a GIF is its first frame, at the size asked for, with what it takes to play it")
    func animatedPicture() async throws {
        let picture = try await picture(Self.gif(frames: 4, width: 120, height: 80), maxPixel: 60)
        let source = try #require(picture.animation)
        #expect(source.info.frameCount == 4)
        #expect(source.info.format == .gif)
        #expect(source.maxPixel == 60)
        #expect(picture.image.size == CGSize(width: 60, height: 40))
        #expect(picture.isAnimated)
        #expect(picture.badge == "GIF")
        #expect(picture.deferredAnimation == nil)
        // The cache is charged for the still and for the bytes it plays from.
        #expect(picture.cost == MediaImageLoader.cost(of: picture.image) + source.data.count)
    }

    @Test("an animation is decoded no larger than a screen, whatever size a still may have")
    func animationPixelCap() async throws {
        let picture = try await picture(Self.gif(frames: 2, width: 2_400, height: 100), maxPixel: 4_096)
        #expect(picture.animation?.maxPixel == Int(MediaImageLoader.animationMaxPixel))
        #expect(picture.image.size.width == MediaImageLoader.animationMaxPixel)
    }

    @Test("a still picture has no motion")
    func stillPicture() async throws {
        let picture = try await picture(Self.png())
        #expect(!picture.isAnimated)
        #expect(picture.animation == nil && picture.deferredAnimation == nil && picture.badge == nil)
        #expect(picture.cost == MediaImageLoader.cost(of: picture.image))
    }

    @Test("one with too many frames is held as its first frame, and says it can be played when asked for")
    func tooManyFrames() async throws {
        let data = Self.gif(frames: AnimationLimits.automatic.maxFrames + 1, width: 8, height: 8)
        let held = try await picture(data)
        #expect(held.animation == nil)
        #expect(held.isAnimated)
        #expect(held.badge == "GIF")
        let deferred = try #require(held.deferredAnimation)
        #expect(deferred.info.frameCount == AnimationLimits.automatic.maxFrames + 1)
        guard case let .deferred(_, reason) = held.motion else {
            Issue.record("not deferred")
            return
        }
        #expect(reason == .tooManyFrames)
        // Asked for, it plays.
        let requested = try await picture(data, limits: .requested)
        #expect(requested.animation != nil)
    }

    @Test("the loader hands out the animated picture, keeps it, and does not ask the dashboard twice")
    func loaderCaches() async throws {
        let dashboard = FakeDashboard()
        dashboard.update { $0.mediaResult = .success(Self.gif()) }
        let loader = MediaImageLoader(dashboard: dashboard)
        let attachment = MessageAttachment(kind: .image, path: "/host/spin.gif", name: "spin.gif")
        #expect(loader.cachedPicture(for: attachment, maxPixel: 100) == nil)
        let first = try await loader.loadPicture(for: attachment, maxPixel: 100)
        #expect(first.animation?.info.frameCount == 4)
        #expect(loader.cachedPicture(for: attachment, maxPixel: 100) === first)
        #expect(loader.cachedImage(for: attachment, maxPixel: 100) === first.image)
        #expect(try await loader.loadPicture(for: attachment, maxPixel: 100) === first)
        #expect(dashboard.calls.filter { $0.hasPrefix("media(") }.count == 1)
    }

    @Test("an attachment sent from this device is drawn in the box its own bytes say, before it loads")
    func gifBox() {
        let loader = MediaImageLoader(dashboard: FakeDashboard())
        let local = MessageAttachment(kind: .image, path: "local:1", name: "a.gif", localPreview: Self.gif(width: 80, height: 40))
        #expect(loader.box(for: local, maxSide: 220) == CGSize(width: 220, height: 110))
    }

    @Test("a picture of the host is a picture to draw inline: the types the host serves, resolved against the chat's folder")
    func deliveredPaths() {
        #expect(DeliveredPicture.hostPath("/tmp/a.gif", folder: nil) == "/tmp/a.gif")
        #expect(DeliveredPicture.hostPath("/tmp/A.GIF", folder: nil) == "/tmp/A.GIF")
        #expect(DeliveredPicture.hostPath("out/a.webp", folder: "/work") == "/work/out/a.webp")
        #expect(DeliveredPicture.hostPath("out/a.webp", folder: nil) == nil)
        #expect(DeliveredPicture.hostPath("/tmp/chart.svg", folder: nil) == nil)
        #expect(DeliveredPicture.hostPath("/tmp/report.pdf", folder: nil) == nil)
        #expect(DeliveredPicture.hostPath("/tmp/folder/", folder: nil) == nil)
    }

    @Test("copying an animated picture puts its own bytes on the pasteboard, and a still one the picture")
    func copyKeepsAnimation() {
        let gif = Self.gif()
        #expect(ImageActions.copy(data: gif).text == "Image copied")
        #expect(UIPasteboard.general.data(forPasteboardType: UTType.gif.identifier) == gif)
        #expect(ImageActions.copy(data: Self.png()).text == "Image copied")
        #expect(UIPasteboard.general.hasImages)
    }

    // MARK: The view

    @Test("it plays while it is in a window, frame after frame, and holds nothing once it is taken out")
    func playsAndStops() async throws {
        let window = try window()
        let view = animatedView(try await picture(Self.gif(frames: 4)), in: window)
        #expect(await eventually { view.isPlaying })
        let playback = try #require(view.playback)
        var seen: Set<Int> = []
        #expect(await eventually {
            if let frame = playback.currentFrame { seen.insert(frame) }
            return seen.count >= 3
        })

        view.removeFromSuperview()
        #expect(!view.isPlaying)
        #expect(!playback.isPlaying)
        #expect(playback.cachedFrameCount == 1)
        let frame = playback.currentFrame
        let contents = view.layer.contents as AnyObject?
        try await Task.sleep(for: .milliseconds(400))
        #expect(playback.currentFrame == frame)
        #expect(view.layer.contents as AnyObject? === contents)
    }

    @Test("with Reduce Motion on it stays on its still; asked to play it plays, and stops when no longer asked")
    func reduceMotion() async throws {
        let window = try window()
        let view = AnimatedImageView(fit: .fill, frameCacheBytes: 1_000_000)
        view.reducesMotion = { true }
        view.frame = CGRect(x: 40, y: 40, width: 120, height: 80)
        view.show(try await picture(Self.gif(frames: 4)))
        let still = view.layer.contents as AnyObject?
        window.addSubview(view)
        try await Task.sleep(for: .milliseconds(300))
        #expect(!view.isPlaying)
        #expect(view.playback?.currentFrame == nil)
        #expect(view.layer.contents as AnyObject? === still)

        view.forcesPlayback = true
        #expect(await eventually { view.isPlaying })
        #expect(await eventually { view.playback?.currentFrame != nil && view.layer.contents as AnyObject? !== still })
        view.forcesPlayback = false
        #expect(!view.isPlaying)
        #expect(view.playback?.cachedFrameCount == 1)
    }

    @Test("it is not allowed to play: the still only")
    func disallowed() async throws {
        let window = try window()
        let view = animatedView(try await picture(Self.gif()), in: window)
        view.allowsPlayback = false
        #expect(!view.isPlaying)
        view.allowsPlayback = true
        #expect(await eventually { view.isPlaying })
        view.removeFromSuperview()
    }

    @Test("scrolled out of the window it pauses, and goes on when it is back")
    func offscreenPauses() async throws {
        let window = try window()
        let view = animatedView(try await picture(Self.gif(frames: 4)), in: window)
        #expect(await eventually { view.isPlaying })
        view.frame = CGRect(x: 40, y: 900, width: 120, height: 80)
        #expect(await eventually { !view.isPlaying })
        #expect(view.playback?.isPlaying == false)
        let frame = view.playback?.currentFrame
        try await Task.sleep(for: .milliseconds(300))
        #expect(view.playback?.currentFrame == frame)

        view.frame = CGRect(x: 40, y: 40, width: 120, height: 80)
        #expect(await eventually(timeout: .seconds(5)) { view.isPlaying })
        view.removeFromSuperview()
    }

    @Test("a view that is let go is freed, even in the middle of a playback")
    func noLeak() async throws {
        weak var weakView: AnimatedImageView?
        weak var weakPlayback: AnimationPlayback?
        let window = try window()
        do {
            let view = animatedView(try await picture(Self.gif(frames: 4)), in: window)
            weakView = view
            #expect(await eventually { view.isPlaying })
            weakPlayback = view.playback
            view.removeFromSuperview()
        }
        #expect(await eventually { weakView == nil && weakPlayback == nil })
    }

    @Test("tearing it down (SwiftUI let go of it) stops it for good")
    func tearDown() async throws {
        let window = try window()
        let view = animatedView(try await picture(Self.gif()), in: window)
        #expect(await eventually { view.isPlaying })
        view.tearDown()
        #expect(!view.isPlaying)
        #expect(view.playback?.isPlaying == false)
        #expect(view.playback?.cachedFrameCount == 1)
        view.removeFromSuperview()
    }

    // MARK: In SwiftUI

    private func find(_ type: AnimatedImageView.Type, in view: UIView) -> AnimatedImageView? {
        if let found = view as? AnimatedImageView { return found }
        for child in view.subviews { if let found = find(type, in: child) { return found } }
        return nil
    }

    @Test("a picture view plays an animation and draws a still as an image; taking it from the screen frees it")
    func pictureView() async throws {
        let animated = try await picture(Self.gif(frames: 4))
        let window = try window()
        window.rootViewController = UIHostingController(
            rootView: PictureView(picture: animated).frame(width: 120, height: 80)
        )
        window.makeKeyAndVisible()
        weak var weakView: AnimatedImageView?
        do {
            #expect(await eventually { find(AnimatedImageView.self, in: window) != nil })
            let view = try #require(find(AnimatedImageView.self, in: window))
            weakView = view
            #expect(await eventually { view.isPlaying })
        }
        window.isHidden = true
        window.rootViewController = nil
        #expect(await eventually { weakView == nil })

        let still = try await picture(Self.png())
        window.rootViewController = UIHostingController(rootView: PictureView(picture: still).frame(width: 120, height: 80))
        window.isHidden = false
        window.layoutIfNeeded()
        #expect(find(AnimatedImageView.self, in: window) == nil)
        window.isHidden = true
        window.rootViewController = nil
    }
}
