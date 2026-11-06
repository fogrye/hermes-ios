import SwiftUI
import UIKit

// Repeating animations (halo of a status dot, pulsing dot, shimmer sweep) as Core Animation animations on a layer:
// the render server runs them, the app process does nothing per frame. The same animation written in SwiftUI
// (`repeatForever`, `TimelineView(.animation)`) keeps a display link running in the app: one pulsing dot cost about 2.5 %
// of a core while the screen was otherwise idle, and a `TimelineView` re-evaluated its content every frame.

/// A view whose layer carries an infinite animation that is (re)installed whenever the view is on a window and the app is
/// active: Core Animation drops running animations when the app is backgrounded.
class RepeatingLayerView: UIView {
    private var observer: (any NSObjectProtocol)?

    /// Installs the animations on the layers; called on every attach and foreground. Idempotent.
    func installAnimations() {}

    /// The begin time (in the layer's time) that puts every instance on the same cycle, so views that appear at
    /// different moments stay in step.
    func sharedBeginTime(for layer: CALayer, period: CFTimeInterval) -> CFTimeInterval {
        let now = CACurrentMediaTime()
        return layer.convertTime(now - now.truncatingRemainder(dividingBy: period), from: nil)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            return
        }
        installAnimations()
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.installAnimations() }
        }
    }

}

/// The expanding ring around a status dot.
struct HaloView: UIViewRepresentable {
    var color: Color
    var diameter: CGFloat
    var period: CFTimeInterval

    func makeUIView(context: Context) -> HaloLayerView {
        let view = HaloLayerView()
        view.isUserInteractionEnabled = false
        view.apply(color: UIColor(color), diameter: diameter, period: period)
        return view
    }

    func updateUIView(_ view: HaloLayerView, context: Context) {
        view.apply(color: UIColor(color), diameter: diameter, period: period)
    }
}

final class HaloLayerView: RepeatingLayerView {
    private let ring = CAShapeLayer()
    private var color = UIColor.clear
    private var diameter: CGFloat = 0
    private var period: CFTimeInterval = 1

    override init(frame: CGRect) {
        super.init(frame: frame)
        ring.fillColor = nil
        ring.lineWidth = 2
        layer.addSublayer(ring)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Self, _) in view.resolveColor() }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func apply(color: UIColor, diameter: CGFloat, period: CFTimeInterval) {
        self.color = color
        let changed = diameter != self.diameter || period != self.period
        self.diameter = diameter
        self.period = period
        resolveColor()
        if changed {
            setNeedsLayout()
            installAnimations()
        }
    }

    private func resolveColor() {
        ring.strokeColor = color.withAlphaComponent(0.6).resolvedColor(with: traitCollection).cgColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        ring.frame = bounds
        // The ring sits at the center and scales around it; its stroke is inside the 2.2x frame the dot reserves.
        let inset = (min(bounds.width, bounds.height) - diameter) / 2
        ring.path = UIBezierPath(ovalIn: CGRect(x: inset, y: inset, width: diameter, height: diameter)).cgPath
    }

    override func installAnimations() {
        guard window != nil else { return }
        ring.removeAllAnimations()
        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 1
        scale.toValue = 2.2
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.9
        fade.toValue = 0
        let group = CAAnimationGroup()
        group.animations = [scale, fade]
        group.duration = period
        group.repeatCount = .infinity
        group.timingFunction = CAMediaTimingFunction(name: .linear)
        group.beginTime = sharedBeginTime(for: ring, period: period)
        ring.add(group, forKey: "halo")
    }
}

/// A filled dot that breathes between full and `dimmedOpacity`.
struct BreathingDot: UIViewRepresentable {
    var color: Color
    var size: CGFloat
    var dimmedOpacity: Float
    var duration: CFTimeInterval

    func makeUIView(context: Context) -> BreathingLayerView {
        let view = BreathingLayerView()
        view.isUserInteractionEnabled = false
        view.apply(color: UIColor(color), dimmedOpacity: dimmedOpacity, duration: duration)
        return view
    }

    func updateUIView(_ view: BreathingLayerView, context: Context) {
        view.apply(color: UIColor(color), dimmedOpacity: dimmedOpacity, duration: duration)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: BreathingLayerView, context: Context) -> CGSize? {
        CGSize(width: size, height: size)
    }
}

final class BreathingLayerView: RepeatingLayerView {
    private var color = UIColor.clear
    private var dimmedOpacity: Float = 0.35
    private var duration: CFTimeInterval = 1

    override init(frame: CGRect) {
        super.init(frame: frame)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Self, _) in view.resolveColor() }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func apply(color: UIColor, dimmedOpacity: Float, duration: CFTimeInterval) {
        self.color = color
        let changed = dimmedOpacity != self.dimmedOpacity || duration != self.duration
        self.dimmedOpacity = dimmedOpacity
        self.duration = duration
        resolveColor()
        if changed { installAnimations() }
    }

    private func resolveColor() {
        backgroundColor = color.resolvedColor(with: traitCollection)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = min(bounds.width, bounds.height) / 2
    }

    override func installAnimations() {
        guard window != nil else { return }
        layer.removeAnimation(forKey: "breathe")
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = dimmedOpacity
        fade.duration = duration
        fade.autoreverses = true
        fade.repeatCount = .infinity
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(fade, forKey: "breathe")
    }
}

/// A soft highlight band sweeping across its bounds, for use as a mask: `content.mask { ShimmerSweep(period:) }`.
struct ShimmerSweep: UIViewRepresentable {
    var period: CFTimeInterval

    func makeUIView(context: Context) -> ShimmerSweepView {
        let view = ShimmerSweepView()
        view.isUserInteractionEnabled = false
        view.period = period
        return view
    }

    func updateUIView(_ view: ShimmerSweepView, context: Context) {
        if view.period != period {
            view.period = period
            view.installAnimations()
        }
    }
}

final class ShimmerSweepView: RepeatingLayerView {
    var period: CFTimeInterval = 1.4

    override static var layerClass: AnyClass { CAGradientLayer.self }
    // swiftlint:disable:next force_cast - `layerClass` is a CAGradientLayer, so the cast cannot fail
    private var gradient: CAGradientLayer { layer as! CAGradientLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        let edge = UIColor.black.withAlphaComponent(0.5).cgColor
        gradient.colors = [edge, UIColor.black.cgColor, edge]
        gradient.locations = [0, 0.5, 1]
        gradient.startPoint = Self.start(at: -0.3)
        gradient.endPoint = Self.end(at: -0.3)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The highlight's center travels from just left of the view to just right of it, so something is always lit.
    private static func start(at center: CGFloat) -> CGPoint { CGPoint(x: center - 0.5, y: 0.5) }
    private static func end(at center: CGFloat) -> CGPoint { CGPoint(x: center + 0.5, y: 0.5) }

    override func installAnimations() {
        guard window != nil else { return }
        let begin = sharedBeginTime(for: gradient, period: period)
        func sweep(_ key: String, _ from: CGPoint, _ to: CGPoint) -> CABasicAnimation {
            let animation = CABasicAnimation(keyPath: key)
            animation.fromValue = from
            animation.toValue = to
            animation.duration = period
            animation.repeatCount = .infinity
            animation.timingFunction = CAMediaTimingFunction(name: .linear)
            animation.beginTime = begin
            return animation
        }
        gradient.add(sweep("startPoint", Self.start(at: -0.3), Self.start(at: 1.3)), forKey: "start")
        gradient.add(sweep("endPoint", Self.end(at: -0.3), Self.end(at: 1.3)), forKey: "end")
    }
}
