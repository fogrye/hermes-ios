import SwiftUI

/// Saves the draft whenever it changes. A leaf of its own so that reading `draft` (every keystroke) re-evaluates only
/// this empty view, not the whole chat screen.
struct DraftPersistence: View {
    let composer: ComposerViewModel
    let save: () -> Void

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: composer.draft) { save() }
    }
}
