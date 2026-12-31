import Foundation
import HermesCore
import HermesMedia
import Testing
@testable import Hermes

/// A photo that cannot be attached says why, in the composer and in the diagnostics reports.
@MainActor
@Suite("Attachment failures")
struct AttachFailureTests {
    @Test func theReasonReachesTheComposerAndTheReport() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("attach-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DiagnosticsStore(directory: directory)
        let harness = ChatHarness(target: .newChat(profile: nil))
        harness.model.composer.attachFailed = { error in
            if let failure = error as? AttachmentLoadFailure { Task { await store.record(failure) } }
        }
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("gone-\(UUID().uuidString).heic")

        harness.model.composer.attach { try AttachmentLoader.load(fileURL: missing) }

        #expect(await eventually { harness.model.composer.attachmentError?.hasPrefix("That file couldn't be read: ") == true })
        #expect(harness.model.composer.attachmentError?.contains("(NSCocoaErrorDomain 260)") == true)
        var report = ""
        for _ in 0..<100 where report.isEmpty {
            if let first = await store.reports().first { report = try String(contentsOf: first.url, encoding: .utf8) }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(report.contains("NSCocoaErrorDomain") && report.contains("public.heic"))
        #expect(!report.contains("gone-"), "no file names")
    }
}
