import HermesWatchKit
import SwiftUI

/// The full command and reason. Pushed from the approval card; Back only, no title.
struct ApprovalDetailsView: View {
    let approval: WatchApproval

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    AgentAvatarView(look: approval.agent.look, size: 22)
                    let dot = Text(verbatim: " · ").font(.system(size: 15)).foregroundStyle(WatchTheme.tertiary)
                    let tool = Text(approval.tool).font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(WatchTheme.tertiary)
                    Text("\(approval.agent.title)\(dot)\(tool)")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(WatchTheme.text)
                        .lineLimit(1)
                }
                Text(approval.command)
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(WatchTheme.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 10)
                    .padding(.horizontal, 12)
                    .background(WatchTheme.cell, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                if let reason = approval.reason, !reason.isEmpty {
                    Text(reason)
                        .font(.system(size: 15))
                        .foregroundStyle(WatchTheme.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 8)
        }
        .containerBackground(.black, for: .navigation)
        .navigationBarTitleDisplayMode(.inline)
    }
}
