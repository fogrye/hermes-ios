import HermesWatchKit
import SwiftUI

/// The approval sheet: what the agent wants to run, Allow once / Deny.
struct ApprovalSheet: View {
    var model: WatchAppModel
    let approval: WatchApproval

    @State private var path: [Int]

    init(model: WatchAppModel, approval: WatchApproval) {
        self.model = model
        self.approval = approval
        _path = State(initialValue: model.demoScreen == .approvalDetails ? [0] : [])
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 6) {
                            AgentAvatarView(look: approval.agent.look, size: 22, waitingDot: true, dotBorder: .black)
                            Text(approval.agent.title)
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(WatchTheme.text)
                                .lineLimit(1)
                        }
                        NavigationLink(value: 0) { card }
                            .buttonStyle(.plain)
                        Button {
                            model.answerApproval(approval, allow: true)
                        } label: {
                            Text("Allow once")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(WatchTheme.onAmber)
                                .frame(maxWidth: .infinity, minHeight: 40)
                                .background(WatchTheme.amber, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        Button {
                            model.answerApproval(approval, allow: false)
                        } label: {
                            Text("Deny")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(WatchTheme.text)
                                .frame(maxWidth: .infinity, minHeight: 40)
                                .background(WatchTheme.deny, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        if model.settings.approveByVoice {
                            Text("Or say approve or deny.")
                                .font(.system(size: 15))
                                .foregroundStyle(WatchTheme.tertiary)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.top, 14)
                                .padding(.bottom, 24)
                                .id("hint")
                        }
                    }
                    // The boards' 8 pt inset (Home's too): nothing runs into the screen's rounded corners.
                    .padding(.horizontal, 8)
                }
                .onAppear {
                    if model.demoScreen == .approvalMore { proxy.scrollTo("hint", anchor: .bottom) }
                }
            }
            .containerBackground(.black, for: .navigation)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { model.dismissApproval() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Close")
                }
            }
            .navigationDestination(for: Int.self) { _ in
                ApprovalDetailsView(approval: approval)
            }
        }
    }

    private var card: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Wants to run")
                    .font(.system(size: 13))
                    .foregroundStyle(WatchTheme.tertiary)
                Text(approval.command)
                    .font(.system(size: 12, design: .monospaced))
                    .lineSpacing(19 - UIFontLine.mono12)
                    .lineLimit(2)
                    .fadeTruncation()
                    .foregroundStyle(WatchTheme.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(WatchTheme.tertiary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
        .background(WatchTheme.cell, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

}

private enum UIFontLine {
    /// Approximate natural line height of 12pt monospaced text.
    static let mono12: CGFloat = 14.5
}
