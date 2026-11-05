import SwiftUI

/// Switches between launch, login and the main UI with a cross-fade.
struct RootView: View {
    let model: AppModel

    var body: some View {
        ZStack {
            switch model.phase {
            case .launching:
                LaunchView()
                    .transition(.opacity)
                    .id(model.phase.screenID)
            case let .signedOut(login):
                LoginView(model: login)
                    .transition(.opacity)
                    .id(model.phase.screenID)
            case let .signedIn(session):
                MainTabView(session: session)
                    .transition(.opacity)
                    .id(model.phase.screenID)
            }
        }
        .animation(.smooth(duration: 0.4), value: model.phase.screenID)
        .task { await model.launch() }
    }
}

/// Shown for the instant it takes to read the Keychain.
struct LaunchView: View {
    var body: some View {
        ZStack {
            Color(.systemGroupedBackground).ignoresSafeArea()
            Image(systemName: "bolt.fill")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 76, height: 76)
                .glassEffect(.regular, in: .rect(cornerRadius: 24))
        }
        .accessibilityHidden(true)
    }
}
