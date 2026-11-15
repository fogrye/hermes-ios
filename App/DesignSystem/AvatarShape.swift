import HermesCore
import SwiftUI

/// Seeds of generated faces: short lowercase base-36 strings, so the stored shape string never contains `:`.
nonisolated enum AvatarFaceSeed {
    nonisolated static func random() -> String { String(Int.random(in: 46_656..<1_679_616), radix: 36) }
}

/// The silhouette of a generated face (`blobatar:<seed>:<kind>` in Desktop's look metadata).
nonisolated enum AvatarFaceKind: String, CaseIterable, Sendable {
    case round, organic, boxy, nub, cloud, sun, droplet, capsule, hexagon, triangle
}

/// An agent's avatar shape, as Desktop stores it in `ui_meta["hermes-bots"].shape`: seven flat shapes, or a generated
/// face (`blobatar`, `blobatar:<seed>`, `blobatar:<seed>:<kind>`) whose body follows the name unless pinned.
nonisolated enum AvatarShape: Hashable, Sendable {
    case circle, squircle, pill, triangle, hexagon, cloud, drop
    /// A soft-bodied face with two eyes. `seed` empty: it follows the agent's name; `kind` nil: the seed picks one.
    case face(seed: String, kind: AvatarFaceKind?)

    /// The shapes the editor offers (flat ones plus a generated face), in Desktop's order.
    static let pickerShapes: [Self] = [.circle, .face(seed: "", kind: nil), .squircle, .pill, .triangle, .hexagon, .cloud, .drop]

    /// Desktop's `defaultShapeFor`: bots that never picked a shape draw one derived from their profile name.
    private static let flatByName: [Self] = [.circle, .squircle, .pill, .triangle, .hexagon, .cloud, .drop]

    /// Reads the stored string. Nothing or an unknown value gives the shape Desktop would draw for `name`
    /// (`.squircle` for the primary profile, which Desktop draws in a fixed violet unless customised).
    init(wire: String?, name: String) {
        switch wire?.lowercased() {
        case "circle": self = .circle
        case "squircle": self = .squircle
        case "pill": self = .pill
        case "triangle": self = .triangle
        case "hexagon": self = .hexagon
        case "cloud": self = .cloud
        case "drop", "teardrop": self = .drop
        case let text? where text == "blobatar" || text.hasPrefix("blobatar:"):
            let parts = text.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            let seed = parts.count > 1 ? parts[1] : ""
            let kind = parts.count > 2 ? AvatarFaceKind(rawValue: parts[2]) : nil
            self = .face(seed: seed, kind: kind)
        default:
            self = Self.defaultShape(for: name)
        }
    }

    static func defaultShape(for name: String) -> Self {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        var hash: UInt32 = 0
        for unit in trimmed.utf16 { hash = hash &* 31 &+ UInt32(unit) }
        return flatByName[Int(hash % UInt32(flatByName.count))]
    }

    /// The string Desktop stores for this shape.
    var wire: String {
        switch self {
        case .circle: "circle"
        case .squircle: "squircle"
        case .pill: "pill"
        case .triangle: "triangle"
        case .hexagon: "hexagon"
        case .cloud: "cloud"
        case .drop: "drop"
        case let .face(seed, kind):
            if let kind { "blobatar:\(seed):\(kind.rawValue)" } else { seed.isEmpty ? "blobatar" : "blobatar:\(seed)" }
        }
    }

    var title: String {
        switch self {
        case .circle: "Circle"
        case .squircle: "Squircle"
        case .pill: "Pill"
        case .triangle: "Triangle"
        case .hexagon: "Hexagon"
        case .cloud: "Cloud"
        case .drop: "Drop"
        case .face: "Face"
        }
    }

    var isFace: Bool {
        if case .face = self { true } else { false }
    }

    /// True for the kinds whose body is the same family regardless of the name (the picker highlights by family).
    func sameFamily(as other: Self) -> Bool {
        if isFace, other.isFace { return true }
        return self == other
    }
}

