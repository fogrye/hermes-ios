import Foundation
import MetricKit

/// Receives the payloads MetricKit delivers (iOS collects them while the app runs and hands them over on a later launch, at
/// most once a day) and keeps each one's JSON in the `DiagnosticsStore`. No SDK and no network: reports stay on the device
/// until the reader shares them from Settings.
///
/// MetricKit calls the subscriber on a background queue, so nothing here touches the main actor: the payload is turned into
/// bytes and a log line on that queue and written by the store's own executor.
nonisolated final class MetricKitReporter: NSObject, MXMetricManagerSubscriber, Sendable {
    static let shared = MetricKitReporter(store: .standard)

    private let store: DiagnosticsStore

    init(store: DiagnosticsStore) {
        self.store = store
    }

    /// Subscribes. At launch, before the first scene connects, so a payload waiting from the last run is delivered.
    func start() {
        MXMetricManager.shared.add(self)
    }

    func didReceive(_ payloads: [MXMetricPayload]) {
        for payload in payloads {
            let json = payload.jsonRepresentation()
            AppLog.diagnostics.info("\(Self.summary(of: payload, bytes: json.count), privacy: .public)")
            persist(json, kind: .metrics, periodEnd: payload.timeStampEnd)
        }
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            let json = payload.jsonRepresentation()
            AppLog.diagnostics.info("\(Self.summary(of: payload, bytes: json.count), privacy: .public)")
            persist(json, kind: .diagnostics, periodEnd: payload.timeStampEnd)
        }
    }

    private func persist(_ json: Data, kind: DiagnosticsKind, periodEnd: Date) {
        Task(priority: .utility) { [store] in
            do {
                try await store.save(json, kind: kind, periodEnd: periodEnd)
            } catch {
                let reason = String(describing: error)
                AppLog.diagnostics.error("could not store a \(kind.rawValue, privacy: .public) report: \(reason, privacy: .public)")
            }
        }
    }

    // MARK: Summaries

    /// One line: what the payload covers and the headline numbers. Only counts and figures: no stacks, no paths.
    static func summary(of payload: MXMetricPayload, bytes: Int) -> String {
        var parts = ["metrics \(payload.latestApplicationVersion)", period(payload.timeStampBegin, payload.timeStampEnd)]
        if let cpu = payload.cpuMetrics?.cumulativeCPUTime {
            parts.append("cpu \(Int(cpu.converted(to: .seconds).value)) s")
        }
        if let memory = payload.memoryMetrics?.peakMemoryUsage {
            parts.append("peak memory \(Int(memory.converted(to: .megabytes).value)) MB")
        }
        parts.append("\(bytes) bytes")
        return parts.joined(separator: ", ")
    }

    static func summary(of payload: MXDiagnosticPayload, bytes: Int) -> String {
        var parts = ["diagnostics", period(payload.timeStampBegin, payload.timeStampEnd)]
        parts.append("crashes \(payload.crashDiagnostics?.count ?? 0)")
        parts.append("hangs \(payload.hangDiagnostics?.count ?? 0)")
        parts.append("cpu exceptions \(payload.cpuExceptionDiagnostics?.count ?? 0)")
        parts.append("disk writes \(payload.diskWriteExceptionDiagnostics?.count ?? 0)")
        parts.append("slow launches \(payload.appLaunchDiagnostics?.count ?? 0)")
        parts.append("\(bytes) bytes")
        return parts.joined(separator: ", ")
    }

    private static func period(_ begin: Date, _ end: Date) -> String {
        "\(DiagnosticsStore.stamp(begin))–\(DiagnosticsStore.stamp(end))"
    }
}
