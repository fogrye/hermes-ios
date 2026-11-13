import HermesCore
import SwiftUI

extension CronEditorModel: Identifiable {
    nonisolated var id: ObjectIdentifier { ObjectIdentifier(self) }
}

/// The create / edit sheet of a scheduled job (Desktop's editor: agent, name, prompt, frequency with a time, delivery,
/// model, missed-run policy; a blueprint swaps name, prompt and schedule for its own form).
struct CronEditorView: View {
    @Bindable var model: CronEditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var isPickingModel = false
    @FocusState private var focus: Field?

    private enum Field: Hashable { case name, prompt, custom }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                Form {
                if !model.isEditing, !model.blueprints.isEmpty { startFromSection }
                agentSection
                if let blueprint = model.blueprint {
                    blueprintSection(blueprint)
                } else {
                    jobSection
                    scheduleSection
                    optionsSection
                }
                if let message = model.errorMessage {
                    Section {
                        Text(message)
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("cron.editor.error")
                    }
                }
                }
                .onChange(of: focus) { _, field in
                    // A phone on its side leaves a field a strip above the keyboard: the row is brought to the middle of it.
                    guard let field else { return }
                    // The keyboard's inset arrives a beat after the focus: the scroll waits for it.
                    Task {
                        try? await Task.sleep(for: .milliseconds(400))
                        guard focus == field else { return }
                        withAnimation(.smooth(duration: 0.25)) { proxy.scrollTo(field, anchor: .center) }
                    }
                }
            }
            .navigationTitle(model.title)
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(model.isSaving)
                        .accessibilityIdentifier("cron.editor.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    if model.isSaving {
                        ProgressView()
                    } else {
                        Button(model.saveTitle) { Task { await save() } }
                            .accessibilityIdentifier("cron.editor.save")
                    }
                }
            }
            .interactiveDismissDisabled(model.isSaving)
            .task { await model.load() }
            .onChange(of: model.values.profile) { Task { await model.agentChanged() } }
            .sheet(isPresented: $isPickingModel) {
                ModelPickerSheet(
                    mode: .cronJob, catalog: model.catalog, profile: model.values.profile,
                    current: CurrentModel(provider: model.values.model?.provider, model: model.values.model?.model),
                    filter: model.filter, onPick: { model.values.model = $0 }
                )
            }
        }
        .accessibilityIdentifier("cron.editor")
    }

    private func save() async {
        focus = nil
        if await model.save() != nil { dismiss() }
    }

    // MARK: Sections

    private var startFromSection: some View {
        Section {
            Picker("Start from", selection: $model.blueprint) {
                Text("Custom job").tag(CronBlueprint?.none)
                ForEach(model.blueprints) { blueprint in
                    Text(blueprint.title).tag(CronBlueprint?.some(blueprint))
                }
            }
            .accessibilityIdentifier("cron.editor.startFrom")
        }
    }

    @ViewBuilder private var agentSection: some View {
        Section("Agent") {
            if model.isEditing {
                LabeledContent("Agent") { Text(model.agentTitle) }
                    .accessibilityIdentifier("cron.editor.agent")
            } else {
                Picker("Agent", selection: $model.values.profile) {
                    ForEach(model.agentChoices, id: \.title) { choice in
                        Text(choice.title).tag(choice.profile)
                    }
                }
                .accessibilityIdentifier("cron.editor.agent")
            }
        }
    }

    private var jobSection: some View {
        Section {
            TextField("Morning briefing", text: $model.values.name)
                .focused($focus, equals: .name)
                .id(Field.name)
                .accessibilityIdentifier("cron.editor.name")
            TextField("Prompt", text: $model.values.prompt, axis: .vertical)
                .lineLimit(4...12)
                .focused($focus, equals: .prompt)
                .id(Field.prompt)
                .accessibilityIdentifier("cron.editor.prompt")
        } header: {
            Text("Job")
        } footer: {
            if let problem = model.promptProblem {
                Text(problem).foregroundStyle(.red).accessibilityIdentifier("cron.editor.promptProblem")
            } else if model.isScriptOnly {
                Text("This job runs a script. A prompt is optional.")
            }
        }
    }

    private var scheduleSection: some View {
        Section {
            Picker("Frequency", selection: $model.values.schedule.frequency) {
                ForEach(CronFrequency.allCases) { frequency in
                    Text(frequency.title).tag(frequency)
                }
            }
            .accessibilityIdentifier("cron.editor.frequency")
            if model.values.schedule.frequency.usesTime {
                DatePicker("Time", selection: timeBinding, displayedComponents: .hourAndMinute)
                    .accessibilityIdentifier("cron.editor.time")
            }
            if model.values.schedule.frequency == .custom {
                TextField("0 9 * * * or weekdays at 9am", text: $model.values.schedule.custom)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focus, equals: .custom)
                    .id(Field.custom)
                    .accessibilityIdentifier("cron.editor.custom")
            }
        } header: {
            Text("Schedule")
        } footer: {
            if let problem = model.scheduleProblem {
                Text(problem).foregroundStyle(.red).accessibilityIdentifier("cron.editor.scheduleProblem")
            } else if let preview = model.schedulePreview {
                Text(preview)
            } else if model.values.schedule.frequency == .custom {
                Text("A cron expression, or plain words like “every 2h” or “weekdays at 9am”.")
            }
        }
    }

    private var optionsSection: some View {
        Section {
            Picker("Deliver to", selection: $model.values.deliver) {
                ForEach(model.deliverOptions) { target in
                    Text(target.name).tag(target.id)
                }
            }
            .accessibilityIdentifier("cron.editor.deliver")
            if !model.isScriptOnly {
                Button { isPickingModel = true } label: {
                    LabeledContent("Model") {
                        Text(model.modelTitle).foregroundStyle(.secondary)
                    }
                }
                .foregroundStyle(.primary)
                .accessibilityIdentifier("cron.editor.model")
                if model.values.model != nil {
                    Button("Use the default model", role: .destructive) { model.values.model = nil }
                        .accessibilityIdentifier("cron.editor.model.reset")
                }
            }
            Picker("Missed runs", selection: $model.values.catchUp) {
                Text("Server default").tag(Bool?.none)
                Text("Catch up once").tag(Bool?.some(true))
                Text("Skip them").tag(Bool?.some(false))
            }
            .accessibilityIdentifier("cron.editor.catchUp")
        } footer: {
            Text("Missed runs are the ones that came due while Hermes was not running.")
        }
    }

    // MARK: Blueprint

    @ViewBuilder private func blueprintSection(_ blueprint: CronBlueprint) -> some View {
        Section {
            ForEach(blueprint.fields) { field in
                blueprintField(field)
            }
        } header: {
            Text(blueprint.title)
        } footer: {
            Text(blueprint.description)
        }
        .accessibilityIdentifier("cron.editor.blueprint")
    }

    @ViewBuilder private func blueprintField(_ field: CronBlueprint.Field) -> some View {
        switch field.kind {
        case .text:
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Text(field.label).font(.subheadline).foregroundStyle(.secondary)
                TextField(field.label, text: blueprintBinding(field.name), axis: .vertical)
                    .lineLimit(1...6)
            }
            .accessibilityIdentifier("cron.editor.field.\(field.name)")
        case .time:
            DatePicker(field.label, selection: blueprintTimeBinding(field.name), displayedComponents: .hourAndMinute)
                .accessibilityIdentifier("cron.editor.field.\(field.name)")
        case .weekdays, .enum:
            Picker(field.label, selection: blueprintBinding(field.name)) {
                ForEach(field.options, id: \.self) { option in
                    Text(Self.optionTitle(option)).tag(option)
                }
            }
            .accessibilityIdentifier("cron.editor.field.\(field.name)")
        }
    }

    private func blueprintBinding(_ name: String) -> Binding<String> {
        Binding(get: { model.blueprintValues[name] ?? "" }, set: { model.blueprintValues[name] = $0 })
    }

    private func blueprintTimeBinding(_ name: String) -> Binding<Date> {
        Binding(
            get: {
                let parts = (model.blueprintValues[name] ?? "").split(separator: ":").compactMap { Int($0) }
                return Self.date(hour: parts.first ?? 8, minute: parts.count > 1 ? parts[1] : 0)
            },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                model.blueprintValues[name] = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
            }
        )
    }

    private static func optionTitle(_ option: String) -> String {
        switch option {
        case "origin": "Origin chat"
        case "local": "Local (save only)"
        case "everyday": "Every day"
        case "weekdays": "Weekdays"
        case "weekends": "Weekends"
        default:
            if option.hasPrefix("bot-chat:") { "Bot Chat (\(option.dropFirst("bot-chat:".count)))" } else { option.capitalized }
        }
    }

    // MARK: Time

    private var timeBinding: Binding<Date> {
        Binding(
            get: { Self.date(hour: model.values.schedule.hour, minute: model.values.schedule.minute) },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                model.values.schedule.hour = parts.hour ?? 9
                model.values.schedule.minute = parts.minute ?? 0
            }
        )
    }

    private static func date(hour: Int, minute: Int) -> Date {
        Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: Date()) ?? Date()
    }
}

extension CronEditorModel {
    /// The agents a new job can belong to: Hermes first, then the others by name.
    var agentChoices: [(profile: String?, title: String)] {
        var choices: [(profile: String?, title: String)] = [(nil, agents.first(where: \.isDefault)?.title ?? "Hermes")]
        for bot in agents where !bot.isDefault { choices.append((bot.name, bot.title)) }
        return choices
    }
}