/// How an agent looks everywhere: shape, color and the glyph drawn on it. Derived from `ui_meta["hermes-bots"]`.
struct AvatarLook: Equatable {
    var shape: AvatarShape
    var color: Color?
    /// Emoji shown instead of the initials.
    var emoji: String?
    /// What the name-derived parts (default hue, face body) are computed from: the profile name, as in Desktop.
    var seed: String
    /// The agent has a picture (loaded or still on its way): it is drawn alone in a rounded square.
    var hasPhoto: Bool
    /// The primary profile, uncustomised: drawn as the Hermes mark instead of a shape.
    var isHermes = false

    /// The violet Desktop gives the primary profile unless the user customised it.
    private static let primaryColor = Color(red: 0x8B / 255, green: 0x5C / 255, blue: 0xF6 / 255)

    init(shape: AvatarShape, color: Color?, emoji: String? = nil, seed: String, hasPhoto: Bool = false) {
        self.shape = shape
        self.color = color
        self.emoji = emoji
        self.seed = seed
        self.hasPhoto = hasPhoto
    }

    init(_ bot: BotProfile) {
        self.init(AgentLookSnapshot(bot))
    }

    init(_ snapshot: AgentLookSnapshot) {
        let primary = snapshot.name == "default" && !snapshot.custom
        seed = snapshot.name
        hasPhoto = snapshot.hasPhoto
        // A photo is drawn as a rounded square whatever the shape (Desktop does the same), also while it is on its way.
        if hasPhoto || primary {
            shape = .squircle
        } else {
            shape = AvatarShape(wire: snapshot.shape, name: snapshot.name)
        }
        color = snapshot.color.flatMap(Color.init(css:)) ?? (primary ? Self.primaryColor : nil)
        emoji = snapshot.emoji
        isHermes = primary
    }
}

// MARK: Outline

