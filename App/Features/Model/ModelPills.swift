import HermesCore
import SwiftUI

/// The model pill in the composer's controls row: the model's name, a hairline, and its details (speed mode, provider,
/// reasoning level) smaller and quieter, all on one line (the board's `sonnet-4.5 | med`). It opens the picker, which holds
/// the Thinking control (reasoning level, fast mode) too.
struct ModelPills: View {
    let controls: ModelControls
    let onOpenPicker: () -> Void

    var body: some View {
        Button(action: onOpenPicker) {
            Group {
                if let text = controls.pillText {
                    ModelPillLabel(text: text)
                        .contentTransition(.opacity)
                        .animation(.smooth(duration: 0.2), value: text)
                } else if controls.catalog.hasFailed(controls.profile) {
                    Text("Choose model")
                } else {
                    ProgressView().controlSize(.mini)
                }
            }
            .pillStyle()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint("Opens the model picker")
        .accessibilityIdentifier("composer.model")
        .task { await controls.catalog.load(profile: controls.profile) }
    }

    private var accessibilityLabel: String {
        guard let title = controls.title else { return "Model" }
        return controls.supportsReasoning ? "Model: \(title), reasoning \(controls.effectiveReasoning.title)" : "Model: \(title)"
    }
}

/// What the model pill says: the name, then its details (none: the name alone).
struct ModelPillText: Equatable {
    var name: String
    var details: [String]

    /// The details as one run, joined by a dot without spaces around it (a space each side would cost a third of a letter's
    /// width twice per dot in a monospaced line).
    var detailLine: String? { details.isEmpty ? nil : details.joined(separator: "·") }
}

/// The pill's one line: the name at the pill's own size, then the details at 10pt in the secondary colour behind a hairline
/// (5pt either side) instead of " · " (three characters wide). Every part is in the line the whole time, so the capsule's
/// 34pt does not depend on the content.
private struct ModelPillLabel: View {
    let text: ModelPillText

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(text.name).lineLimit(1).fadeTruncation()
            if let detail = text.detailLine {
                Text(detail)
                    .font(.system(size: 10, weight: .regular, design: .monospaced))
                    .foregroundStyle(Theme.ink2)
                    .lineLimit(1).fadeTruncation()
                    .padding(.leading, 11)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(Theme.ink3.opacity(0.45)).frame(width: 1, height: 12).padding(.leading, 5)
                    }
            }
        }
    }
}

extension View {
    /// The board's pill: 34 pt tall fill capsule, 12 pt mono medium, 10 pt side padding.
    func pillStyle() -> some View {
        font(.system(.caption, design: .monospaced, weight: .medium))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 10)
            .frame(minHeight: 34)
            .background(Theme.fill, in: Capsule())
            // The capsule stays 34pt tall; the hit area grows to 44pt (the row gives the extra height back below).
            .frame(minHeight: 44)
            .contentShape(.rect)
    }
}

/// The composer's context pills (workspace, model, reasoning) in one row that scrolls sideways when they do not fit (a long
/// model name, a phone on its side) and fades at the edge that has more, instead of cutting a label with "…". Nothing here
/// says a turn runs (the chat's header does), so the row is the same before, during and after a turn.
struct ComposerPillsRow: View {
    let workspace: ComposerWorkspace?
    let modelControls: ModelControls?
    let height: CGFloat
    let onOpenPicker: () -> Void

    /// Which edges have more pills beyond them.
    private struct Overflow: Equatable {
        var leading = false
        var trailing = false
    }

    @State private var overflow = Overflow()

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Spacing.xs) {
                if let modelControls { ModelPills(controls: modelControls, onOpenPicker: onOpenPicker) }
                if let workspace, workspace.isVisible { WorkspacePill(workspace: workspace) }
            }
            .frame(height: height)
        }
        .scrollBounceBehavior(.basedOnSize)
        .onScrollGeometryChange(for: Overflow.self) { geometry in
            let maxOffset = geometry.contentSize.width - geometry.containerSize.width
            return Overflow(leading: geometry.contentOffset.x > 1, trailing: geometry.contentOffset.x < maxOffset - 1)
        } action: { _, new in
            overflow = new
        }
        .mask(
            HStack(spacing: 0) {
                LinearGradient(colors: [.black.opacity(overflow.leading ? 0 : 1), .black], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 16)
                Color.black
                LinearGradient(colors: [.black, .black.opacity(overflow.trailing ? 0 : 1)], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 16)
            }
        )
    }
}
