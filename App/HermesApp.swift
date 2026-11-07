import SwiftUI

@main
struct HermesApp: App {
    /// `nil` while the process only hosts unit tests: nothing is composed, so tests never touch the Keychain or network.
    @State private var model: AppModel? = LaunchOptions.current.isHostingUnitTests ? nil : LiveComposition.makeAppModel()

    var body: some Scene {
        WindowGroup {
            if let model {
                RootView(model: model).hermesLinkOpening()
            } else {
                Color.clear
            }
        }
        .commands { KeyboardCommands() }
    }
}
