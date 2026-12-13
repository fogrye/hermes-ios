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

/// The waveform button takes room in the field row, so its presence is read from the width the text field gets: it shows
/// whenever voice mode is available (typed text or not), and gives way to the stop and queue buttons while a turn runs.
@MainActor
struct ComposerVoiceButtonTests {
    private func fieldWidth(
        draft: String, voice: Bool, running: Bool = false, width: CGFloat = 390, compact: Bool = false
    ) throws -> CGFloat {
        let model = ComposerViewModel(makeRecorder: { FakeVoiceRecorder() }, makeTranscriber: { FakeTranscriber(result: .success("")) })
        model.draft = draft
        model.isTurnRunning = running
        if voice {
            let rig = VoiceRig(dashboard: FakeDashboard(), preferences: Preferences(defaults: TestDefaults.make(prefix: "hermes.tests")))
            model.voice = VoiceChatController(coordinator: rig.coordinator)
        }
        let actions = ComposerActions(
            send: {}, queue: {}, stop: {}, cancelEdit: {}, editQueued: { _ in }, deleteQueued: { _ in }, sendQueuedNow: { _ in },
            resumeQueue: {}, dismissSide: { _ in }
        )
        let view = ComposerView(model: model, controls: ChatControlState(), actions: actions, workspace: nil, requestWaiting: false)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: compact ? 390 : 700)
        let host = UIHostingController(rootView: view)
        // A phone on its side has a compact height: the composer then lays the field and its buttons out in one row.
        if compact { host.traitOverrides.verticalSizeClass = .compact }
        window.rootViewController = host
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        defer { window.isHidden = true }
        let field = try #require(Self.textView(in: window), "the composer shows no text field")
        return field.convert(field.bounds, to: window).width
    }

    private static func textView(in view: UIView) -> ComposerTextView? {
        if let field = view as? ComposerTextView { return field }
        for child in view.subviews {
            if let found = textView(in: child) { return found }
        }
        return nil
    }

    @Test("the voice button takes room from the field when voice mode is available, and not otherwise", arguments: [CGFloat(844), 667])
    func buttonPresence(width: CGFloat) throws {
        let without = try fieldWidth(draft: "", voice: false, width: width, compact: true)
        let with = try fieldWidth(draft: "", voice: true, width: width, compact: true)
        #expect(with <= without - 30, "field \(with) with voice mode, \(without) without")
    }

    @Test("typing does not change the field's width: the voice button is there with and without text", arguments: [CGFloat(390), 760])
    func widthIsTheSameWithTypedText(width: CGFloat) throws {
        for compact in [false, true] {
            let empty = try fieldWidth(draft: "", voice: true, width: width, compact: compact)
            let typed = try fieldWidth(draft: "hello there", voice: true, width: width, compact: compact)
            #expect(empty == typed, "field \(empty) empty, \(typed) with text (compact: \(compact))")
        }
    }

    @Test("while a turn runs the voice button gives way to the stop and queue buttons")
    func buttonHidesWhileATurnRuns() throws {
        let with = try fieldWidth(draft: "", voice: true, running: true, compact: true)
        let without = try fieldWidth(draft: "", voice: false, running: true, compact: true)
        #expect(with == without, "field \(with) with voice mode, \(without) without")
    }
}
