import SwiftUI

/// The sign-in proxy in front of the gateway stopped accepting this device while the Hermes account is still signed in.
struct ProxySessionState {
    var lapsed = false
    var isSigningIn = false
    /// Opens the proxy's own sign-in page in a sheet.
    var signIn: @MainActor () -> Void = {}
}

extension EnvironmentValues {
    @Entry var proxySession = ProxySessionState()
}

extension View {
    /// The one-time prompt after a lapse: sign in to the proxy again or leave it for later (Settings keeps the action).
    func proxySessionPrompt(session: AppSession) -> some View {
        alert(
            "Sign in to the proxy again",
            isPresented: Binding(get: { session.showsProxyPrompt }, set: { session.showsProxyPrompt = $0 }),
            actions: {
                Button("Sign In") { Task { await session.signInToProxy() } }
                    .accessibilityIdentifier("proxy.prompt.signIn")
                Button("Later", role: .cancel) {}
                    .accessibilityIdentifier("proxy.prompt.later")
            },
            message: {
                Text("The sign-in proxy in front of \(session.account.server.baseURL.host(percentEncoded: false) ?? "your server") no longer accepts this device. You are still signed in to Hermes.")
            }
        )
    }
}
