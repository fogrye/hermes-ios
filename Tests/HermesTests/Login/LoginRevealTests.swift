import CoreGraphics
import Testing
@testable import Hermes

/// Where the sign-in form rests while the keyboard is up on a phone on its side (`LoginReveal`).
struct LoginRevealTests {
    private func frame(_ y: CGFloat, _ height: CGFloat) -> CGRect { CGRect(x: 100, y: y, width: 500, height: height) }

    /// The smallest phone: the keyboard leaves 166 pt. The compact form: fields 40 pt tall, 12 pt apart, then the button.
    private let small: ClosedRange<CGFloat> = 0...166

    @Test("the username and the button under the password are in the strip together on the smallest phone")
    func usernameAndSignIn() {
        let username = frame(181, 40)
        let signIn = frame(285, 44)
        let offset = LoginReveal.offset(
            current: 100, visible: small, focus: username, leading: nil, through: signIn, limits: 0...400
        )
        let shift = offset - 100
        #expect(username.minY - shift >= 0)
        #expect(signIn.maxY - shift <= 166)
        #expect(abs((username.minY + signIn.maxY) / 2 - shift - 83) < 0.5, "the span is centred")
    }

    @Test("the password shows the username above it when all three fit")
    func passwordWithContext() {
        let username = frame(181, 40)
        let password = frame(233, 40)
        let signIn = frame(285, 44)
        let offset = LoginReveal.offset(
            current: 0, visible: small, focus: password, leading: username, through: signIn, limits: 0...400
        )
        #expect(username.minY - offset >= 0)
        #expect(signIn.maxY - offset <= 166)
    }

    @Test("the context goes first when it does not fit, then the button")
    func contextIsDropped() {
        let username = frame(100, 50)
        let password = frame(162, 50)
        let signIn = frame(224, 50)
        // 100…274 is 174 pt: too much for the 150 pt this strip has after its margins; 162…274 is 112.
        let withoutContext = LoginReveal.offset(
            current: 0, visible: small, focus: password, leading: username, through: signIn, limits: 0...400
        )
        #expect(password.minY - withoutContext >= 0)
        #expect(signIn.maxY - withoutContext <= 166)
        #expect(username.minY - withoutContext < 0, "the username is scrolled off, not squeezed in")

        // Taller than the strip: the field goes to the top and what follows is a scroll away.
        let tall = frame(224, 200)
        let fieldFirst = LoginReveal.offset(
            current: 0, visible: small, focus: password, leading: nil, through: tall, limits: 0...400
        )
        #expect(abs(password.minY - fieldFirst - LoginReveal.margin) < 0.5)
    }

    @Test("a field with nothing to submit it is centred alone")
    func fieldAlone() {
        let url = frame(300, 40)
        let offset = LoginReveal.offset(current: 0, visible: 0...216, focus: url, leading: nil, through: nil, limits: 0...600)
        #expect(abs(url.midY - offset - 108) < 0.5)
    }

    @Test("the offset stays inside what the scroll view can rest at")
    func clamped() {
        let username = frame(181, 40)
        let signIn = frame(285, 44)
        let low = LoginReveal.offset(current: 0, visible: small, focus: username, leading: nil, through: signIn, limits: 0...50)
        #expect(low == 50)
        let up = LoginReveal.offset(
            current: 0, visible: small, focus: frame(-300, 40), leading: nil, through: nil, limits: 0...50
        )
        #expect(up == 0)
    }
}
