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
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if !model.isEditing, !model.blueprints.isEmpty { startFromSection }
                        if let blueprint = model.blueprint {
                            agentSection
                            blueprintSection(blueprint)
                        } else {
                            jobSection
                            scheduleSection
                            optionsSection
                        }
                        if let message = model.errorMessage {
                            Text(message)
                                .font(.footnote).foregroundStyle(Theme.dangerInk)
                                .padding(.horizontal, 4)
                                .accessibilityIdentifier("cron.editor.error")
                        }
                    }
                    .frame(maxWidth: Theme.Layout.columnWidth)
                    .padding(.horizontal, Theme.Spacing.l)
                    .padding(.top, 8)
                    .padding(.bottom, Theme.Spacing.xl)
                    .frame(maxWidth: .infinity)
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
            .background(Theme.ground)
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
                            .buttonStyle(.glassProminent)
                            .tint(Theme.signal)
                            .onAccentLabel()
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

    // MARK: Pieces

    /// A row of a card with a fixed label column ("Name", "Agent") and the control after it.
    private func labeledRow<Control: View>(_ label: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 8) {
            Text(label).font(.subheadline).foregroundStyle(Theme.ink2).frame(width: 76, alignment: .leading)
            control()
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
    }

    /// A row of the options card: title, the chosen value, a down chevron.
    private func optionRow(_ title: String, value: String, mono: Bool = false) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.subheadline).foregroundStyle(Theme.ink2).frame(maxWidth: .infinity, alignment: .leading)
            Text(value).font(mono ? Font.meta(.subheadline).weight(.medium) : Font.subheadline.weight(.medium))
                .foregroundStyle(Theme.ink).lineLimit(1)
            Image(systemName: "chevron.down").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.ink3)
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, minHeight: 46)
        .contentShape(Rectangle())
    }

    // MARK: Sections

    private var startFromSection: some View {
        GraphiteCard {
            Menu {
                Picker("Start from", selection: $model.blueprint) {
                    Text("Custom job").tag(CronBlueprint?.none)
                    ForEach(model.blueprints) { blueprint in
                        Text(blueprint.title).tag(CronBlueprint?.some(blueprint))
                    }
                }
            } label: {
                optionRow("Start from", value: model.blueprint?.title ?? "Custom job")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("cron.editor.startFrom")
        }
    }

    /// The agent row: its avatar and name; a menu for a new job, fixed for an existing one.
    @ViewBuilder private var agentRow: some View {
        let content = HStack(spacing: 8) {
            if let agent = model.selectedAgent {
                AvatarView(name: agent.title, image: nil, look: AvatarLook(agent), size: 22)
            }
            Text(model.agentTitle).font(.callout.weight(.medium)).foregroundStyle(Theme.ink)
            Spacer(minLength: 0)
            if !model.isEditing {
                Image(systemName: "chevron.down").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.ink3)
            }
        }
        if model.isEditing {
            labeledRow("Agent") { content }.accessibilityIdentifier("cron.editor.agent")
        } else {
            Menu {
                Picker("Agent", selection: $model.values.profile) {
                    ForEach(model.agentChoices, id: \.title) { choice in
                        Text(choice.title).tag(choice.profile)
                    }
                }
            } label: {
                labeledRow("Agent") { content }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("cron.editor.agent")
        }
    }

    private var agentSection: some View {
        GraphiteCard { agentRow }
    }

    private var jobSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            GraphiteCard {
                labeledRow("Name") {
                    TextField("Morning briefing", text: $model.values.name)
                        .font(.callout)
                        .focused($focus, equals: .name)
                        .accessibilityIdentifier("cron.editor.name")
                }
                .id(Field.name)
                agentRow
                TextField("Prompt", text: $model.values.prompt, axis: .vertical)
                    .font(.subheadline)
                    .lineSpacing(3)
                    .lineLimit(3...12)
                    .focused($focus, equals: .prompt)
                    .padding(.horizontal, 14).padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .id(Field.prompt)
                    .accessibilityIdentifier("cron.editor.prompt")
            }
            if let problem = model.promptProblem {
                Text(problem).font(.caption).foregroundStyle(Theme.dangerInk).padding(.horizontal, 4)
                    .accessibilityIdentifier("cron.editor.promptProblem")
            } else if model.isScriptOnly {
                Text("This job runs a script. A prompt is optional.").font(.caption).foregroundStyle(Theme.ink3).padding(.horizontal, 4)
            }
        }
    }

    private static let frequencies: [(id: CronFrequency, title: String)] = [
        (.daily, "Daily"), (.weekdays, "Weekdays"), (.weekly, "Weekly"), (.custom, "Custom")
    ]

    private var frequencyBinding: Binding<CronFrequency> {
        Binding(
            get: { model.values.schedule.frequency },
            set: { frequency in
                var schedule = model.values.schedule
                if frequency == .custom, schedule.custom.isEmpty { schedule.custom = schedule.expression }
                schedule.frequency = frequency
                model.values.schedule = schedule
            }
        )
    }

    private var scheduleSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                GraphiteHeader("Schedule")
                Spacer()
                if let next = model.nextRunText() {
                    Text("next: \(next)").font(Font.meta(.caption).weight(.medium)).foregroundStyle(Theme.ink)
                } else if let preview = model.schedulePreview {
                    Text(preview).font(Font.meta(.caption).weight(.medium)).foregroundStyle(Theme.ink)
                }
            }
            .padding(.horizontal, 4)
            VStack(spacing: 12) {
                GraphiteSegmented(
                    items: Self.frequencies, selection: frequencyBinding, fontSize: 13, trackRadius: 11, thumbRadius: 8,
                    identifier: "cron.editor.frequency"
                )
                if model.values.schedule.frequency.usesTime {
                    HStack(spacing: 12) {
                        Text("Time").font(.subheadline).foregroundStyle(Theme.ink2).frame(maxWidth: .infinity, alignment: .leading)
                        timeButton
                    }
                    dayChips
                }
                if model.values.schedule.frequency == .custom {
                    TextField("0 9 * * * or weekdays at 9am", text: $model.values.schedule.custom)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focus, equals: .custom)
                        .font(Font.meta(.body))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 40)
                        .background(Theme.fill, in: RoundedRectangle(cornerRadius: 12))
                        .id(Field.custom)
                        .accessibilityIdentifier("cron.editor.custom")
                }
            }
            .padding(12)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.hairline, lineWidth: 1))
            if let problem = model.scheduleProblem {
                Text(problem).font(.caption).foregroundStyle(Theme.dangerInk).padding(.horizontal, 4)
                    .accessibilityIdentifier("cron.editor.scheduleProblem")
            } else if model.values.schedule.frequency == .custom {
                Text("A cron expression, or plain words like \u{201C}every 2h\u{201D} or \u{201C}weekdays at 9am\u{201D}.")
                    .font(.caption).foregroundStyle(Theme.ink3).padding(.horizontal, 4)
            }
        }
    }

    /// The time, in SF Mono on a fill pill; the system's time picker sits invisibly over it.
    private var timeButton: some View {
        Text(String(format: "%02d:%02d", model.values.schedule.hour, model.values.schedule.minute))
            .font(Font.meta(.title3).weight(.medium))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 16)
            .frame(minHeight: 40)
            .background(Theme.fill, in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                DatePicker("Time", selection: timeBinding, displayedComponents: .hourAndMinute)
                    .labelsHidden()
                    .colorMultiply(.clear)
                    .accessibilityIdentifier("cron.editor.time")
            }
    }

    /// The days the preset runs on (Daily: all, Weekdays: Monday to Friday, Weekly: Monday).
    private var dayChips: some View {
        let on: Set<Int> = switch model.values.schedule.frequency {
        case .weekdays: [0, 1, 2, 3, 4]
        case .weekly: [0]
        default: Set(0..<7)
        }
        let letters = ["M", "T", "W", "T", "F", "S", "S"]
        return HStack(spacing: 4) {
            ForEach(0..<7, id: \.self) { day in
                Text(letters[day])
                    .font(.system(.caption, weight: .semibold))
                    .foregroundStyle(on.contains(day) ? Color(.systemBackground) : Theme.ink3)
                    .frame(maxWidth: .infinity, minHeight: 32)
                    .background(on.contains(day) ? Theme.ink : Theme.fill, in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.schedulePreview ?? "Days")
    }

    private var optionsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            GraphiteCard {
                Menu {
                    Picker("Deliver to", selection: $model.values.deliver) {
                        ForEach(model.deliverOptions) { target in
                            Text(target.name).tag(target.id)
                        }
                    }
                } label: {
                    let target = model.deliverOptions.first { $0.id == model.values.deliver }
                    optionRow("Deliver to", value: target?.name ?? model.values.deliver)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("cron.editor.deliver")
                if !model.isScriptOnly {
                    Button { isPickingModel = true } label: {
                        optionRow("Model", value: model.modelTitle)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("cron.editor.model")
                    if model.values.model != nil {
                        Button { model.values.model = nil } label: {
                            GraphiteRow(title: "Use the default model", titleColor: Theme.dangerInk) {}
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("cron.editor.model.reset")
                    }
                }
                Menu {
                    Picker("Missed runs", selection: $model.values.catchUp) {
                        Text("Server default").tag(Bool?.none)
                        Text("Catch up once").tag(Bool?.some(true))
                        Text("Skip them").tag(Bool?.some(false))
                    }
                } label: {
                    optionRow("Missed runs", value: Self.catchUpTitle(model.values.catchUp))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("cron.editor.catchUp")
            }
            Text("Missed runs are the ones that came due while Hermes was not running.")
                .font(.caption).foregroundStyle(Theme.ink3).padding(.horizontal, 4)
        }
    }

    private static func catchUpTitle(_ value: Bool?) -> String {
        switch value {
        case nil: "Server default"
        case true?: "Catch up once"
        case false?: "Skip them"
        }
    }

    // MARK: Blueprint

    @ViewBuilder private func blueprintSection(_ blueprint: CronBlueprint) -> some View {
        GraphiteGroup(title: blueprint.title, footer: blueprint.description) {
            ForEach(blueprint.fields) { field in
                blueprintField(field)
            }
        }
        .accessibilityIdentifier("cron.editor.blueprint")
    }

    @ViewBuilder private func blueprintField(_ field: CronBlueprint.Field) -> some View {
        switch field.kind {
        case .text:
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Text(field.label).font(.subheadline).foregroundStyle(Theme.ink2)
                TextField(field.label, text: blueprintBinding(field.name), axis: .vertical)
                    .lineLimit(1...6)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("cron.editor.field.\(field.name)")
        case .time:
            DatePicker(field.label, selection: blueprintTimeBinding(field.name), displayedComponents: .hourAndMinute)
                .padding(.horizontal, 14).frame(minHeight: 50)
                .accessibilityIdentifier("cron.editor.field.\(field.name)")
        case .weekdays, .enum:
            Menu {
                Picker(field.label, selection: blueprintBinding(field.name)) {
                    ForEach(field.options, id: \.self) { option in
                        Text(Self.optionTitle(option)).tag(option)
                    }
                }
            } label: {
                optionRow(field.label, value: Self.optionTitle(model.blueprintValues[field.name] ?? ""))
            }
            .buttonStyle(.plain)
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
