import HermesCore
import SwiftUI

/// The model pill in the composer's controls row: "model · effort" in one pill (the board's `sonnet-4.5 · med`). It opens the
/// picker, which holds the Thinking control (reasoning level, fast mode) too.
struct ModelPills: View {
    let controls: ModelControls
    let onOpenPicker: () -> Void

    var body: some View {
        Button(action: onOpenPicker) {
            Group {
                if let label = pillText {
                    Text(label).fadeTruncation().lineLimit(1)
                        .contentTransition(.opacity)
                        .animation(.smooth(duration: 0.2), value: label)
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

    private var pillText: String? {
        guard let label = controls.pillLabel else { return nil }
        guard controls.supportsReasoning, controls.isReasoningKnown else { return label }
        return "\(label) · \(controls.effectiveReasoning.shortLabel.lowercased())"
    }

    private var accessibilityLabel: String {
        guard let title = controls.title else { return "Model" }
        return controls.supportsReasoning ? "Model: \(title), reasoning \(controls.effectiveReasoning.title)" : "Model: \(title)"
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

/// "working 0:24": the board's blue pill while a turn runs; the clock counts in the render server (no re-evaluation per second).
struct WorkingPill: View {
    let since: Date

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(Theme.working).frame(width: 6, height: 6)
            HStack(spacing: 4) {
                Text("working")
                Text(since, style: .timer).monospacedDigit()
            }
        }
        .font(.system(.caption, design: .monospaced, weight: .medium))
        .foregroundStyle(Theme.working)
        .padding(.horizontal, 10)
        .frame(minHeight: 34)
        .background(Theme.working.opacity(0.12), in: Capsule())
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Hermes is working")
        .accessibilityIdentifier("composer.working")
    }
}

/// The composer's context pills (workspace, model, reasoning) in one row that scrolls sideways when they do not fit (a long
/// model name, a phone on its side) and fades at the edge that has more, instead of cutting a label with "…".
struct ComposerPillsRow: View {
    let workspace: ComposerWorkspace?
    let modelControls: ModelControls?
    let height: CGFloat
    /// A turn runs: the working pill leads and the workspace pill steps aside.
    var workingSince: Date?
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
                if let workingSince { WorkingPill(since: workingSince) }
                if let modelControls { ModelPills(controls: modelControls, onOpenPicker: onOpenPicker) }
                if workingSince == nil, let workspace, workspace.isVisible { WorkspacePill(workspace: workspace) }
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
