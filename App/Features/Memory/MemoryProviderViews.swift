import HermesCore
import SwiftUI

extension MemoryProviderStatus.Readiness {
    var title: String {
        switch self {
        case .ready: "Ready"
        case .needsConfig: "Needs setup"
        case .unavailable: "Unavailable"
        case .missing: "Not installed"
        case .unknown: "Unknown"
        }
    }

    var color: Color {
        switch self {
        case .ready: Color(red: 0.247, green: 0.725, blue: 0.314)
        case .needsConfig: Color(red: 1, green: 0.749, blue: 0.122)
        case .unavailable: .red
        case .missing: Color(red: 0.353, green: 0.353, blue: 0.384)
        case .unknown: Theme.ink3
        }
    }
}

/// The memory providers the host offers: built-in memory only, or one external provider on top of it.
struct MemoryProvidersView: View {
    @Bindable var model: MemoryViewModel

    private var builtInActive: Bool { (model.status?.active ?? model.settings?.provider ?? "").isEmpty }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                GraphiteCard {
                    Button {
                        Task { await model.selectProvider("") }
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Built-in only").font(.callout).foregroundStyle(Theme.ink)
                                Text("MEMORY.md and USER.md, nothing else")
                                    .font(.system(.caption, design: .monospaced)).foregroundStyle(Theme.ink3)
                            }
                            Spacer(minLength: 0)
                            if builtInActive { check }
                        }
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .frame(maxWidth: .infinity, minHeight: 62, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(model.isSelectingProvider)
                    .accessibilityIdentifier("memory.provider.builtin")
                }
                VStack(alignment: .leading, spacing: 6) {
                    GraphiteHeader("On top of built-in").padding(.horizontal, 4)
                    GraphiteCard {
                        if let providers = model.status?.providers, !providers.isEmpty {
                            ForEach(providers) { provider in
                                NavigationLink {
                                    MemoryProviderHost(model: model, provider: provider)
                                } label: {
                                    providerRow(provider)
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("memory.provider.\(provider.name)")
                            }
                        } else if model.status == nil {
                            ProgressView().frame(maxWidth: .infinity, minHeight: 58)
                        } else {
                            Text("This Hermes host has no memory providers.").font(.callout).foregroundStyle(Theme.ink2)
                                .padding(14)
                        }
                    }
                    Text("Providers add to the built-in files, never replace them.")
                        .font(.footnote).foregroundStyle(Theme.ink3).padding(.horizontal, 4)
                }
            }
            .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 24)
        }
        .background(Theme.ground)
        .navigationTitle("Memory Provider")
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.reloadProviderState() }
        .toast($model.toast)
        .accessibilityIdentifier("memory.providers")
    }

    private var check: some View {
        Image(systemName: "checkmark").font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.ink)
            .accessibilityLabel("In use")
    }

    private func providerRow(_ provider: MemoryProviderStatus) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(provider.name)
                    .font(Font.meta(.subheadline))
                    .foregroundStyle(provider.readiness == .missing ? Theme.ink3 : Theme.ink)
                    .fadeMiddleTruncation().lineLimit(1)
                HStack(spacing: 6) {
                    Circle().fill(provider.readiness.color).frame(width: 6, height: 6)
                    Text(provider.readiness.title).font(.footnote).foregroundStyle(Theme.ink2)
                }
            }
            Spacer(minLength: 0)
            if model.status?.active == provider.name { check }
            GraphiteChevron()
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Creates the provider model once per pushed screen.
struct MemoryProviderHost: View {
    @State private var provider: MemoryProviderViewModel
    let memory: MemoryViewModel

    init(model: MemoryViewModel, provider: MemoryProviderStatus) {
        _provider = State(initialValue: model.makeProviderModel(for: provider))
        memory = model
    }

    var body: some View {
        MemoryProviderView(model: provider)
            // The Memory screen refreshes the status after a change; the page follows it.
            .onChange(of: memory.status) { _, status in
                guard let status, let fresh = status.providers.first(where: { $0.name == provider.name }) else { return }
                provider.update(provider: fresh, active: status.active == fresh.name)
            }
    }
}

