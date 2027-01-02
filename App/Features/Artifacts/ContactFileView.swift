import Contacts
import ContactsUI
import HermesCore
import SwiftUI

/// A contact file (`.vcf`) as the system's own contact page. A file with several contacts is a list of their names, each of
/// which opens its page. Parsing a card needs no access to the reader's contacts.
struct ContactFileView: View {
    enum Source {
        /// What a tool wrote or a block of a reply.
        case text(String)
        /// A copy on this device.
        case file(URL)
        case host(FilesStore)
    }

    let entry: FileEntry
    let source: Source

    @State private var phase: Phase = .loading
    @State private var attempt = 0

    private enum Phase {
        case loading
        case contacts([CNContact])
        case unreadable
        case failed(String)
    }

    var body: some View {
        Group {
            switch phase {
            case .loading:
                FileLoadingView(entry: entry)
            case let .contacts(contacts):
                if contacts.count == 1 {
                    SystemContactView(contact: contacts[0])
                } else {
                    list(contacts)
                }
            case .unreadable:
                ContentUnavailableView(
                    "Can't Read Contact", systemImage: "person.crop.circle.badge.questionmark",
                    description: Text("This file isn't a valid contact card. Show Source in the menu shows its text.")
                )
            case let .failed(message):
                FileFailureView(entry: entry, message: message) {
                    phase = .loading
                    attempt += 1
                }
            }
        }
        .task(id: attempt) { await load() }
        .onDisappear {
            if case let .host(store) = source, case .loading = phase { store.cancelDownload(entry.path) }
        }
    }

    private func list(_ contacts: [CNContact]) -> some View {
        List(Array(contacts.enumerated()), id: \.offset) { _, contact in
            NavigationLink(ContactFile.name(of: contact)) {
                SystemContactView(contact: contact)
                    .navigationBarTitleDisplayMode(.inline)
            }
        }
        .accessibilityIdentifier("artifacts.detail.contacts")
    }

    private func load() async {
        guard case .loading = phase else { return }
        do {
            let contacts: [CNContact]
            switch source {
            case let .text(text):
                contacts = try await Self.parse { Data(text.utf8) }
            case let .file(url):
                contacts = try await Self.parse { try Data(contentsOf: url) }
            case let .host(store):
                let url = try await store.download(entry)
                contacts = try await Self.parse {
                    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
                    return try Data(contentsOf: url)
                }
            }
            phase = contacts.isEmpty ? .unreadable : .contacts(contacts)
        } catch is CancellationError {
            guard !Task.isCancelled else { return }
            phase = .failed("The download was cancelled.")
        } catch {
            phase = .failed(FilesErrorText.describe(error))
        }
    }

    /// What the parse hands to the main actor: the SDK does not mark `CNContact` as `Sendable`.
    nonisolated private struct Parsed: @unchecked Sendable { // `CNContact` is immutable and documented as thread-safe
        let contacts: [CNContact]
    }

    private static func parse(_ data: @escaping @Sendable () throws -> Data) async throws -> [CNContact] {
        try await Task.detached(priority: .userInitiated) {
            Parsed(contacts: ContactFile.contacts(in: try data()))
        }.value.contacts
    }
}

nonisolated enum ContactFile {
    /// The contacts of a vCard file; empty when it is not one.
    static func contacts(in data: Data) -> [CNContact] {
        (try? CNContactVCardSerialization.contacts(with: data)) ?? []
    }

    /// A person's name, else the company, else the first address or number the card has.
    static func name(of contact: CNContact) -> String {
        if let name = CNContactFormatter.string(from: contact, style: .fullName), !name.isEmpty { return name }
        if !contact.organizationName.isEmpty { return contact.organizationName }
        return contact.emailAddresses.first.map { $0.value as String }
            ?? contact.phoneNumbers.first?.value.stringValue
            ?? "No Name"
    }
}

/// The system's page of a contact that is not in the reader's address book: call, write, and add it to Contacts. Its
/// background runs to the edges of the screen; its rows keep clear of the Dynamic Island themselves.
private struct SystemContactView: View {
    let contact: CNContact

    var body: some View {
        ContactController(contact: contact)
            .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
    }
}

private struct ContactController: UIViewControllerRepresentable {
    let contact: CNContact

    /// In a navigation controller of its own, with the bar hidden: the contact page puts a back button into the bar it finds,
    /// which would be a second one beside the app's.
    func makeUIViewController(context: Context) -> UINavigationController {
        let controller = CNContactViewController(forUnknownContact: contact)
        controller.contactStore = CNContactStore()
        controller.allowsEditing = false
        let navigation = UINavigationController(rootViewController: controller)
        navigation.isNavigationBarHidden = true
        return navigation
    }

    func updateUIViewController(_ controller: UINavigationController, context: Context) {}
}
