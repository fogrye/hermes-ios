import SwiftUI

extension View {
    /// Keeps `now` current: it is replaced at the top of every minute while the view is on screen (ages like "2m" and
    /// date sections roll over). Not a `TimelineView` around a scroll view: that hides the scroll view from the
    /// navigation bar when it is the first thing a screen renders (no large title, no search field).
    func minuteClock(_ now: Binding<Date>) -> some View {
        task {
            while !Task.isCancelled {
                let current = Date()
                let next = Calendar.current.nextDate(
                    after: current, matching: DateComponents(second: 0), matchingPolicy: .nextTime
                ) ?? current.addingTimeInterval(60)
                try? await Task.sleep(for: .seconds(max(1, next.timeIntervalSince(current))))
                if !Task.isCancelled { now.wrappedValue = Date() }
            }
        }
    }
}
