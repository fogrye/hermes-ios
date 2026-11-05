import SwiftUI

/// A search field that attaches shortly after its screen has settled, and again each time its tab is re-selected.
///
/// A search controller that exists from the very first layout leaves its field out (scrolled away) when the screen's rows
/// were already loaded then, which is what happens when a tab's data was fetched at session start, and when a tab that
/// shows data is selected again. Attaching it a moment after the screen shows its rows puts the field in the large-title
/// drawer, exactly as when the data arrives after the screen. (`.always` placement would show the field but turns the
/// title inline.)
private struct LateSearch: ViewModifier {
    @Binding var text: String
    let prompt: LocalizedStringKey
    /// False while the tab is in the background: the field detaches there, unseen, and attaches again on selection.
    let isActive: Bool
    /// Which content the screen shows (skeleton, rows, ...): a change re-attaches the field once it has settled.
    let settleKey: Int
    @State private var isAttached = false

    private struct Trigger: Equatable {
        var isActive: Bool
        var settleKey: Int
    }

    func body(content: Content) -> some View {
        Group {
            if isAttached {
                content.searchable(text: $text, prompt: prompt)
            } else {
                content
            }
        }
        .task(id: Trigger(isActive: isActive, settleKey: settleKey)) {
            isAttached = false
            guard isActive else { return }
            try? await Task.sleep(for: .milliseconds(250))
            isAttached = true
        }
    }
}

extension View {
    func lateSearchable(text: Binding<String>, prompt: LocalizedStringKey, isActive: Bool, settleKey: Int) -> some View {
        modifier(LateSearch(text: text, prompt: prompt, isActive: isActive, settleKey: settleKey))
    }
}
