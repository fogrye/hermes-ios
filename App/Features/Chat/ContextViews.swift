import HermesCore
import SwiftUI

/// The toolbar's context gauge: a ring that fills with the share of the context window in use. Without a reading (`nil`) it
/// is the bare track of the same size: it holds the gauge's place in the bar from the first frame, the reading fills it in
/// place, and it already opens the Context sheet (which says what is known).
struct ContextGauge: View {
    let meter: ContextMeter?

    /// The gauge's side: the same with and without a reading, so the bar never changes when the reading arrives.
    static let side: CGFloat = 20

    var body: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: 3)
            if let meter {
                Circle()
                    .trim(from: 0, to: max(0.02, meter.fraction))
                    .stroke(Self.color(for: meter.level), style: StrokeStyle(lineWidth: 3, lineCap: .round))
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
        case .normal: Color.accentColor
        case .high: .orange
        case .critical: .red
        }
    }
}

/// The gauge as the chat's toolbar button: enabled with and without a reading (the sheet shows what the server has told).
struct ContextGaugeButton: View {
    let meter: ContextMeter?
    let open: () -> Void

    var body: some View {
        Button(action: open) { ContextGauge(meter: meter) }
            .accessibilityIdentifier("chat.context")
    }
}

/// "Context Usage": how full the window is, what fills it, and the actions that make room.
struct ContextSheet: View {
    let model: ChatViewModel
    @Environment(\.dismiss) private var dismiss

    private var controls: ChatControlState { model.controls }

    var body: some View {
        NavigationStack {
            List {
                if let meter = controls.meter {
                    Section {
                        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(meter.percentLabel).font(.title2.weight(.semibold))
                                Spacer()
                                Text("\(meter.tokensLabel) tokens")
                                    .font(.subheadline.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            ContextBar(meter: meter, categories: controls.breakdown?.categories ?? [])
                            if meter.isEstimate {
                                Text("Hermes estimated this; the model's own count may differ.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("context.meter")
                    }
                } else if controls.isLoadingBreakdown {
                    Section { HStack { Spacer(); ProgressView(); Spacer() } }
                } else {
                    Section {
                        ContentUnavailableView(
                            "No context data yet", systemImage: "gauge.with.dots.needle.0percent",
                            description: Text("Hermes reports the context window once the conversation has started.")
                        )
                    }
                }
                // Right under the meter, so it is in view at the sheet's first height: Compress lives here, not in the "…" menu.
                Section {
                    Button("Compress Context…", systemImage: "arrow.down.right.and.arrow.up.left") {
                        dismiss()
                        model.requestCompress()
                    }
                    .disabled(model.isRunning || controls.isCompressing || !model.hasSession)
                    .accessibilityIdentifier("context.compress")
                } footer: {
                    Text("Compressing summarizes older messages to free up space. It can't be undone.")
                }
                if controls.meter != nil, let categories = controls.breakdown?.categories, !categories.isEmpty {
                    Section("What fills it") {
                        ForEach(categories) { category in
                            HStack {
                                Circle().fill(ContextBar.color(for: category.id)).frame(width: 10, height: 10)
                                Text(category.label)
                                Spacer()
                                Text(ContextMeter.compact(category.tokens))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
            .navigationTitle("Context Usage")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .task { await model.refreshMeter() }
        }
        .presentationDetents([.medium, .large])
        .accessibilityIdentifier("context.sheet")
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
                Capsule().fill(.quaternary)
                HStack(spacing: 1) {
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
        .frame(height: 10)
        .accessibilityHidden(true)
    }

    static func color(for id: String) -> Color {
        switch id {
        case "system_prompt": .blue
        case "tool_definitions": .orange
        case "subagent_definitions": .purple
        case "conversation": .green
        case "mcp": .pink
        case "memory": .teal
        case "rules": .indigo
        case "skills": .yellow
        default: .gray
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
