import HermesCore
import SwiftUI

/// The room's settings: members, name, purpose and notes, who answers a message that names nobody, and disband.
struct RoomDetailsView: View {
    @Bindable var model: RoomViewModel

    @Environment(\.dismiss) private var dismiss
    @State private var purpose = ""
    @State private var notes = ""
    @State private var routing: RoomRouting = .everyone
    @State private var leadMemberID = ""
    @State private var loadedContext = false
    @State private var newName = ""
    @State private var showsRename = false
    @State private var confirmsDisband = false
    @State private var isSaving = false

    private var draftContext: RoomContext {
        RoomContext(purpose: purpose, notes: notes, routing: routing, leadMemberID: leadMemberID.isEmpty ? nil : leadMemberID)
    }

    private var notesBytes: Int { draftContext.notesByteCount }

    private var isDirty: Bool {
        let trimmed = RoomContext(
            purpose: purpose.trimmingCharacters(in: .whitespacesAndNewlines), notes: notes.trimmingCharacters(in: .whitespacesAndNewlines),
            routing: routing, leadMemberID: routing == .lead ? draftContext.leadMemberID : nil
        )
        return trimmed != (model.context ?? RoomContext())
    }

    var body: some View {
        NavigationStack {
            Form {
                nameSection
                membersSection
                purposeSection
                routingSection
                disbandSection
            }
            .navigationTitle("Group Chat")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("room.details.done")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }
                        .disabled(!isDirty || isSaving || notesBytes > RoomContext.maxNotesBytes)
                        .accessibilityIdentifier("room.details.save")
                }
            }
            .toast($model.toast)
            .onAppear(perform: loadContext)
            .onChange(of: model.context) { _, _ in if !isDirty { loadedContext = false; loadContext() } }
            .alert("Rename Group Chat", isPresented: $showsRename) {
                TextField("Name", text: $newName)
                Button("Cancel", role: .cancel) {}
                Button("Rename") { Task { await model.rename(to: newName) } }
            }
            .confirmationDialog("Disband this group chat?", isPresented: $confirmsDisband, titleVisibility: .visible) {
                Button("Disband Group Chat", role: .destructive) {
                    Task { if await model.disband() { dismiss() } }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Its messages are deleted for everyone. The bots keep their own chats.")
            }
        }
        .presentationDetents([.large])
        .accessibilityIdentifier("room.details.sheet")
    }

    private func loadContext() {
        guard !loadedContext else { return }
        let context = model.context ?? RoomContext()
        purpose = context.purpose
        notes = context.notes
        routing = context.routing
        leadMemberID = context.leadMemberID ?? ""
        loadedContext = model.context != nil
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        if await model.saveContext(draftContext) { dismiss() }
    }

    // MARK: Sections

    private var nameSection: some View {
        Section {
            Button {
                newName = model.title
                showsRename = true
            } label: {
                LabeledContent("Name", value: model.title)
            }
            .foregroundStyle(.primary)
            .accessibilityIdentifier("room.details.rename")
        }
    }

    private var membersSection: some View {
        Section("Members") {
            ForEach(model.memberStatuses) { status in
                HStack(spacing: Theme.Spacing.m) {
                    MemberAvatar(member: status.member, resolver: model.resolver, size: 36)
                    VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                        Text(model.title(for: status.member)).font(.body)
                        Text("@\(status.member.handle)").font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    memberBadge(status)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("room.member.\(status.member.handle)")
            }
        }
    }

    @ViewBuilder
    private func memberBadge(_ status: RoomMemberStatus) -> some View {
        switch status.kind {
        case .working:
            HStack(spacing: Theme.Spacing.xs) {
                StatusDot(color: Theme.working, pulsing: true, size: 7)
                Text("Working").font(.caption).foregroundStyle(.secondary)
            }
        case .queued:
            Text("Waiting").font(.caption).foregroundStyle(.secondary)
        case .failed:
            Label("Failed", systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.red)
        case .idle:
            EmptyView()
        }
    }

    private var purposeSection: some View {
        Section {
            TextField("What is this group for?", text: $purpose, axis: .vertical)
                .lineLimit(1...4)
                .accessibilityIdentifier("room.details.purpose")
            TextField("Notes every member reads", text: $notes, axis: .vertical)
                .lineLimit(2...8)
                .accessibilityIdentifier("room.details.notes")
        } header: {
            Text("Purpose and Notes")
        } footer: {
            Text("Every member's turn carries these. \(notesBytes) of \(RoomContext.maxNotesBytes) bytes.")
                .foregroundStyle(notesBytes > RoomContext.maxNotesBytes ? Color.red : Color.secondary)
        }
    }

    private var routingSection: some View {
        Section {
            Picker("Who answers", selection: $routing) {
                Text("Everyone").tag(RoomRouting.everyone)
                Text("The lead").tag(RoomRouting.lead)
                Text("Pick automatically").tag(RoomRouting.auto)
            }
            .accessibilityIdentifier("room.details.routing")
            if routing == .lead {
                Picker("Lead", selection: $leadMemberID) {
                    Text("Choose…").tag("")
                    ForEach(model.members) { member in
                        Text(model.title(for: member)).tag(member.memberID)
                    }
                }
                .accessibilityIdentifier("room.details.lead")
            }
        } header: {
            Text("A Message That Names Nobody")
        } footer: {
            Text("Mentioning a member always reaches that member. @all reaches everyone.")
        }
    }

    private var disbandSection: some View {
        Section {
            Button("Disband Group Chat", role: .destructive) { confirmsDisband = true }
                .accessibilityIdentifier("room.details.disband")
        }
    }
}
