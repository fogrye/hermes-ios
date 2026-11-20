import SwiftUI

@main
struct HermesApp: App {
    /// The system hands the app its notification token and delivers notification responses through the delegate.
    @UIApplicationDelegateAdaptor(HermesAppDelegate.self) private var appDelegate
    /// `nil` while the process only hosts unit tests: nothing is composed, so tests never touch the Keychain or network.
    @State private var model: AppModel? = LaunchOptions.current.isHostingUnitTests ? nil : LiveComposition.makeAppModel()

    /// `Color.accentColor` resolves to system blue where SwiftUI hands a tint to UIKit (the context menus of iOS 26 drew
    /// their icons blue); an explicit UIColor does not. The app tint is ink; amber is only a primary-action fill.
    private static let accent = Color(uiColor: .label)

    var body: some Scene {
        WindowGroup {
            if let model {
                // Text selection (highlight, handles) is drawn in the SwiftUI tint, which the AccentColor asset does not set: without this it is system blue.
                RootView(model: model).hermesLinkOpening().tint(Self.accent)
            } else {
                Color.clear
            }
        }
        .commands { KeyboardCommands() }
    }
}
