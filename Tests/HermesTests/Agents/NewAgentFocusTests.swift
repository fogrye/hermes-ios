import HermesCore
import SwiftUI
import Testing
import UIKit

@testable import Hermes

/// The New Agent sheet opens with the keyboard on the name, upright and on its side; on its side the name is the first row,
/// where the keyboard leaves it room.
@MainActor
struct NewAgentFocusTests {
    private func makeModel() async -> NewAgentViewModel {
        let gateway = FakeGateway()
        gateway.update { $0.bots = [AgentPageViewModelTests.bot("default", isDefault: true)] }
        let bots = BotsViewModel(gateway: gateway)
        await bots.loadIfNeeded()
        return NewAgentViewModel(
            gateway: gateway, bots: bots, catalog: ModelCatalog(dashboard: FakeDashboard()), filter: .ephemeral(), cloneFrom: nil
        )
    }

    /// The Name field, by its placeholder ("Optional": the label "Name" is a separate Text beside it).
    private func nameField(in view: UIView) -> UITextField? {
        if let field = view as? UITextField, field.placeholder == "Optional" { return field }
        for child in view.subviews {
            if let found = nameField(in: child) { return found }
        }
        return nil
    }

    /// Opens the sheet in a window of `size`, waits for the name to have the keyboard, and returns where it is.
    private func open(_ sizeClass: UserInterfaceSizeClass, size: CGSize) async throws -> (isFirstResponder: Bool, minY: CGFloat) {
        let model = await makeModel()
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = UIHostingController(
            rootView: NewAgentView(model: model, onCreated: { _, _ in }).environment(\.verticalSizeClass, sizeClass)
        )
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        var field: UITextField?
        _ = await eventually(timeout: .seconds(10)) {
            field = self.nameField(in: window)
            return field?.isFirstResponder == true
        }
        let name = try #require(field, "no name field")
        return (name.isFirstResponder, name.convert(name.bounds, to: window).minY)
    }

    @Test("the sheet opens with the keyboard on the name, upright and on its side")
    func opensOnTheName() async throws {
        let upright = try await open(.regular, size: CGSize(width: 402, height: 874))
        #expect(upright.isFirstResponder, "upright")
        let sideways = try await open(.compact, size: CGSize(width: 844, height: 390))
        #expect(sideways.isFirstResponder, "on its side")
    }

    @Test("on its side the name is the first row: it is where the keyboard leaves room, not below the avatar card")
    func nameComesFirstOnItsSide() async throws {
        let upright = try await open(.regular, size: CGSize(width: 402, height: 874))
        let sideways = try await open(.compact, size: CGSize(width: 844, height: 390))
        #expect(sideways.minY < upright.minY - 150, "on its side the name is at y \(sideways.minY), upright at \(upright.minY)")
    }

    @Test("only a window that is short puts the name first")
    func order() {
        #expect(NewAgentView.leadsWithIdentity(verticalSizeClass: .compact))
        #expect(!NewAgentView.leadsWithIdentity(verticalSizeClass: .regular))
        #expect(!NewAgentView.leadsWithIdentity(verticalSizeClass: nil))
    }
}
