import HermesWatchKit
import SwiftUI

@main
struct HermesWatchApp: App {
    @State private var model: WatchAppModel

    init() {
        // `-WatchDemo <screen>`: a board's state with fixed data and no network (screenshots).
        if let raw = UserDefaults.standard.string(forKey: "WatchDemo"), let screen = WatchAppModel.DemoScreen(rawValue: raw) {
            _model = State(initialValue: WatchAppModel.demo(screen))
        } else {
            let model = WatchAppModel()
            model.start()
            _model = State(initialValue: model)
        }
    }

    var body: some Scene {
        WindowGroup {
            WatchRootView(model: model)
                .onOpenURL { url in model.handle(url: url) }
        }
    }
}

private struct WatchRootView: View {
    let model: WatchAppModel

    var body: some View {
        switch model.connection {
        case .lookingForPhone:
            SignInView()
        case .signedIn:
            if model.voice != nil {
                // The voice screen replaces Home (no cover): the system would add its own close button where the boards
                // put Settings, and End is the way out.
                NavigationStack { VoiceView(model: model) }
                    .transition(.opacity)
            } else {
                NavigationStack { HomeView(model: model) }
                    .transition(.opacity)
            }
        }
    }
}
