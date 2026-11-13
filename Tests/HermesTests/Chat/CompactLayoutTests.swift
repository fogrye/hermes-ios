import HermesChat
import HermesCore
import SwiftUI
import Testing
import UIKit

@testable import Hermes

/// A phone on its side leaves a transcript about 250 pt tall: the suggestion list, the clarify card and the jump button have
/// to fit it without cutting a row in half, hiding their header or covering the text.
@MainActor
struct CompactLayoutTests {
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

    // MARK: Suggestion list

    private func suggestions(_ count: Int, long: Bool = false) -> [ComposerSuggestion] {
        (0..<count).map { index in
            ComposerSuggestion(
                title: "/command\(index)",
                detail: long
                    ? "Export the current conversation (bare /save shows usage) (usage: /command\(index) <json|md|html> [filename] [redact])"
                    : "Does thing \(index)",
                kind: .command, insertion: "/command\(index)", continuesWithSpace: false
            )
        }
    }

    private func list(_ items: [ComposerSuggestion], _ sizeClass: UserInterfaceSizeClass, room: CGFloat? = nil) -> some View {
        SuggestionList(items: items, highlighted: nil, room: room, onPick: { _ in })
            .environment(\.verticalSizeClass, sizeClass)
    }

    @Test("on its side the suggestion list is a whole number of rows tall, so no row is cut by its edge")
    func listIsWholeRowsOnItsSide() throws {
        let padding = 2 * Theme.Spacing.xs
        let one = try height(list(suggestions(1), .compact), width: 700)
        let row = one - padding
        #expect(row > 10)
        for room in [CGFloat(90), 130, 300] {
            let tall = try height(list(suggestions(40), .compact, room: room), width: 700)
            let rows = (tall - padding) / row
            #expect(abs(rows - rows.rounded()) < 0.01, "room \(room): \(tall) pt is \(rows) rows of \(row)")
            #expect(tall <= max(40, min(120, room)) + 0.5 || rows.rounded() == 1, "room \(room): \(tall) pt")
        }
        // Fewer rows than the room holds: all of them, no scrolling.
        let two = try height(list(suggestions(2), .compact, room: 300), width: 700)
        #expect(abs(two - (padding + 2 * row)) < 0.5, "two rows: \(two)")
    }

    @Test("upright the list stops at its maximum height")
    func listStopsAtItsMaximumUpright() throws {
        let tall = try height(list(suggestions(40), .regular), width: 390)
        #expect(tall <= 264.5, "\(tall)")
        #expect(tall > 200, "\(tall)")
    }

    // MARK: Clarify card

    private func clarify(_ sizeClass: UserInterfaceSizeClass) -> some View {
        let request = ClarifyRequest(
            id: "c1", sessionID: "rt",
            questions: [
                ClarifyQuestion(
                    id: "q1", question: "Which colour should the landscape be?", choices: ["Red", "Green", "Blue"], multiSelect: false
                )
            ]
        )
        return ClarifyCard(request: request, isAnswering: false, onAnswer: { _ in })
            .environment(\.verticalSizeClass, sizeClass)
    }

    @Test("on its side the clarify card puts its choices in a row and stands in about 200 pt")
    func clarifyCardIsShortOnItsSide() throws {
        let upright = try height(clarify(.regular), width: 390)
        let sideways = try height(clarify(.compact), width: 760)
        #expect(upright > 280, "upright: \(upright)")
        #expect(sideways < 190, "on its side: \(sideways)")
    }

    // MARK: Jump button

    @Test("the jump button stays beside a narrow window's text, and moves out only when the text would be under it")
    func jumpButtonClearsTheText() {
        // The small phone on its side: 844 pt wide, 48 pt of safe area each side, the column as wide as what is left.
        let small = JumpButtonLayer.trailingPadding(width: 844, insets: EdgeInsets(top: 0, leading: 48, bottom: 0, trailing: 48))
        #expect(small < 48 + 16, "moved out over the safe area: \(small)")
        #expect(small >= 8, "and not off the screen: \(small)")
        // The text's right edge is 48 + 14 + 16 from the window's: the button (44 pt and a gap) ends before it.
        #expect(small + 44 <= 48 + 14 + 16, "the button's left edge is right of the text: padding \(small)")

        // The big phone on its side: the column is narrower than the window, the button's usual place clears it.
        let big = JumpButtonLayer.trailingPadding(width: 956, insets: EdgeInsets(top: 0, leading: 62, bottom: 0, trailing: 62))
        #expect(big == CGFloat(78), "62 pt of safe area and the usual 16: \(big)")

        // Upright: nothing to move out over.
        let upright = JumpButtonLayer.trailingPadding(width: 402, insets: EdgeInsets())
        #expect(upright == 16)
    }
}
