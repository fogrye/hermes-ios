import HermesShare
import SwiftUI

/// The sheet: where it goes, what is shared, an optional message, and the two ways to hand it over.
struct ShareSheetView: View {
    @Bindable var model: ShareModel
    @State private var path: [ShareRoute] = []

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                switch model.access {
                case .ready:
                    if model.savedWithoutOpening {
                        SavedNotice(model: model)
                    } else {
                        ShareForm(model: model)
                    }
                case .signedOut:
                    BlockedNotice(
                        model: model, symbol: "person.crop.circle.badge.exclamationmark", title: "Sign in to Hermes",
                        detail: "Open Hermes and sign in to your gateway, then share again."
                    )
                case .notSetUp:
                    BlockedNotice(
                        model: model, symbol: "arrow.up.forward.app", title: "Open Hermes first",
                        detail: "Open Hermes once and sign in. After that you can share to it from any app."
                    )
                }
            }
            .navigationTitle("Hermes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: model.cancel)
                        .disabled(model.isSending)
                }
            }
            .navigationDestination(for: ShareRoute.self) { _ in
                DestinationPicker(model: model) { path.removeAll() }
            }
        }
    }
}

enum ShareRoute: Hashable {
    case destination
}

/// Nobody to send to: signed out, or the app never ran.
private struct BlockedNotice: View {
    let model: ShareModel
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            Text(detail)
        } actions: {
            Button("Open Hermes") { Task { await model.openApp() } }
                .buttonStyle(.borderedProminent)
        }
    }
}

/// The share is in the App Group but the app could not be opened from here: it picks the share up when it is opened.
private struct SavedNotice: View {
    let model: ShareModel

    var body: some View {
        ContentUnavailableView {
            Label("Saved for Hermes", systemImage: "checkmark.circle")
        } description: {
            Text("Open Hermes to continue. It is waiting there.")
        } actions: {
            Button("Done", action: model.finish)
                .buttonStyle(.borderedProminent)
        }
    }
}

/// What is shared, and the message.
private struct ShareForm: View {
    @Bindable var model: ShareModel
    @FocusState private var messageFocused: Bool

    var body: some View {
        Form {
            Section("Send to") {
                NavigationLink(value: ShareRoute.destination) {
                    DestinationLabel(choice: model.destination, container: model.container)
                }
                .accessibilityIdentifier("share.destination")
            }
            if model.linkCount + model.textCount > 0 {
                Section("Shared") {
                    ForEach(0..<model.linkCount, id: \.self) { index in
                        LinkRow(link: model.link(at: index), isLoading: model.isReading)
                    }
                    ForEach(0..<model.textCount, id: \.self) { index in
                        TextRow(text: model.text(at: index), isLoading: model.isReading)
                    }
                }
            }
            if !model.attachmentSlots.isEmpty {
                Section("Attachments") {
                    AttachmentChips(model: model)
                        .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 0))
                }
            }
            Section("Message") {
                TextField("Add a message (optional)", text: $model.message, axis: .vertical)
                    .lineLimit(1...6)
                    .focused($messageFocused)
                    .accessibilityIdentifier("share.message")
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .disabled(model.isSending)
        .safeAreaInset(edge: .bottom) { ActionBar(model: model) }
    }
}

private struct ActionBar: View {
    let model: ShareModel

    var body: some View {
        HStack(spacing: 12) {
            Button {
                Task { await model.hand(autoSend: false) }
            } label: {
                Text("Open in Hermes").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("share.open")
            Button {
                Task { await model.hand(autoSend: true) }
            } label: {
                ZStack {
                    Text("Send").opacity(model.isSending ? 0 : 1)
                    if model.isSending { ProgressView() }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("share.send")
        }
        .controlSize(.large)
        .disabled(!model.canSend)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.bar)
    }
}
