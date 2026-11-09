import SwiftUI

@main
struct HermesApp: App {
    /// `nil` while the process only hosts unit tests: nothing is composed, so tests never touch the Keychain or network.
    @State private var model: AppModel? = LaunchOptions.current.isHostingUnitTests ? nil : LiveComposition.makeAppModel()

    var body: some Scene {
        WindowGroup {
            if let model {
                // Text selection (highlight, handles) is drawn in the SwiftUI tint, which the AccentColor asset does not set: without this it is system blue.
                RootView(model: model).hermesLinkOpening().tint(Color.accentColor)
            } else {
                Color.clear
            }
        }
        .commands { KeyboardCommands() }
    }
}
