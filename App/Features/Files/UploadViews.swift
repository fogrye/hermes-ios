import HermesCore
import SwiftUI

/// The strip at the bottom of a folder while something goes up into it (or failed to): what is being sent, how far it is,
/// Cancel; and for a failure the reason with Retry and Dismiss. Absent when nothing is in flight.
struct UploadBar: View {
    let center: UploadCenter
    let folder: String

    var body: some View {
        let jobs = center.jobs(in: folder)
        let active = jobs.filter(\.isActive)
        let failed = jobs.filter { if case .failed = $0.state { true } else { false } }
        VStack(spacing: 0) {
            if !active.isEmpty { activeRow(active) }
            if let first = failed.first { failedRow(first, count: failed.count) }
        }
        .background(Theme.surface)
        .animation(.smooth(duration: 0.25), value: jobs.map(\.state))
        .accessibilityIdentifier("files.uploads")
    }

    private func activeRow(_ active: [UploadCenter.Job]) -> some View {
        let running = active.first { if case .uploading = $0.state { true } else { false } }
        let progress: TransferProgress? = if case let .uploading(value)? = running?.state { value } else { nil }
        return HStack(spacing: Theme.Spacing.m) {
            if let fraction = progress?.fraction {
                ProgressView(value: fraction).progressViewStyle(.circular)
            } else {
                ProgressView()
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(title(active, running: running))
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .fadeMiddleTruncation()
                Text(subtitle(active, progress: progress))
                    .font(Font.meta(.caption))
                    .foregroundStyle(Theme.ink3)
                    .lineLimit(1)
            }
            Spacer(minLength: Theme.Spacing.s)
            Button("Cancel") { center.cancelAll(in: folder) }
                .font(.subheadline)
                .accessibilityIdentifier("files.uploads.cancel")
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.s)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("files.uploads.active")
    }

    private func title(_ active: [UploadCenter.Job], running: UploadCenter.Job?) -> String {
        if active.count == 1 { return "Uploading \(active[0].name)" }
        return "Uploading \(active.count) files"
    }

    private func subtitle(_ active: [UploadCenter.Job], progress: TransferProgress?) -> String {
        let isUploading = active.contains { if case .uploading = $0.state { true } else { false } }
        if active.contains(where: { $0.state == .needsDecision }) && !isUploading {
            return "Waiting for your answer"
        }
        guard let progress else { return "Starting…" }
        let sent = ByteCountFormatter.string(fromByteCount: progress.completed, countStyle: .file)
        guard let total = progress.total else { return sent }
        return "\(sent) of \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))"
    }

    private func failedRow(_ job: UploadCenter.Job, count: Int) -> some View {
        let reason: String = if case let .failed(message) = job.state { message } else { "" }
        return HStack(spacing: Theme.Spacing.m) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 0) {
                Text(count == 1 ? "Couldn't upload \(job.name)" : "\(count) uploads failed")
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .fadeMiddleTruncation()
                Text(reason)
                    .font(Font.meta(.caption))
                    .foregroundStyle(Theme.ink3)
                    .lineLimit(2)
            }
            Spacer(minLength: Theme.Spacing.s)
            Button("Retry") { center.jobs(in: folder).forEach { center.retry($0.id) } }
                .font(.subheadline)
                .accessibilityIdentifier("files.uploads.retry")
            Button("Dismiss") { center.dismissFailures(in: folder) }
                .font(.subheadline)
                .accessibilityIdentifier("files.uploads.dismiss")
        }
        .padding(.horizontal, Theme.Spacing.l)
        .padding(.vertical, Theme.Spacing.s)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("files.uploads.failed")
    }
}

extension View {
    /// Asks what to do with an upload whose name the folder already has: Replace, Keep Both or Skip.
    func uploadConflictDialog(_ center: UploadCenter) -> some View {
        modifier(UploadConflictDialog(center: center))
    }
}

private struct UploadConflictDialog: ViewModifier {
    let center: UploadCenter

    func body(content: Content) -> some View {
        let job = center.pendingConflict
        content.confirmationDialog(
            job.map { "“\($0.name)” already exists" } ?? "",
            isPresented: Binding(get: { job != nil }, set: { shown in if !shown, let job { center.decide(.skip, for: job.id) } }),
            titleVisibility: .visible,
            presenting: job
        ) { job in
            Button("Keep Both") { center.decide(.keepBoth, for: job.id) }
                .accessibilityIdentifier("files.conflict.keepBoth")
            Button("Replace", role: .destructive) { center.decide(.replace, for: job.id) }
                .accessibilityIdentifier("files.conflict.replace")
            Button("Skip", role: .cancel) { center.decide(.skip, for: job.id) }
                .accessibilityIdentifier("files.conflict.skip")
        } message: { _ in
            Text("A file with this name is already in this folder.")
        }
    }
}
