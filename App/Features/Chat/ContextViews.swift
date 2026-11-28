import HermesCore
import SwiftUI

/// The toolbar's context gauge: a ring that fills with the share of the context window in use. Without a reading (`nil`) it
/// is the bare track of the same size: it holds the gauge's place in the bar from the first frame, the reading fills it in
/// place, and it already opens the Context sheet (which says what is known).
struct ContextGauge: View {
    let meter: ContextMeter?

    /// The gauge's side: the same with and without a reading, so the bar never changes when the reading arrives.
    static let side: CGFloat = 18

    var body: some View {
        ZStack {
            Circle().stroke(Theme.hairline, lineWidth: 2.5)
            if let meter {
                Circle()
                    .trim(from: 0, to: max(0.02, meter.fraction))
                    .stroke(Self.color(for: meter.level), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
        }
        .frame(width: Self.side, height: Self.side)
        .animation(.smooth(duration: 0.3), value: meter?.fraction)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Context usage")
        .accessibilityValue(meter.map { "\($0.percentLabel), \($0.tokensLabel) tokens" } ?? "No reading yet")
    }

    static func color(for level: ContextMeter.Level) -> Color {
        switch level {
        case .normal: Theme.ink2
        case .high: Theme.ink
        case .critical: .red
        }
    }
}

/// The gauge as the chat's toolbar button: enabled with and without a reading (the sheet shows what the server has told).
///
/// Sized as the system sizes a bar item, so the trailing group (gauge and "…") is the platter of a stock two-item group: the
/// ring sits in a 22 pt box, which makes the item 36 × 36 pt (the system adds 7 pt on each side), the smallest item the bar
/// gives (its own "…" is 38 × 36). A 44 pt frame here made the item 58 pt wide and the platter 120 pt instead of 98 (measured
/// on 26.5 and 27.2). Only the item's own frame takes touches (a `contentShape` beyond it is clipped by the bar), so the
/// target is the 36 pt of every system bar button, not more.
struct ContextGaugeButton: View {
    let meter: ContextMeter?
    let open: () -> Void

    var body: some View {
        Button(action: open) { ContextGauge(meter: meter).frame(width: 22, height: 22) }
            .accessibilityIdentifier("chat.context")
    }
}

/// "Context Usage": how full the window is, what fills it, and the action that makes room.
struct ContextSheet: View {
    let model: ChatViewModel
    @Environment(\.dismiss) private var dismiss

    private var controls: ChatControlState { model.controls }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let meter = controls.meter {
                        meterSection(meter)
                    } else if controls.isLoadingBreakdown {
                        HStack { Spacer(); ProgressView(); Spacer() }
                    } else {
                        ContentUnavailableView(
                            "No context data yet", systemImage: "gauge.with.dots.needle.0percent",
                            description: Text("Hermes reports the context window once the conversation has started.")
                        )
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, Theme.Spacing.s)
            }
            .background(Theme.surface)
            // Pinned under the content, so it is in view at the sheet's first height.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Button { dismiss(); model.requestCompress() } label: {
                    Text("Compress Context…")
                        .font(.system(.body, weight: .semibold))
                        .foregroundStyle(Theme.ink)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(Theme.userBubble, in: Capsule())
                        .opacity(model.isRunning || controls.isCompressing || !model.hasSession ? 0.4 : 1)
                }
                .buttonStyle(.plain)
                .disabled(model.isRunning || controls.isCompressing || !model.hasSession)
                .padding(.horizontal, 20)
                .padding(.vertical, Theme.Spacing.s)
                .background(Theme.surface)
                .accessibilityIdentifier("context.compress")
            }
            .navigationTitle("Context usage")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark", role: .confirm) { dismiss() } }
            }
            .task { await model.refreshMeter() }
        }
        .presentationDetents([.fraction(0.77), .large])
        .presentationBackground(Theme.surface)
        .accessibilityIdentifier("context.sheet")
    }

    @ViewBuilder
    private func meterSection(_ meter: ContextMeter) -> some View {
        let categories = controls.breakdown?.categories ?? []
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(meter.percent)%")
                .font(.system(size: 52, weight: .bold))
                .tracking(-1.5)
                .foregroundStyle(Theme.ink)
            VStack(alignment: .leading, spacing: 2) {
                Text("full").font(.system(.subheadline, weight: .medium)).foregroundStyle(Theme.ink)
                Text("\(ContextMeter.compact(meter.used).lowercased()) of \(ContextMeter.compact(meter.max).lowercased()) tokens")
                    .font(Font.meta(.caption))
                    .foregroundStyle(Theme.ink2)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(meter.percentLabel), \(meter.tokensLabel) tokens")
        .accessibilityIdentifier("context.meter")
        ContextBar(meter: meter, categories: categories)
        if !categories.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("What fills it").font(.system(.footnote, weight: .semibold)).foregroundStyle(Theme.ink2)
                VStack(spacing: 0) {
                    ForEach(Array(categories.enumerated()), id: \.element.id) { index, category in
                        if index > 0 { Rectangle().fill(Theme.hairline).frame(height: 0.5) }
                        HStack(spacing: Theme.Spacing.m) {
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(ContextBar.color(for: category.id))
                                .frame(width: 10, height: 10)
                            Text(category.label).font(.subheadline).foregroundStyle(Theme.ink)
                            Spacer()
                            Text(ContextMeter.compact(category.tokens).lowercased())
                                .font(Font.meta(.caption))
                                .foregroundStyle(Theme.ink2)
                        }
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .accessibilityElement(children: .combine)
                    }
                }
                .background(Theme.fill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                if meter.isEstimate {
                    Text("Hermes estimated this; the model's own count may differ.")
                        .font(.footnote)
                        .foregroundStyle(Theme.ink3)
                        .padding(.horizontal, 4)
                        .padding(.top, 2)
                }
            }
        } else if meter.isEstimate {
            Text("Hermes estimated this; the model's own count may differ.").font(.footnote).foregroundStyle(Theme.ink3)
        }
    }
}

