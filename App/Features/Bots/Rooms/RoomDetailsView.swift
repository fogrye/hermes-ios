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

    private static let grouping = IntegerFormatStyle<Int>.number.locale(Locale(identifier: "en_US"))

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
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    nameSection
                    membersSection
                    purposeSection
                    routingSection
                    disbandSection
                }
                .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 16)
            }
            .background(Theme.ground)
            .navigationTitle("Group Chat")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.accessibilityIdentifier("room.details.done")
                }
                ToolbarItem(placement: .confirmationAction) {
                    GraphiteSheetAction(title: "Save") { Task { await save() } }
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
        .tint(Theme.ink)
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
        GraphiteCard {
            Button {
                newName = model.title
                showsRename = true
            } label: {
                GraphiteRow(title: "Name") {
                    GraphiteValue(text: model.title).lineLimit(1)
                    GraphiteChevron()
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("room.details.rename")
        }
    }

    private var membersSection: some View {
        GraphiteGroup(title: "Members") {
            ForEach(model.memberStatuses) { status in
                HStack(spacing: 12) {
                    MemberAvatar(member: status.member, resolver: model.resolver, size: 32)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(model.title(for: status.member)).font(.callout).foregroundStyle(Theme.ink).lineLimit(1).fadeTruncation()
                        Text(handle(status.member)).font(Font.meta(.caption)).foregroundStyle(Theme.ink3).lineLimit(1).fadeTruncation()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    memberBadge(status)
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("room.member.\(status.member.handle)")
            }
        }
    }

    /// `@handle`, and `@handle · lead` for the member that answers when nobody is named.
    private func handle(_ member: RoomMember) -> String {
        let isLead = routing == .lead && !leadMemberID.isEmpty && member.memberID == leadMemberID
        return "@\(member.handle)" + (isLead ? " · lead" : "")
    }

    @ViewBuilder
    private func memberBadge(_ status: RoomMemberStatus) -> some View {
        switch status.kind {
        case .working:
            badge("Working", dot: Theme.working, text: Theme.ink2)
        case .queued:
            badge("Waiting", dot: Theme.checkRing, text: Theme.ink3)
        case .failed:
            badge("Failed", dot: Theme.dangerInk, text: Theme.dangerInk)
        case .idle:
            EmptyView()
        }
    }

    private func badge(_ word: String, dot: Color, text: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(dot).frame(width: 6, height: 6)
            Text(word).font(.caption).foregroundStyle(text)
        }
    }

    private var purposeSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            GraphiteHeader("Purpose and Notes").padding(.horizontal, 4)
            GraphiteCard {
                TextField("What is this group for?", text: $purpose, axis: .vertical)
                    .lineLimit(2...4)
                    .font(.callout).padding(.horizontal, 14).padding(.vertical, 12)
                    .accessibilityIdentifier("room.details.purpose")
                TextField("Notes every member reads", text: $notes, axis: .vertical)
                    .lineLimit(2...8)
                    .font(.callout).padding(.horizontal, 14).padding(.vertical, 12)
                    .accessibilityIdentifier("room.details.notes")
            }
            Text("Sent with every member’s turn. \(Text("\(notesBytes.formatted(Self.grouping)) of \(RoomContext.maxNotesBytes.formatted(Self.grouping))").font(Font.meta(.caption))) bytes.")
                .font(.footnote).lineSpacing(1)
                .foregroundStyle(notesBytes > RoomContext.maxNotesBytes ? Theme.dangerInk : Theme.ink3)
                .padding(.horizontal, 4)
        }
    }

    private var routingSection: some View {
        GraphiteCard {
            Menu {
                Picker("Who answers", selection: $routing) {
                    Text("Everyone").tag(RoomRouting.everyone)
                    Text("The lead").tag(RoomRouting.lead)
                    Text("Pick automatically").tag(RoomRouting.auto)
                }
            } label: {
                popUpRow("Who answers", value: routingTitle)
            }
            .accessibilityIdentifier("room.details.routing")
            if routing == .lead {
                Menu {
                    Picker("Lead", selection: $leadMemberID) {
                        Text("Choose…").tag("")
                        ForEach(model.members) { member in
                            Text(model.title(for: member)).tag(member.memberID)
                        }
                    }
                } label: {
                    popUpRow("Lead", value: model.members.first { $0.memberID == leadMemberID }.map(model.title(for:)) ?? "Choose…")
                }
                .accessibilityIdentifier("room.details.lead")
            }
        }
    }

    private var routingTitle: String {
        switch routing {
        case .everyone: "Everyone"
        case .lead: "The lead"
        case .auto: "Pick automatically"
        }
    }

    private func popUpRow(_ title: String, value: String) -> some View {
        GraphiteRow(title: title) {
            GraphiteValue(text: value).lineLimit(1)
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.chevron)
        }
    }

    private var disbandSection: some View {
        GraphiteCard {
            Button { confirmsDisband = true } label: {
                GraphiteRow(title: "Disband Group Chat", titleColor: Theme.dangerInk) { EmptyView() }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("room.details.disband")
        }
    }
}
