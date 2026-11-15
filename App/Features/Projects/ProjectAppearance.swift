import SwiftUI

/// How the Chats list groups its rows.
nonisolated enum ChatGrouping: String, CaseIterable, Identifiable, Codable {
    case date
    case project

    var id: String { rawValue }

    var title: String {
        switch self {
        case .date: "Date"
        case .project: "Project"
        }
    }
}

/// How a project is drawn. Desktop stores a project's colour as `hsl(H S% L%)` and its glyph as a codicon name; this app
/// draws both (a colour as `Color(css:)`, a glyph as the closest SF Symbol) and, when the user picks, writes Desktop's own
/// swatch strings and glyph names, so a look picked on either client reads (and shows as selected) on the other. A colour or
/// glyph this app has no entry for is drawn as best it can (any CSS-ish colour, a folder) and is never rewritten.
enum ProjectAppearance {
    /// Desktop's curated glyphs (`PROJECT_ICONS`), in its picker order, with the SF Symbol each one is drawn as.
    static let glyphs: [(name: String, symbol: String)] = [
        ("folder-library", "books.vertical"),
        ("repo", "book.closed"),
        ("rocket", "paperplane"),
        ("beaker", "testtube.2"),
        ("flame", "flame"),
        ("star-full", "star.fill"),
        ("heart", "heart.fill"),
        ("zap", "bolt.fill"),
        ("target", "target"),
        ("lightbulb", "lightbulb"),
        ("tools", "wrench.and.screwdriver"),
        ("device-desktop", "desktopcomputer"),
        ("device-mobile", "iphone"),
        ("terminal", "terminal"),
        ("dashboard", "gauge.with.dots.needle.67percent"),
        ("globe", "globe"),
        ("broadcast", "dot.radiowaves.left.and.right"),
        ("cloud", "cloud"),
        ("database", "cylinder.split.1x2"),
        ("package", "shippingbox"),
        ("book", "book"),
        ("organization", "building.2"),
        ("bug", "ladybug"),
        ("shield", "shield"),
        ("key", "key"),
        ("gift", "gift"),
        ("telescope", "binoculars"),
        ("home", "house"),
    ]

    /// Desktop's 12 swatches (`PROFILE_SWATCHES`): evenly spaced hues at 68 % / 58 %, written as `hsl()`.
    static let swatchHues: [Int] = Array(stride(from: 0, to: 360, by: 30))

    static func swatchCSS(hue: Int) -> String { "hsl(\(hue) 68% 58%)" }

    static func symbol(forGlyph name: String?) -> String? {
        guard let name else { return nil }
        return glyphs.first { $0.name == name }?.symbol
    }

    /// The glyph a project row shows: its own, else a folder (a git repo without one gets the branch glyph, Home a house).
    static func symbol(glyph: String?, isAuto: Bool, isNoProject: Bool, isGit: Bool) -> String {
        if isNoProject { return "house" }
        if let symbol = symbol(forGlyph: glyph) { return symbol }
        if isAuto { return isGit ? "arrow.triangle.branch" : "folder" }
        return "folder.fill"
    }

    /// The tint of a project: its own colour, else the neutral grey Desktop leaves an unset colour as.
    static func color(_ css: String?) -> Color {
        css.flatMap { Color(css: $0) } ?? Color(.systemGray)
    }
}

/// The look of a project or repo node: a tinted soft disc holding its glyph.
struct ProjectAvatar: View {
    var color: String?
    var glyph: String?
    var isAuto = false
    var isNoProject = false
    var isGit = false
    /// Diameter at the default text size.
    var size: CGFloat = 32
    /// The boards' tile: a rounded square in the project's colour with a white glyph (the neutral fill and ink glyph when the
    /// project has no colour), instead of the tinted soft disc.
    var tile = false

    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    private var diameter: CGFloat { min(size * scale, size * 1.6) }

    var body: some View {
        let tint = ProjectAppearance.color(color)
        let symbol = Image(systemName: ProjectAppearance.symbol(glyph: glyph, isAuto: isAuto, isNoProject: isNoProject, isGit: isGit))
            .font(.system(size: diameter * 0.46, weight: .semibold))
            .frame(width: diameter, height: diameter)
        if tile {
            let coloured = color.flatMap { Color(css: $0) }
            symbol
                .foregroundStyle(coloured == nil ? Theme.ink : .white)
                .background(coloured ?? Theme.fill, in: .rect(cornerRadius: diameter * 0.28))
                .accessibilityHidden(true)
        } else {
            symbol
                .foregroundStyle(tint)
                .background(tint.opacity(0.16), in: .circle)
                .accessibilityHidden(true)
        }
    }
}
