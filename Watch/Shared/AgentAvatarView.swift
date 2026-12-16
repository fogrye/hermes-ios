import HermesWatchKit
import SwiftUI
import UIKit

/// An agent's avatar on the Watch: its photo, the Hermes mark, or Desktop's coloured shape with an emoji or initials.
/// Drawn only from the look it is given. Compiled into the Watch app and the widget extension.
struct AgentAvatarView: View, Equatable {
    var look: AgentLook
    var size: CGFloat
    var waitingDot: Bool
    var dotBorder: Color

    init(look: AgentLook, size: CGFloat, waitingDot: Bool = false, dotBorder: Color = Color(white: 0.11)) {
        self.look = look
        self.size = size
        self.waitingDot = waitingDot
        self.dotBorder = dotBorder
    }

    var body: some View {
        drawing
            .frame(width: size, height: size)
            .overlay(alignment: .bottomTrailing) {
                if waitingDot {
                    Circle()
                        .fill(WatchTheme.yellow)
                        .frame(width: size / 3, height: size / 3)
                        .overlay { Circle().strokeBorder(dotBorder, lineWidth: 2) }
                        .offset(x: 2, y: 2)
                }
            }
            .accessibilityHidden(true)
    }

    @ViewBuilder private var drawing: some View {
        if let data = look.photo, let image = WatchAvatarImageCache.image(for: data) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .circular))
        } else if look.isHermes {
            HermesMark().frame(width: size, height: size)
        } else {
            let shape = WatchAvatarShape(wire: look.shapeWire, name: look.seed)
            let body = look.colorHex.map { Color(css: $0) } ?? WatchAvatarColors.profileColor(for: look.seed)
            ZStack {
                body
                glyph(shape: shape, body: body)
            }
            .frame(width: size, height: size)
            .clipShape(WatchAvatarOutline(shape: shape))
        }
    }

    @ViewBuilder private func glyph(shape: WatchAvatarShape, body: Color) -> some View {
        if let emoji = look.emoji, !emoji.isEmpty {
            Text(emoji).font(.system(size: size * 0.5)).offset(y: shape.glyphOffset * size)
        } else if shape == .face {
            let eye = WatchAvatarColors.isDark(body) ? Color(white: 0.96, opacity: 0.95) : Color(white: 0.08, opacity: 0.88)
            HStack(spacing: size * 0.1) {
                Capsule().fill(eye).frame(width: size * 0.085, height: size * 0.24).rotationEffect(.degrees(-3))
                Capsule().fill(eye).frame(width: size * 0.085, height: size * 0.24).rotationEffect(.degrees(3))
            }
        } else {
            Text(initials)
                .font(.system(size: size * (initials.count > 1 ? 0.36 : 0.44), weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .offset(y: shape.glyphOffset * size)
        }
    }

    /// One letter for a single word, two for several ("Research Buddy" → "RB").
    private var initials: String {
        let words = look.name.split(whereSeparator: \.isWhitespace)
        guard let first = words.first?.first else { return "?" }
        if words.count > 1, let second = words[1].first { return String(first).uppercased() + String(second).uppercased() }
        return String(first).uppercased()
    }
}

/// Decoded photos, so a body pass never decodes `Data` again. Main actor: only view bodies use it.
@MainActor
private enum WatchAvatarImageCache {
    private static let cache: NSCache<NSData, UIImage> = {
        let cache = NSCache<NSData, UIImage>()
        cache.countLimit = 16
        return cache
    }()

    static func image(for data: Data) -> UIImage? {
        let key = data as NSData
        if let hit = cache.object(forKey: key) { return hit }
        guard let image = UIImage(data: data) else { return nil }
        cache.setObject(image, forKey: key)
        return image
    }
}

/// The Hermes mark of the WatchFace board: dark disc, light tile, amber bolt.
private struct HermesMark: View {
    var body: some View {
        Canvas { context, canvas in
            let scale = min(canvas.width, canvas.height) / 120
            context.scaleBy(x: scale, y: scale)
            context.fill(Path(ellipseIn: CGRect(x: 0, y: 0, width: 120, height: 120)), with: .color(Color(hex: "#2A2A2F")))
            context.translateBy(x: 16.8, y: 16.8)
            context.scaleBy(x: 0.72, y: 0.72)
            context.fill(
                Path(roundedRect: CGRect(x: 22, y: 18, width: 76, height: 84), cornerRadius: 12), with: .color(Color(hex: "#ECECEE"))
            )
            var bolt = Path()
            bolt.addLines([CGPoint(x: 56, y: 18), CGPoint(x: 74, y: 18), CGPoint(x: 68, y: 55), CGPoint(x: 42, y: 55)])
            bolt.closeSubpath()
            bolt.addLines([CGPoint(x: 52, y: 65), CGPoint(x: 78, y: 65), CGPoint(x: 64, y: 102), CGPoint(x: 46, y: 102)])
            bolt.closeSubpath()
            context.fill(bolt, with: .color(Color(hex: "#E5A000")))
        }
    }
}

// MARK: Shapes (Desktop's defaults, ported from the iPhone app's AvatarShape)

nonisolated private enum WatchAvatarShape: Hashable, Sendable {
    case circle, squircle, pill, triangle, hexagon, cloud, drop, face

    private static let flatByName: [Self] = [.circle, .squircle, .pill, .triangle, .hexagon, .cloud, .drop]

    init(wire: String?, name: String) {
        switch wire?.lowercased() {
        case "circle": self = .circle
        case "squircle": self = .squircle
        case "pill": self = .pill
        case "triangle": self = .triangle
        case "hexagon": self = .hexagon
        case "cloud": self = .cloud
        case "drop", "teardrop": self = .drop
        case let text? where text == "blobatar" || text.hasPrefix("blobatar:"): self = .face
        default:
            // Desktop's `defaultShapeFor`: derived from the profile name.
            var hash: UInt32 = 0
            for unit in name.trimmingCharacters(in: .whitespaces).utf16 { hash = hash &* 31 &+ UInt32(unit) }
            self = Self.flatByName[Int(hash % UInt32(Self.flatByName.count))]
        }
    }

    /// Triangles and drops carry their weight low: the glyph sits on the centroid (fraction of the size).
    var glyphOffset: CGFloat {
        switch self {
        case .triangle: 0.1
        case .drop: 0.08
        case .cloud: 0.04
        default: 0
        }
    }
}

nonisolated private enum WatchAvatarColors {
    /// Desktop's `profileColor(name)`: a hue from the name at 68% saturation and 58% lightness.
    static func profileColor(for name: String) -> Color {
        var hash: UInt32 = 0
        for unit in name.trimmingCharacters(in: .whitespaces).utf16 { hash = hash &* 31 &+ UInt32(unit) }
        let (red, green, blue) = hsl(hue: Double(hash % 360), saturation: 0.68, lightness: 0.58)
        return Color(red: red, green: green, blue: blue)
    }

    static func hsl(hue: Double, saturation: Double, lightness: Double) -> (Double, Double, Double) {
        let h = (hue.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 360
        let s = min(max(saturation, 0), 1), l = min(max(lightness, 0), 1)
        let q = l < 0.5 ? l * (1 + s) : l + s - l * s
        let p = 2 * l - q
        func channel(_ offset: Double) -> Double {
            var t = h + offset
            if t < 0 { t += 1 }
            if t > 1 { t -= 1 }
            if t < 1.0 / 6 { return p + (q - p) * 6 * t }
            if t < 0.5 { return q }
            if t < 2.0 / 3 { return p + (q - p) * (2.0 / 3 - t) * 6 }
            return p
        }
        return (channel(1.0 / 3), channel(0), channel(-1.0 / 3))
    }

    static func isDark(_ color: Color) -> Bool {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
        UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: nil)
        return 0.299 * red + 0.587 * green + 0.114 * blue < 0.4
    }
}

private extension Color {
    /// Look metadata colour: `#RRGGBB` or CSS `hsl(H S% L%)` / `hsl(H, S%, L%)` (what Desktop's swatches write).
    init(css: String) {
        let text = css.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard text.hasPrefix("hsl("), text.hasSuffix(")") else {
            self.init(hex: text)
            return
        }
        let numbers = text.dropFirst(4).dropLast()
            .split(whereSeparator: { $0 == " " || $0 == "," || $0 == "/" })
            .compactMap { Double($0.trimmingCharacters(in: CharacterSet(charactersIn: "%deg"))) }
        guard numbers.count >= 3 else {
            self = Color(white: 0.5)
            return
        }
        let (red, green, blue) = WatchAvatarColors.hsl(hue: numbers[0], saturation: numbers[1] / 100, lightness: numbers[2] / 100)
        self.init(red: red, green: green, blue: blue)
    }
}

/// The outline of a shape in Desktop's 40 × 40 design box.
nonisolated private struct WatchAvatarOutline: Shape {
    var shape: WatchAvatarShape

    func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let scale = side / 40
        let transform = CGAffineTransform(translationX: rect.midX - side / 2, y: rect.midY - side / 2).scaledBy(x: scale, y: scale)
        return Self.designPath(shape).applying(transform)
    }

    private static func designPath(_ shape: WatchAvatarShape) -> Path {
        switch shape {
        case .circle, .face: Path(ellipseIn: CGRect(x: 2.5, y: 2.5, width: 35, height: 35))
        case .squircle: Path(roundedRect: CGRect(x: 3, y: 3, width: 34, height: 34), cornerRadius: 11, style: .continuous)
        case .pill: Path(roundedRect: CGRect(x: 2, y: 7, width: 36, height: 26), cornerRadius: 13, style: .continuous)
        case .triangle: rounded(points: [(20, 5.5), (36, 33.5), (4, 33.5)], inset: 3)
        case .hexagon: rounded(points: [(20, 3.5), (34.5, 11.75), (34.5, 28.25), (20, 36.5), (5.5, 28.25), (5.5, 11.75)], inset: 3)
        case .cloud: cloud()
        case .drop: drop()
        }
    }

    /// A polygon with round joins: the corners are cut by `inset`.
    private static func rounded(points: [(CGFloat, CGFloat)], inset: CGFloat) -> Path {
        var path = Path()
        let count = points.count
        for index in 0..<count {
            let previous = CGPoint(x: points[(index + count - 1) % count].0, y: points[(index + count - 1) % count].1)
            let current = CGPoint(x: points[index].0, y: points[index].1)
            let next = CGPoint(x: points[(index + 1) % count].0, y: points[(index + 1) % count].1)
            let start = toward(current, previous, inset)
            let end = toward(current, next, inset)
            if index == 0 { path.move(to: start) } else { path.addLine(to: start) }
            path.addQuadCurve(to: end, control: current)
        }
        path.closeSubpath()
        return path
    }

    private static func toward(_ from: CGPoint, _ to: CGPoint, _ distance: CGFloat) -> CGPoint {
        let dx = to.x - from.x, dy = to.y - from.y
        let length = max((dx * dx + dy * dy).squareRoot(), 0.001)
        return CGPoint(x: from.x + dx / length * distance, y: from.y + dy / length * distance)
    }

    private static func cloud() -> Path {
        var path = Path()
        path.addEllipse(in: CGRect(x: 3, y: 17, width: 15, height: 15))
        path.addEllipse(in: CGRect(x: 10, y: 3, width: 19, height: 19))
        path.addEllipse(in: CGRect(x: 23, y: 18, width: 14, height: 14))
        path.addRoundedRect(in: CGRect(x: 10.5, y: 17, width: 20, height: 15), cornerSize: CGSize(width: 3, height: 3))
        return path
    }

    private static func drop() -> Path {
        let kappa: CGFloat = 0.5523
        var path = Path()
        path.move(to: CGPoint(x: 20, y: 3))
        path.addCurve(to: CGPoint(x: 6, y: 27), control1: CGPoint(x: 20, y: 3), control2: CGPoint(x: 6, y: 20))
        path.addCurve(
            to: CGPoint(x: 20, y: 40.5), control1: CGPoint(x: 6, y: 27 + 13.5 * kappa), control2: CGPoint(x: 20 - 14 * kappa, y: 40.5)
        )
        path.addCurve(
            to: CGPoint(x: 34, y: 27), control1: CGPoint(x: 20 + 14 * kappa, y: 40.5), control2: CGPoint(x: 34, y: 27 + 13.5 * kappa)
        )
        path.addCurve(to: CGPoint(x: 20, y: 3), control1: CGPoint(x: 34, y: 20), control2: CGPoint(x: 20, y: 3))
        path.closeSubpath()
        return path.applying(CGAffineTransform(translationX: 0, y: -1.5).scaledBy(x: 1, y: 0.93))
    }
}
