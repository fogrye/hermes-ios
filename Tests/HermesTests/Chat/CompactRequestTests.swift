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

    @Test("on its side the approval card is a strip: Deny and Allow Once in one row, the rest behind More options")
    func approvalCardIsShortOnItsSide() throws {
        let upright = try height(card(.regular), width: 390)
        let sideways = try height(card(.compact), width: 760)
        #expect(sideways < upright, "upright: \(upright), on its side: \(sideways)")
        #expect(sideways < 215, "on its side: \(sideways)")

        // The two answers share a row in both layouts: only the last row ("More options") separates four offered from two.
        let two = try height(card(.compact, choices: [.once, .deny]), width: 760)
        #expect(sideways - two < 50, "four answers: \(sideways), two: \(two)")
        #expect(sideways > two, "four answers: \(sideways), two: \(two)")
    }

    @Test("More options expands the card in place: the extra answers are buttons above the last row, collapsed is the shorter strip")
    func moreOptionsExpandsTheCard() throws {
        for (sizeClass, width) in [(UserInterfaceSizeClass.regular, CGFloat(390)), (.compact, 760)] {
            let closed = try height(card(sizeClass), width: width)
            var request = Fixture.approval(session: "rt")
            request.choices = [.once, .session, .always, .deny]
            let open = ApprovalCard(request: request, isAnswering: false, isExpanded: true) { _ in }
                .environment(\.verticalSizeClass, sizeClass)
            let openHeight = try height(open, width: width)
            #expect(openHeight > closed + 40, "closed: \(closed), open: \(openHeight)")
        }
        #expect(ApprovalCard.title(of: .session) == "Allow for session")
        #expect(ApprovalCard.title(of: .always) == "Always allow")
    }

    @Test("the expanded card is the collapsed one plus one capsule row: the disclosure row is the same one in both states")
    func expandedCardGrowsByOneRow() throws {
        var request = Fixture.approval(session: "rt")
        request.choices = [.once, .session, .always, .deny]
        let upright = UserInterfaceSizeClass.regular
        let closed = try height(
            ApprovalCard(request: request, isAnswering: false) { _ in }.environment(\.verticalSizeClass, upright), width: 390
        )
        let open = try height(
            ApprovalCard(request: request, isAnswering: false, isExpanded: true) { _ in }.environment(\.verticalSizeClass, upright),
            width: 390
        )
        #expect(abs((open - closed) - 52) < 12, "closed: \(closed), open: \(open)")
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
