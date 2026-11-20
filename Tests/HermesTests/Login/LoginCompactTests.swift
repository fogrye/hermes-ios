import SwiftUI
import Testing
import UIKit

@testable import Hermes

/// The sign-in form on a phone on its side: the keyboard leaves 166 pt on the smallest phone, so the form is laid out
/// tighter (one-line title, shorter fields) for the username, the password and the Sign in button to be seen together.
@MainActor
struct LoginCompactTests {
    private struct Fields {
        var url: CGRect
        var username: CGRect
        var password: CGRect
    }

    private func textField(placeholder: String, in view: UIView) -> UITextField? {
        if let field = view as? UITextField, field.placeholder == placeholder { return field }
        for child in view.subviews {
            if let found = textField(placeholder: placeholder, in: child) { return found }
        }
        return nil
    }

    private func fields(_ sizeClass: UserInterfaceSizeClass, size: CGSize) async throws -> Fields {
        let (model, _, _, _) = LoginViewModelTests().makeModel()
        model.urlText = "127.0.0.1:9119"
        await model.continueTapped()
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = UIHostingController(rootView: LoginView(model: model).environment(\.verticalSizeClass, sizeClass))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        var found: (UITextField, UITextField, UITextField)?
        _ = await eventually(timeout: .seconds(10)) {
            window.layoutIfNeeded()
            guard let url = self.textField(placeholder: "https://gateway.example.com/hermes", in: window),
                  let username = self.textField(placeholder: "Username", in: window),
                  let password = self.textField(placeholder: "Password", in: window)
            else { return false }
            found = (url, username, password)
            return true
        }
        let (url, username, password) = try #require(found, "the form did not appear")
        func frame(_ field: UITextField) -> CGRect { field.convert(field.bounds, to: window) }
        return Fields(url: frame(url), username: frame(username), password: frame(password))
    }

    @Test("on its side the username and the password are shorter and closer, and the form starts higher")
    func compactForm() async throws {
        let side = try await fields(.compact, size: CGSize(width: 844, height: 390))
        let upright = try await fields(.regular, size: CGSize(width: 402, height: 874))

        // The two fields are one card now (a 0.5 pt rule between them, no gap), so the pitch (top to top) is the row's height
        // plus that rule: 42 pt on its side, 50 upright. It must be the 8 pt of row height the compact form gives up, at least.
        let sidePitch = side.password.minY - side.username.minY
        let uprightPitch = upright.password.minY - upright.username.minY
        #expect(sidePitch <= uprightPitch - 8, "the fields are \(sidePitch) pt apart on its side, \(uprightPitch) upright")
        #expect(
            side.url.minY < upright.url.minY - 60,
            "the title is one line: the form starts at \(side.url.minY), upright at \(upright.url.minY)"
        )

        // 166 pt is what the keyboard leaves on the smallest phone: the card (two pitches), the 12 pt the form puts between it
        // and a 44 pt button, with the 8 pt margins of `LoginReveal`, are in it together.
        let block = 2 * sidePitch + 12 + 44 + 2 * LoginReveal.margin
        #expect(block <= 166, "username, password and Sign in take \(block) pt")
    }
}
