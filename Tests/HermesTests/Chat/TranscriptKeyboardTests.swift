import SwiftUI
import Testing
import UIKit

@testable import Hermes

/// Dragging the transcript toward older messages puts the keyboard away after a short way (`ChatKeyboardRule`): the rule's
/// numbers, and the hosted controller that applies them to a real composer field in the same window.
@MainActor
@Suite("Transcript keyboard", .serialized)
struct TranscriptKeyboardTests {
    typealias Host = TranscriptControllerTests.Host

    // MARK: The rule

    @Test("the rule: a drag dismisses once the content has moved the distance toward older messages, not before")
    func ruleDistance() {
        let distance = ChatKeyboardRule.dismissDistance
        #expect(!ChatKeyboardRule.dismissesDuringDrag(movedTowardOlder: 0))
        #expect(!ChatKeyboardRule.dismissesDuringDrag(movedTowardOlder: ChatFollowRule.belowThreshold))
        #expect(!ChatKeyboardRule.dismissesDuringDrag(movedTowardOlder: distance - 0.5))
        #expect(ChatKeyboardRule.dismissesDuringDrag(movedTowardOlder: distance))
        #expect(!ChatKeyboardRule.dismissesDuringDrag(movedTowardOlder: -300), "toward newer content never dismisses")
        // The distance sits between a jitter and a long drag.
        #expect(distance > ChatFollowRule.belowThreshold)
        #expect((24...40).contains(distance))
    }

    @Test("the rule: a flick toward older messages dismisses when it moved a little, not when it barely moved or went the other way")
    func ruleFlick() {
        let fast = -(ChatKeyboardRule.flickVelocity + 0.1)
        #expect(ChatKeyboardRule.dismissesOnRelease(movedTowardOlder: ChatKeyboardRule.flickMinimumDistance, velocity: fast))
        #expect(!ChatKeyboardRule.dismissesOnRelease(movedTowardOlder: 3, velocity: fast))
        #expect(!ChatKeyboardRule.dismissesOnRelease(movedTowardOlder: 20, velocity: -0.2), "a slow lift is no flick")
        #expect(!ChatKeyboardRule.dismissesOnRelease(movedTowardOlder: 20, velocity: -fast), "a flick toward newer content")
        #expect(!ChatKeyboardRule.dismissesOnRelease(movedTowardOlder: -20, velocity: fast))
    }

    // MARK: The controller

    /// A hosted chat at its end and a composer field with the keyboard in the same window.
    private func hostWithField(selecting: NSRange? = nil) async throws -> (Host, ComposerTextView) {
        let host = try Host(items: TranscriptControllerTests.blocks(0..<300))
        await host.settle()
        let field = ComposerTextView()
        field.text = "a draft that stays"
        field.frame = CGRect(x: 0, y: 700, width: 300, height: 40)
        host.window?.addSubview(field)
        #expect(field.becomeFirstResponder())
        if let selecting { field.selectedRange = selecting }
        return (host, field)
    }

    /// The finger goes down, moves the content by each of `steps` (positive reveals later content: the finger moves up) and stays
    /// down. `layoutShift` is the offset the layout adds by itself in each step (rows measured above the screen).
    private func press(_ host: Host, steps: [CGFloat], layoutShift: CGFloat = 0, continuing: Bool = false) {
        let view = host.controller.collectionView!
        view.forcedDragging = true
        if !continuing {
            view.forcedTranslation = 0
            host.controller.scrollViewWillBeginDragging(view)
        }
        for step in steps {
            view.forcedTranslation = (view.forcedTranslation ?? 0) - step
            view.contentOffset.y += step + layoutShift
        }
    }

    /// The finger lifts with `velocity` (pt/ms, the offset's sign).
    private func lift(_ host: Host, velocity: CGFloat = 0) {
        let view = host.controller.collectionView!
        var target = view.contentOffset
        host.controller.scrollViewWillEndDragging(view, withVelocity: CGPoint(x: 0, y: velocity), targetContentOffset: &target)
        view.forcedDragging = false
        view.forcedTranslation = nil
        host.controller.scrollViewDidEndDragging(view, willDecelerate: false)
    }

    @Test("a drag toward older messages puts the keyboard away after the distance, leaving the draft and the content alone")
    func dismissesAfterTheDistance() async throws {
        let (host, field) = try await hostWithField()
        let distance = ChatKeyboardRule.dismissDistance
        press(host, steps: [-(distance - 1)])
        #expect(field.isFirstResponder, "dismissed after \(distance - 1) pt")
        let before = host.collection.contentOffset.y
        press(host, steps: [-2], continuing: true)
        #expect(!field.isFirstResponder, "still up after \(distance + 1) pt")
        #expect(field.text == "a draft that stays")
        #expect(host.collection.contentOffset.y == before - 2, "the keyboard going moved the content")
        #expect(!host.state.isFollowing, "following stops as before")
        lift(host)
        host.close()
    }

