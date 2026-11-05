import SwiftUI

/// A search field that attaches one beat after the screen's first frame.
///
/// A search controller that exists from the very first layout leaves its field out (scrolled away) when the screen's rows
/// were already loaded then, which is what happens when a tab's data was fetched at session start. Attaching it a moment
/// later shows the field in the large-title drawer, exactly as when the data arrives after the screen. (`.always`
/// placement would show the field but turns the title inline.)
struct LateSearch: ViewModifier {
    @Binding var text: String
    let prompt: LocalizedStringKey
    @State private var isAttached = false

    func body(content: Content) -> some View {
        Group {
            if isAttached {
                content.searchable(text: $text, prompt: prompt)
            } else {
                content
            }
        }
        .task {
            try? await Task.sleep(for: .milliseconds(1))
            isAttached = true
        }
    }
}

extension View {
    func lateSearchable(text: Binding<String>, prompt: LocalizedStringKey) -> some View {
        modifier(LateSearch(text: text, prompt: prompt))
    }
}
