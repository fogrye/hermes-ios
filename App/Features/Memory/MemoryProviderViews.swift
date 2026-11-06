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
        case .ready: .green
        case .needsConfig: .orange
        case .unavailable, .missing: .red
        case .unknown: .secondary
        }
    }
}

/// The memory providers the host offers: built-in memory only, or one external provider on top of it.
struct MemoryProvidersView: View {
    @Bindable var model: MemoryViewModel

    var body: some View {
        List {
            Section {
                Button {
                    Task { await model.selectProvider("") }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                            Text("Built-in only").foregroundStyle(.primary)
                            Text("MEMORY.md and USER.md, nothing else").font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if (model.status?.active ?? model.settings?.provider ?? "").isEmpty {
                            Image(systemName: "checkmark").foregroundStyle(Color.accentColor).fontWeight(.semibold)
                        }
                    }
                }
                .disabled(model.isSelectingProvider)
                .accessibilityIdentifier("memory.provider.builtin")
            }

            Section {
                if let providers = model.status?.providers, !providers.isEmpty {
                    ForEach(providers) { provider in
                        NavigationLink {
                            MemoryProviderHost(model: model, provider: provider)
                        } label: {
                            providerRow(provider)
                        }
                        .accessibilityIdentifier("memory.provider.\(provider.name)")
                    }
                } else if model.status == nil {
                    ProgressView().frame(maxWidth: .infinity)
                } else {
                    Text("This Hermes host has no memory providers.").foregroundStyle(.secondary)
                }
            } header: {
                Text("Providers")
            } footer: {
                Text("A provider adds its own recall to the built-in files. It never replaces them.")
            }
        }
        .navigationTitle("Memory Provider")
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.reloadProviderState() }
        .toast($model.toast)
        .accessibilityIdentifier("memory.providers")
    }

    private func providerRow(_ provider: MemoryProviderStatus) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                Text(provider.name)
                HStack(spacing: Theme.Spacing.xs) {
                    Circle().fill(provider.readiness.color).frame(width: 7, height: 7)
                    Text(provider.readiness.title).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if model.status?.active == provider.name {
                Image(systemName: "checkmark").foregroundStyle(Color.accentColor).fontWeight(.semibold)
                    .accessibilityLabel("In use")
            }
        }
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
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }

            switch model.loadState {
            case .idle, .loading:
                Section { ProgressView().frame(maxWidth: .infinity) }
            case .failed(let message):
                Section {
                    Text(message).foregroundStyle(.secondary)
                    Button("Try Again") { Task { await model.load() } }
                }
            case .loaded:
                if !model.visibleFields.isEmpty {
                    Section("Settings") {
                        ForEach(model.visibleFields) { field in
                            MemoryProviderFieldRow(field: field, text: binding(for: field))
                        }
                    }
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
            .disabled(model.isSaving)
        }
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
                Text(field.description).font(.footnote).foregroundStyle(.secondary)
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