/// A segmented bar of the window: each category's share, the rest empty.
private struct ContextBar: View {
    let meter: ContextMeter
    let categories: [ContextCategory]

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.userBubble)
                HStack(spacing: 2) {
                    if categories.isEmpty {
                        Rectangle().fill(GaugeColor.fill(for: meter.level)).frame(width: width * meter.fraction)
                    } else {
                        let total = Double(max(1, meter.max))
                        ForEach(categories) { category in
                            Rectangle()
                                .fill(Self.color(for: category.id))
                                .frame(width: max(0, width * Double(category.tokens) / total))
                        }
                    }
                }
                .clipShape(Capsule())
            }
        }
        .frame(height: 14)
        .accessibilityHidden(true)
    }

    /// Greys of different lightness, not hues (the board's five: F2F2F3, B4B4BB, 7E7E87, 5A5A62, 45454C in dark).
    static func color(for id: String) -> Color {
        switch id {
        case "conversation": Theme.ink
        case "tool_definitions": Theme.ink.opacity(0.72)
        case "skills": Theme.ink.opacity(0.5)
        case "system_prompt": Theme.ink.opacity(0.34)
        case "memory": Theme.ink.opacity(0.24)
        case "subagent_definitions": Theme.ink.opacity(0.42)
        case "mcp": Theme.ink.opacity(0.3)
        default: Theme.ink.opacity(0.18)
        }
    }
}

private enum GaugeColor {
    static func fill(for level: ContextMeter.Level) -> Color { ContextGauge.color(for: level) }
}

/// What a command printed (`/status`, `/usage`, …): selectable monospaced text.
struct CommandOutputSheet: View {
    let output: CommandOutput
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(output.text)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    .accessibilityIdentifier("command.output.text")
            }
            .navigationTitle(output.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = output.text }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        .accessibilityIdentifier("command.output")
    }
}