/// One provider: what it is, whether it can load, its settings, and Use / Save and Use.
struct MemoryProviderView: View {
    @Bindable var model: MemoryProviderViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section {
                if !model.provider.description.isEmpty {
                    Text(model.provider.description).font(.subheadline)
                }
                LabeledContent("Status") {
                    HStack(spacing: Theme.Spacing.xs) {
                        Circle().fill(model.provider.readiness.color).frame(width: 8, height: 8)
                        Text(model.isActive ? "In use" : model.provider.readiness.title)
                    }
                }
                if let reason = model.unavailableReason {
                    Text(reason).font(.subheadline).foregroundStyle(.secondary)
                }
                if !model.provider.requiredEnvironment.isEmpty, model.provider.readiness == .needsConfig {
                    Text("Needs \(model.provider.requiredEnvironment.joined(separator: ", ")).")
                        .font(.subheadline).foregroundStyle(Theme.ink2)
                }
            }
            .graphiteCard()

            switch model.loadState {
            case .idle, .loading:
                Section { ProgressView().frame(maxWidth: .infinity) }.graphiteCard()
            case .failed(let message):
                Section {
                    Text(message).foregroundStyle(.secondary)
                    Button("Try Again") { Task { await model.load() } }
                }
                .graphiteCard()
            case .loaded:
                if !model.visibleFields.isEmpty {
                    Section {
                        ForEach(model.visibleFields) { field in
                            MemoryProviderFieldRow(field: field, text: binding(for: field))
                        }
                    } header: {
                        GraphiteHeader("Settings")
                    }
                    .graphiteCard()
                }
            }

            Section {
                if model.canSave, !model.visibleFields.isEmpty {
                    Button(model.isActive ? "Save" : "Save and Use") { Task { _ = await model.saveAndUse() } }
                        .accessibilityIdentifier("memory.provider.save")
                } else if model.canUseAsIs {
                    Button("Use This Provider") { Task { _ = await model.use() } }
                        .accessibilityIdentifier("memory.provider.use")
                }
                if model.isActive {
                    Button("Use Built-in Memory Only", role: .destructive) { Task { await switchOff() } }
                        .accessibilityIdentifier("memory.provider.off")
                }
            } footer: {
                if let notice = model.notice {
                    Text(notice)
                } else if let error = model.error {
                    Text(error).foregroundStyle(.red).accessibilityIdentifier("memory.provider.error")
                }
            }
            .graphiteCard()
            .disabled(model.isSaving)
        }
        .graphiteForm()
        .navigationTitle(model.title)
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.load() }
        .accessibilityIdentifier("memory.provider.page")
    }

    private func binding(for field: MemoryProviderField) -> Binding<String> {
        Binding(get: { model.values[field.key] ?? "" }, set: { model.values[field.key] = $0 })
    }

    private func switchOff() async {
        _ = await model.deactivate()
    }
}

/// One setting of a provider, by its kind.
private struct MemoryProviderFieldRow: View {
    let field: MemoryProviderField
    @Binding var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
            control
            if !field.description.isEmpty {
                Text(field.description).font(.footnote).foregroundStyle(Theme.ink2)
            }
        }
        .accessibilityIdentifier("memory.field.\(field.key)")
    }

    @ViewBuilder private var control: some View {
        switch field.kind {
        case .secret:
            SecureField(field.label, text: $text, prompt: Text(field.isSet ? "Saved. Type to replace" : prompt))
                .textContentType(.password)
        case .boolean:
            Toggle(field.label, isOn: Binding(get: { text == "true" }, set: { text = $0 ? "true" : "false" }))
                .graphiteListToggle()
        case .select:
            Picker(field.label, selection: $text) {
                ForEach(field.options, id: \.value) { Text($0.label).tag($0.value) }
            }
        case .integer:
            LabeledContent(field.label) {
                TextField(field.label, text: $text, prompt: Text(prompt))
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
            }
        case .number:
            LabeledContent(field.label) {
                TextField(field.label, text: $text, prompt: Text(prompt))
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
            }
        case .text:
            LabeledContent(field.label) {
                TextField(field.label, text: $text, prompt: Text(prompt))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .multilineTextAlignment(.trailing)
            }
        }
    }

    private var prompt: String { field.placeholder.isEmpty ? (field.isRequired ? "Required" : "Optional") : field.placeholder }
}
