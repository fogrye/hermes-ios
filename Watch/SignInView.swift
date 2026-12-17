import SwiftUI

/// No account yet: the Watch waits for the iPhone's hand-off.
struct SignInView: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "iphone.radiowaves.left.and.right")
                .font(.system(size: 34, weight: .regular))
                .foregroundStyle(WatchTheme.amber)
                .accessibilityHidden(true)
            Text("Looking for iPhone…")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(WatchTheme.text)
                .multilineTextAlignment(.center)
            Text("Open Hermes on your iPhone and keep it close. Your Watch signs in to the same server and agents.")
                .font(.system(size: 15))
                .foregroundStyle(WatchTheme.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
