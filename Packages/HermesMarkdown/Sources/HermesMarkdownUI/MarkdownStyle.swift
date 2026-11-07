import SwiftUI

/// Visual preset for `MarkdownView`.
public enum MarkdownStyle: Sendable, Hashable {
    /// Assistant message body: body font, primary color.
    case message
    /// Reasoning ("Thinking") body: smaller, secondary color.
    case reasoning
}

extension MarkdownStyle {
    var bodyFont: Font {
        switch self {
        case .message: .body
        case .reasoning: .footnote
        }
    }

    /// The text style of `bodyFont`, which formulas and other inline pictures scale with.
    var bodyTextStyle: Font.TextStyle {
        switch self {
        case .message: .body
        case .reasoning: .footnote
        }
    }

    /// The text style of `headingFont(level:)`.
    func headingTextStyle(level: Int) -> Font.TextStyle {
        switch self {
        case .reasoning: .footnote
        case .message:
            switch level {
            case 1: .title2
            case 2: .title3
            case 3: .headline
            default: .subheadline
            }
        }
    }

    /// Text style used for monospaced code (inline and blocks), relative to the body size.
    var codeTextStyle: Font.TextStyle {
        switch self {
        case .message: .callout
        case .reasoning: .caption
        }
    }

    var codeFont: Font { .system(codeTextStyle, design: .monospaced) }

    var foreground: AnyShapeStyle {
        switch self {
        case .message: AnyShapeStyle(.primary)
        case .reasoning: AnyShapeStyle(.secondary)
        }
    }

    var blockSpacing: CGFloat {
        switch self {
        case .message: 10
        case .reasoning: 6
        }
    }

    var tightSpacing: CGFloat {
        switch self {
        case .message: 4
        case .reasoning: 2
        }
    }

    func headingFont(level: Int) -> Font {
        switch self {
        case .reasoning:
            return .footnote.weight(.semibold)
        case .message:
            switch level {
            case 1: return .title2.weight(.bold)
            case 2: return .title3.weight(.bold)
            case 3: return .headline
            default: return .subheadline.weight(.semibold)
            }
        }
    }
}