    @Test("the way is the finger's: the layout moving the offset by itself (rows measured above) neither adds nor takes away")
    func layoutShiftsAreNoMovement() async throws {
        let (host, field) = try await hostWithField()
        // 60 pt of finger, 40 pt of it with the layout moving the offset the other way: 20 pt of offset, but 60 of finger.
        press(host, steps: [-10, -10, -10, -10, -10, -10], layoutShift: 6.6)
        #expect(!field.isFirstResponder, "the finger moved 60 pt toward older messages")
        lift(host)
        let (host2, field2) = try await hostWithField()
        // The offset falls by 150 while the finger moves 8 pt: no dismissal.
        press(host2, steps: [-2, -2, -2, -2], layoutShift: -35)
        #expect(field2.isFirstResponder, "the layout moved the content, not the reader")
        lift(host2)
        host.close()
        host2.close()
    }

    @Test("a drag that moves the content in small steps adds up")
    func stepsAddUp() async throws {
        let (host, field) = try await hostWithField()
        press(host, steps: [-8, -8, -8])
        #expect(field.isFirstResponder)
        press(host, steps: [-4, -4, -4], continuing: true)
        #expect(!field.isFirstResponder)
        lift(host)
        host.close()
    }

    @Test("a jitter does not dismiss: a short wobble either way, however often")
    func jitterKeepsTheKeyboard() async throws {
        let (host, field) = try await hostWithField()
        press(host, steps: [-6, 5, -7, 8, -6, 4, -9, 3, -5, 6, -8, 7])
        #expect(field.isFirstResponder)
        lift(host)
        // A touch that moves nothing.
        press(host, steps: [])
        lift(host)
        #expect(field.isFirstResponder)
        host.close()
    }

    @Test("a drag toward newer content does not dismiss, in the middle or as a pull past the end")
    func towardNewerKeepsTheKeyboard() async throws {
        let (host, field) = try await hostWithField()
        // At the end: pulling up past it (the rubber band) and letting the offset come back is no scroll toward older messages.
        press(host, steps: [60, 40])
        #expect(field.isFirstResponder)
        lift(host)
        // In the middle of history: dragging toward newer content.
        host.drag(by: -3000)
        await host.settle()
        #expect(field.becomeFirstResponder())
        press(host, steps: [200, 300])
        #expect(field.isFirstResponder)
        lift(host)
        host.close()
    }

    @Test("a flick toward older messages that lifts after a little movement dismisses, a slow lift or a tiny flick does not")
    func flickDismisses() async throws {
        let (host, field) = try await hostWithField()
        press(host, steps: [-4])
        lift(host, velocity: -2)
        #expect(field.isFirstResponder, "4 pt is a jitter even when fast")
        press(host, steps: [-15])
        lift(host, velocity: -0.2)
        #expect(field.isFirstResponder, "a slow lift")
        press(host, steps: [-15])
        lift(host, velocity: 2)
        #expect(field.isFirstResponder, "a flick toward newer content")
        press(host, steps: [-15])
        lift(host, velocity: -2)
        #expect(!field.isFirstResponder)
        #expect(field.text == "a draft that stays")
        host.close()
    }

    @Test("a field with a selection keeps the keyboard, and the next drag after the selection is gone dismisses")
    func selectionKeepsTheKeyboard() async throws {
        let (host, field) = try await hostWithField(selecting: NSRange(location: 2, length: 5))
        press(host, steps: [-80])
        lift(host)
        #expect(field.isFirstResponder)
        #expect(field.selectedRange == NSRange(location: 2, length: 5))
        field.selectedRange = NSRange(location: 3, length: 0)
        press(host, steps: [-80])
        #expect(!field.isFirstResponder)
        lift(host)
        host.close()
    }

    @Test("the finger inside the keyboard is the system's to drag: the rule steps aside")
    func fingerInTheKeyboardIsTheSystems() async throws {
        let (host, field) = try await hostWithField()
        // No touch is down in a test: the pan gesture reports the window's origin, so a keyboard over the whole window has the finger.
        host.controller.keyboardFrameOnScreen = CGRect(x: 0, y: -10, width: 402, height: 900)
        press(host, steps: [-120])
        #expect(field.isFirstResponder)
        lift(host, velocity: -2)
        host.controller.keyboardFrameOnScreen = nil
        press(host, steps: [-120])
        #expect(!field.isFirstResponder)
        lift(host)
        host.close()
    }

    @Test("with no keyboard up a drag toward older messages has nothing to dismiss and only stops following")
    func noKeyboardNoEffect() async throws {
        let host = try Host(items: TranscriptControllerTests.blocks(0..<300))
        await host.settle()
        host.drag(by: -200)
        #expect(!host.state.isFollowing)
        host.close()
    }

    @Test("the keyboard is asked to go once per drag; a field focused during the same drag is left alone")
    func onePerDrag() async throws {
        let (host, field) = try await hostWithField()
        press(host, steps: [-40])
        #expect(!field.isFirstResponder)
        #expect(field.becomeFirstResponder())
        press(host, steps: [-40, -40], continuing: true)
        #expect(field.isFirstResponder, "the same drag took the keyboard away twice")
        lift(host)
        host.close()
    }
}
