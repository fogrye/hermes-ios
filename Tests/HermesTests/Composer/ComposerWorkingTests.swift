import HermesChat
import HermesCore
import SwiftUI
import Testing
import UIKit

@testable import Hermes

/// The chat's header says a turn runs; the composer says nothing: no "working 0:24" pill leads the context pills, and no row of
/// pills opens only for a running turn, so the composer is as tall before a turn as during it.
@MainActor
struct ComposerWorkingTests {
    private func height(running: Bool, withModel: Bool, width: CGFloat) async throws -> CGFloat {
        let model = ComposerViewModel(makeRecorder: { FakeVoiceRecorder() }, makeTranscriber: { FakeTranscriber(result: .success("")) })
        if withModel {
            let catalog = ModelCatalog(dashboard: FakeDashboard())
            await catalog.load(profile: nil)
            let controls = ModelControls(
                catalog: catalog, filter: .ephemeral(), profile: nil, gateway: FakeGateway(), model: "claude-opus-5"
            )
            controls.adopt(model: "claude-opus-5", provider: "anthropic", reasoningEffort: nil, fast: nil)
            model.modelControls = controls
        }
        model.isTurnRunning = running
        let actions = ComposerActions(
            send: {}, queue: {}, stop: {}, cancelEdit: {}, editQueued: { _ in }, deleteQueued: { _ in }, sendQueuedNow: { _ in },
            resumeQueue: {}, dismissSide: { _ in }
        )
        let view = ComposerView(model: model, controls: ChatControlState(), actions: actions, workspace: nil, requestWaiting: false)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: 600)
        let controller = UIHostingController(rootView: view)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        defer { window.isHidden = true }
        return controller.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
    }

    @Test("a running turn does not change the composer's height, with or without a model pill", arguments: [CGFloat(390), 760])
    func nothingAppearsWhileATurnRuns(width: CGFloat) async throws {
        for withModel in [false, true] {
            let idle = try await height(running: false, withModel: withModel, width: width)
            let running = try await height(running: true, withModel: withModel, width: width)
            #expect(idle == running, "idle \(idle), running \(running), model pill \(withModel)")
        }
    }
}
