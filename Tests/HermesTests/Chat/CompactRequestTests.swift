import HermesChat
import HermesCore
import SwiftUI
import Testing
import UIKit

@testable import Hermes

/// A phone on its side has about 250 pt for the transcript above the composer: an approval card that is waiting has to
/// fit there with its answers, and the composer gives up what it can while the card waits.
@MainActor
struct CompactRequestTests {
    private func mounted<Content: View>(_ content: Content, width: CGFloat) throws -> (UIWindow, UIHostingController<Content>) {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: 900)
        let controller = UIHostingController(rootView: content)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        return (window, controller)
    }

    /// The height `content` takes at `width`, net of the safe area the test window adds to a hosted view's size.
    private func height<Content: View>(_ content: Content, width: CGFloat) throws -> CGFloat {
        let (window, controller) = try mounted(content, width: width)
        defer { window.isHidden = true }
        controller.view.layoutIfNeeded()
        let inset = controller.view.safeAreaInsets.top + controller.view.safeAreaInsets.bottom
        return controller.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height - inset
    }

    // MARK: Approval card

    private func card(_ sizeClass: UserInterfaceSizeClass, choices: [ApprovalChoice] = [.once, .session, .always, .deny]) -> some View {
        var request = Fixture.approval(session: "rt")
        request.choices = choices
        return ApprovalCard(request: request, isAnswering: false, onAnswer: { _ in })
            .environment(\.verticalSizeClass, sizeClass)
    }

    @Test("on its side the approval card puts its four answers in one row and is a strip, not a column of buttons")
    func approvalCardIsShortOnItsSide() throws {
        let upright = try height(card(.regular), width: 390)
        let sideways = try height(card(.compact), width: 760)
        #expect(upright > 300, "upright: \(upright)")
        #expect(sideways < 200, "on its side: \(sideways)")

        // The row is what saves the height: with one answer offered the two layouts differ by the padding only.
        let single = try height(card(.compact, choices: [.once]), width: 760)
        #expect(abs(sideways - single) < 8, "four answers: \(sideways), one: \(single)")
    }

    @Test("the answers fall back to a column when the row does not fit")
    func approvalCardFallsBackToAColumn() throws {
        let wide = try height(card(.compact), width: 760)
        // A phone that narrow does not exist on its side; the point is that nothing is cut off when the titles are wider
        // than the row (a large type size): the card grows into a column instead of truncating.
        let narrow = try height(card(.compact), width: 330)
        #expect(narrow > wide + 80, "narrow: \(narrow), wide: \(wide)")
    }

    // MARK: Composer

    private func composer(requestWaiting: Bool, sizeClass: UserInterfaceSizeClass, queued: Int) -> some View {
        let recorder = FakeVoiceRecorder()
        let model = ComposerViewModel(makeRecorder: { recorder }, makeTranscriber: { FakeTranscriber(result: .success("")) })
        let controls = ChatControlState()
        for index in 0..<queued { controls.enqueue(QueuedMessage(text: "queued \(index)", attachments: [])) }
        let actions = ComposerActions(
            send: {}, queue: {}, stop: {}, cancelEdit: {}, editQueued: { _ in }, deleteQueued: { _ in }, sendQueuedNow: { _ in },
            resumeQueue: {}, dismissSide: { _ in }
        )
        return ComposerView(model: model, controls: controls, actions: actions, workspace: nil, requestWaiting: requestWaiting)
            .environment(\.verticalSizeClass, sizeClass)
    }

    @Test("a waiting card turns the queue strip into a badge on its side, and upright nothing changes")
    func composerWhileACardWaits() throws {
        let strip = try height(composer(requestWaiting: false, sizeClass: .compact, queued: 2), width: 760)
        let badge = try height(composer(requestWaiting: true, sizeClass: .compact, queued: 2), width: 760)
        #expect(badge < strip - 30, "the strip is a row of its own: with it \(strip), as a badge \(badge)")

        let upright = try height(composer(requestWaiting: false, sizeClass: .regular, queued: 2), width: 390)
        let uprightWaiting = try height(composer(requestWaiting: true, sizeClass: .regular, queued: 2), width: 390)
        #expect(abs(upright - uprightWaiting) < 1, "upright: \(upright), waiting: \(uprightWaiting)")
    }
}
