import UIKit

/// The animated way to the end of the transcript. A scroll view's own animation aims where the end was when it started, and
/// rows that only get measured on the way move the end: the view then stopped short and jumped the rest. This one asks where
/// the end is in every frame and closes in on it as a critically damped spring does, so a moved end only changes its speed.
@MainActor
final class TranscriptEndGlide: NSObject {
    /// The spring's angular frequency: a screen's way takes about 0.4 s, a whole long chat about 0.6 s.
    private static let stiffness: CGFloat = 20
    /// An end that keeps moving (a reply streaming) is never quite reached: the re-pin takes over after this.
    private static let limit: CFTimeInterval = 1
    /// How close counts as there.
    private static let reached: CGFloat = 1

    /// The glide was started toward a landing reply: it ends with the landing.
    let stopsAtReply: Bool
    private var velocity: CGFloat = 0
    private var started: CFTimeInterval?
    private var last: CFTimeInterval?
    private var link: CADisplayLink?
    private let tick: (TranscriptEndGlide, CFTimeInterval) -> Void

    init(stopsAtReply: Bool, tick: @escaping (TranscriptEndGlide, CFTimeInterval) -> Void) {
        self.stopsAtReply = stopsAtReply
        self.tick = tick
        super.init()
        let link = CADisplayLink(target: self, selector: #selector(frame))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func frame(_ link: CADisplayLink) {
        let now = link.targetTimestamp
        let elapsed = now - (last ?? link.timestamp)
        started = started ?? link.timestamp
        last = now
        tick(self, elapsed)
    }

    /// The offset of the next frame, `elapsed` after the one at `offset`, and whether the glide is over with it.
    func step(from offset: CGFloat, to end: CGFloat, elapsed: CFTimeInterval) -> (offset: CGFloat, done: Bool) {
        let time = CGFloat(elapsed)
        let error = offset - end
        let push = velocity + Self.stiffness * error
        let decay = exp(-Self.stiffness * time)
        let next = end + (error + push * time) * decay
        velocity = (velocity - Self.stiffness * push * time) * decay
        let overtime = (last ?? 0) - (started ?? 0) > Self.limit
        // An end that came closer (rows measured shorter) is not run past.
        if overtime || next > end - Self.reached { return (end, true) }
        return (next, false)
    }
}