/// The outline of an `AvatarShape`, drawn in Desktop's 40 × 40 design box.
nonisolated struct AvatarOutline: Shape {
    var shape: AvatarShape
    /// Name hash that varies a generated face's body.
    var seed: String = ""

    func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let scale = side / 40
        let origin = CGPoint(x: rect.midX - side / 2, y: rect.midY - side / 2)
        let transform = CGAffineTransform(translationX: origin.x, y: origin.y).scaledBy(x: scale, y: scale)
        return Self.designPath(shape, seed: seed).applying(transform)
    }

    private static func designPath(_ shape: AvatarShape, seed: String) -> Path {
        switch shape {
        case .circle: return Path(ellipseIn: CGRect(x: 2.5, y: 2.5, width: 35, height: 35))
        case .squircle: return Path(roundedRect: CGRect(x: 3, y: 3, width: 34, height: 34), cornerRadius: 11, style: .continuous)
        case .pill: return Path(roundedRect: CGRect(x: 2, y: 7, width: 36, height: 26), cornerRadius: 13, style: .continuous)
        case .triangle: return rounded(points: [(20, 5.5), (36, 33.5), (4, 33.5)], inset: 3)
        case .hexagon: return rounded(points: [(20, 3.5), (34.5, 11.75), (34.5, 28.25), (20, 36.5), (5.5, 28.25), (5.5, 11.75)], inset: 3)
        case .cloud: return cloud()
        case .drop: return drop()
        case let .face(faceSeed, kind):
            let resolved = kind ?? faceKind(for: faceSeed.isEmpty ? seed : faceSeed)
            return face(resolved, seed: faceSeed.isEmpty ? seed : faceSeed)
        }
    }

    /// A polygon with round joins (Desktop strokes these shapes with a 7-unit round line): the corners are cut by `inset`.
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
        // The drop is taller than the box: fit it.
        return path.applying(CGAffineTransform(translationX: 0, y: -1.5).scaledBy(x: 1, y: 0.93))
    }

    // MARK: Faces

    private static func hash(_ text: String) -> UInt32 {
        var value: UInt32 = 2166136261
        for byte in text.utf8 { value = (value ^ UInt32(byte)) &* 16777619 }
        return value
    }

    static func faceKind(for seed: String) -> AvatarFaceKind {
        let kinds = AvatarFaceKind.allCases
        return kinds[Int(hash(seed) % UInt32(kinds.count))]
    }

    private static func face(_ kind: AvatarFaceKind, seed: String) -> Path {
        let h = hash(seed)
        let phaseA = Double(h & 0xFF) / 255 * .pi * 2
        let phaseB = Double((h >> 8) & 0xFF) / 255 * .pi * 2
        switch kind {
        case .round: return Path(ellipseIn: CGRect(x: 2.5, y: 2.5, width: 35, height: 35))
        case .boxy: return Path(roundedRect: CGRect(x: 3.5, y: 3.5, width: 33, height: 33), cornerRadius: 9, style: .continuous)
        case .capsule: return Path(roundedRect: CGRect(x: 2, y: 7, width: 36, height: 26), cornerRadius: 13, style: .continuous)
        case .cloud: return cloud()
        case .droplet: return drop()
        case .hexagon: return rounded(points: [(20, 3.5), (34.5, 11.75), (34.5, 28.25), (20, 36.5), (5.5, 28.25), (5.5, 11.75)], inset: 3)
        case .triangle: return rounded(points: [(20, 5.5), (36, 33.5), (4, 33.5)], inset: 3)
        case .organic:
            return polar { angle in 16.5 + 1.6 * sin(2 * angle + phaseA) + 1.2 * sin(3 * angle + phaseB) }
        case .sun:
            return polar { angle in 15.5 + 2 * cos(8 * angle + phaseA) }
        case .nub:
            var path = Path(ellipseIn: CGRect(x: 3.5, y: 6.5, width: 33, height: 31))
            path.addEllipse(in: CGRect(x: 15.5, y: 2, width: 9, height: 9))
            return path
        }
    }

    /// A closed curve around the box center with the radius given per angle.
    private static func polar(_ radius: (Double) -> Double) -> Path {
        var path = Path()
        let steps = 72
        for step in 0...steps {
            let angle = Double(step) / Double(steps) * .pi * 2
            let r = radius(angle)
            let point = CGPoint(x: 20 + r * cos(angle), y: 20 + r * sin(angle))
            if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }
}

// MARK: Colors

extension Color {
    /// A color as Desktop stores it in look metadata: `#RRGGBB` (what this app writes) or `hsl(H S% L%)` /
    /// `hsl(H, S%, L%)` (what Desktop's swatches write). `nil` for anything else.
    init?(css: String) {
        let text = css.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let color = Color(hex: text) {
            self = color
            return
        }
        guard text.hasPrefix("hsl("), text.hasSuffix(")") else { return nil }
        let body = text.dropFirst(4).dropLast()
        let numbers = body
            .split(whereSeparator: { $0 == " " || $0 == "," || $0 == "/" })
            .compactMap { Double($0.trimmingCharacters(in: CharacterSet(charactersIn: "%deg"))) }
        guard numbers.count >= 3 else { return nil }
        self = Self.hsl(hue: numbers[0], saturation: numbers[1] / 100, lightness: numbers[2] / 100)
    }

    /// CSS HSL (lightness, not brightness) in sRGB.
    static func hsl(hue: Double, saturation: Double, lightness: Double) -> Color {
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
        return Color(red: channel(1.0 / 3), green: channel(0), blue: channel(-1.0 / 3))
    }

    /// Desktop's `profileColor(name)`: a hue from the name at 68% saturation and 58% lightness.
    static func profileColor(for name: String) -> Color {
        var hash: UInt32 = 0
        for unit in name.trimmingCharacters(in: .whitespaces).utf16 { hash = hash &* 31 &+ UInt32(unit) }
        return hsl(hue: Double(hash % 360), saturation: 0.68, lightness: 0.58)
    }
}
