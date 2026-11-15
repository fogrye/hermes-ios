import SwiftUI

/// A quiet empty state: a glyph tile, a title, one line, and at most two actions (primary = ink capsule, secondary = fill capsule).
struct EmptyStateView: View {
    struct Action {
        let title: String
        let identifier: String
        let run: () -> Void
    }

    let symbol: String
    let title: String
    let message: String
    var primary: Action?
    var secondary: Action?
    /// Leads in place of the glyph tile (the default agent's mark).
    var mark: AnyView?

    var body: some View {
        VStack(spacing: Theme.Spacing.m) {
            if let mark {
                mark.accessibilityHidden(true)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: 24, weight: .regular))
                    .foregroundStyle(Theme.ink)
                    .frame(width: 56, height: 56)
                    .background(Theme.fill, in: .rect(cornerRadius: 16, style: .continuous))
                    .accessibilityHidden(true)
            }
            VStack(spacing: Theme.Spacing.xs) {
                Text(title).font(.system(.headline, weight: .semibold)).foregroundStyle(Theme.ink)
                Text(message).font(.subheadline).foregroundStyle(Theme.ink2)
            }
            .multilineTextAlignment(.center)
            if primary != nil || secondary != nil {
                HStack(spacing: Theme.Spacing.s) {
                    if let primary { button(primary, fill: Theme.ink, label: Color(.systemBackground)) }
                    if let secondary { button(secondary, fill: Theme.fill, label: Theme.ink) }
                }
                .padding(.top, Theme.Spacing.xs)
            }
        }
        .padding(.horizontal, Theme.Spacing.xl)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
    }

    private func button(_ action: Action, fill: Color, label: Color) -> some View {
        Button(action: action.run) {
            Text(action.title)
                .font(.system(.subheadline, weight: .semibold))
                .foregroundStyle(label)
                .padding(.horizontal, 20)
                .frame(height: 44)
                .background(fill, in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(action.identifier)
    }
}
