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
            #if DEBUG
            // `HERMES_UITEST_VOICE` (lines separated by `|`): the user "says" each line in order, as in the iPhone app.
            if let script = ProcessInfo.processInfo.environment["HERMES_UITEST_VOICE"] {
                let scripted = ScriptedVoiceScript(lines: script.components(separatedBy: "|"))
                WatchVoiceTestHooks.makeAudio = { ScriptedVoiceInput(script: scripted) }
                WatchVoiceTestHooks.makeRecognizer = { ScriptedVoiceRecognizer(script: scripted) }
            }
            #endif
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
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    var body: some View {
        rootContent
            .onChange(of: scenePhase == .active && !isLuminanceReduced, initial: true) { _, visible in
                if model.demoScreen == nil { model.setVisible(visible) }
            }
    }

    @ViewBuilder private var rootContent: some View {
        switch model.connection {
        case .lookingForPhone:
            SignInView()
        case .signedIn:
            if model.isInVoice {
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
