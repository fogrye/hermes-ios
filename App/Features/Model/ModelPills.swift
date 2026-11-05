import HermesCore
import SwiftUI

/// The pills above the composer's input row: the chat's model (opens the picker) and its reasoning level (a menu), like
/// Hermes Desktop's `ModelPill` and `ReasoningPill`.
struct ModelPills: View {
    let controls: ModelControls
    let onOpenPicker: () -> Void

    /// Extra hit height above and below each 30pt pill (44pt in all); the row's layout gives it back.
    private static let hitInset: CGFloat = 7

    var body: some View {
        HStack(spacing: Theme.Spacing.xs) {
            Button(action: onOpenPicker) {
                HStack(spacing: Theme.Spacing.xs) {
                    if let label = controls.pillLabel {
                        Text(label).lineLimit(1)
                            .contentTransition(.opacity)
                            .animation(.smooth(duration: 0.2), value: label)
                    } else if controls.catalog.hasFailed(controls.profile) {
                        Text("Choose model")
                    } else {
                        ProgressView().controlSize(.mini)
                    }
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).opacity(0.6)
                }
                .pillStyle()
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityHint("Opens the model picker")
            .accessibilityIdentifier("composer.model")

            if controls.supportsReasoning {
                ReasoningMenu(controls: controls)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, -Self.hitInset)
        .animation(.smooth(duration: 0.2), value: controls.supportsReasoning)
        .task { await controls.catalog.load(profile: controls.profile) }
    }

    private var accessibilityLabel: String {
        guard let model = controls.model else { return "Model" }
        return "Model: \(ModelDisplayName.displayName(model))"
    }
}

/// The reasoning level as a menu: levels the model offers plus fast mode when it has one.
private struct ReasoningMenu: View {
    let controls: ModelControls

    var body: some View {
        Menu {
            Picker("Reasoning", selection: Binding(
                get: { controls.effectiveReasoning },
                set: { level in Task { await controls.setReasoning(level) } }
            )) {
                ForEach(controls.reasoningLevels, id: \.self) { Text($0.title).tag($0) }
            }
            if controls.supportsFast {
                Toggle("Fast mode", systemImage: "bolt.fill", isOn: Binding(
                    get: { controls.fast },
                    set: { enabled in Task { await controls.setFast(enabled) } }
                ))
            }
        } label: {
            HStack(spacing: Theme.Spacing.xs) {
                Text(controls.effectiveReasoning.shortLabel)
                    .redacted(reason: controls.isReasoningKnown ? [] : .placeholder)
                    .contentTransition(.opacity)
                    .animation(.smooth(duration: 0.2), value: controls.effectiveReasoning)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).opacity(0.6)
            }
            .pillStyle()
        }
        .tint(.secondary)
        .accessibilityLabel("Reasoning: \(controls.effectiveReasoning.title)")
        .accessibilityIdentifier("composer.reasoning")
    }
}

private extension View {
    func pillStyle() -> some View {
        font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.horizontal, Theme.Spacing.s + 2)
            .frame(minHeight: 30)
            .background(.quaternary.opacity(0.7), in: Capsule())
            // The capsule stays 30pt tall; the hit area grows to 44pt (the row gives the extra height back below).
            .frame(minHeight: 44)
            .contentShape(.rect)
    }
}
