import Foundation
import HermesMedia

/// What a stored report came from: the daily performance metrics, the diagnostics (crashes, hangs, CPU and disk-write
/// exceptions, slow launches) iOS collected for the app, or the app's own account of a failed upload (`UploadFailure`) or
/// of a photo or file that could not be attached (`AttachmentLoadFailure`).
nonisolated enum DiagnosticsKind: String, Sendable {
    case metrics
    case diagnostics
    case upload
    case attach
}

/// One report file in the store.
nonisolated struct DiagnosticsReport: Equatable, Identifiable, Sendable {
    let url: URL
    let bytes: Int

    var id: String { name }
    var name: String { url.lastPathComponent }
}

/// The MetricKit payloads this device received, kept as the JSON iOS produced them in `Application Support/Diagnostics/`,
/// one file per payload, and one per failed upload. Nothing here leaves the device: the reader shares the files from
/// Settings or not at all.
///
/// A file is named `<end of the reported period, UTC, yyyyMMddTHHmmssZ>-<kind>-<random>.json`, so the names sort in the order
/// of the periods and neither listing nor pruning needs a file's timestamps or its content: a file that does not parse (or
/// is empty) is listed, counted and pruned like any other. Bounded by `maxFiles` files and `maxBytes` bytes together, the
/// oldest period going first. An actor, so the file work runs off the main actor and in order.
actor DiagnosticsStore {
    /// Where the app keeps its reports.
    static let standard = DiagnosticsStore(
        directory: URL.applicationSupportDirectory.appending(path: "Diagnostics", directoryHint: .isDirectory)
    )

    nonisolated let directory: URL
    private let maxFiles: Int
    private let maxBytes: Int
    private let fileManager = FileManager.default

    init(directory: URL, maxFiles: Int = 30, maxBytes: Int = 5 * 1024 * 1024) {
        self.directory = directory
        self.maxFiles = maxFiles
        self.maxBytes = maxBytes
    }

    /// Writes one payload's JSON atomically, then prunes. Returns the file, or `nil` when it was not kept: nothing to write,
    /// bigger than the whole byte bound (it would push every older report out and then go itself), or older than every
    /// stored report with no room left.
    @discardableResult
    func save(_ json: Data, kind: DiagnosticsKind, periodEnd: Date) throws -> URL? {
        guard !json.isEmpty, json.count <= maxBytes else { return nil }
        try prepareDirectory()
        let suffix = UUID().uuidString.prefix(8).lowercased()
        let file = directory.appending(path: "\(Self.stamp(periodEnd))-\(kind.rawValue)-\(suffix).json")
        try json.write(to: file, options: .atomic)
        prune()
        return fileManager.fileExists(atPath: file.path) ? file : nil
    }

    /// Keeps why an upload failed.
    func record(_ failure: UploadFailure, at date: Date = Date()) {
        AppLog.diagnostics.error("\(failure.stage.rawValue, privacy: .public) failed: \(failure.error, privacy: .public)")
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try save(encoder.encode(failure), kind: .upload, periodEnd: date)
        } catch {
            AppLog.diagnostics.error("could not store an upload report: \(String(describing: error), privacy: .public)")
        }
    }

    /// Keeps why a photo or file could not be attached.
    func record(_ failure: AttachmentLoadFailure, at date: Date = Date()) {
        AppLog.diagnostics.error("attaching failed: \(String(describing: failure.attempts), privacy: .public)")
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try save(encoder.encode(failure), kind: .attach, periodEnd: date)
        } catch {
            AppLog.diagnostics.error("could not store an attachment report: \(String(describing: error), privacy: .public)")
        }
    }

    /// The stored reports, newest period first.
    func reports() -> [DiagnosticsReport] {
        let urls = (try? fileManager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey], options: [.skipsHiddenFiles]
        )) ?? []
        return urls
            .filter { $0.pathExtension == "json" }
            .compactMap { url -> DiagnosticsReport? in
                let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                guard values?.isRegularFile ?? true else { return nil }
                return DiagnosticsReport(url: url, bytes: values?.fileSize ?? 0)
            }
            .sorted { $0.name > $1.name }
    }

    /// How many reports are stored.
    func count() -> Int { reports().count }

    /// Deletes every report.
    func removeAll() {
        for report in reports() {
            remove(report)
        }
    }

    /// Zips the reports into a temporary file named for today and returns it. The file is the system's own archive of the
    /// directory (`NSFileCoordinator`'s `forUploading`), copied out because the system removes its copy when the block ends.
    /// The previous archive is removed first: the share sheet copies what it is given, so nothing is left to keep.
    func makeArchive(now: Date = Date()) throws -> URL {
        let folder = fileManager.temporaryDirectory.appending(path: "DiagnosticsShare", directoryHint: .isDirectory)
        try? fileManager.removeItem(at: folder)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let archive = folder.appending(path: "Hermes-Diagnostics-\(Self.stamp(now)).zip")

        var coordinationError: NSError?
        var copyError: (any Error)?
        NSFileCoordinator().coordinate(readingItemAt: directory, options: .forUploading, error: &coordinationError) { zipped in
            do { try fileManager.copyItem(at: zipped, to: archive) } catch { copyError = error }
        }
        if let coordinationError { throw coordinationError }
        if let copyError { throw copyError }
        return archive
    }

    // MARK: Files

    /// Creates the directory when it is missing and keeps it out of backups: the reports are diagnostic data for this
    /// device, not something to restore on another one.
    private func prepareDirectory() throws {
        guard !fileManager.fileExists(atPath: directory.path) else { return }
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = directory
        try? mutable.setResourceValues(values)
    }

    /// Removes the oldest reports until both bounds hold.
    private func prune() {
        var kept = reports()
        var total = kept.reduce(0) { $0 + $1.bytes }
        while let oldest = kept.last, kept.count > maxFiles || total > maxBytes {
            remove(oldest)
            total -= oldest.bytes
            kept.removeLast()
        }
    }

    private func remove(_ report: DiagnosticsReport) {
        do {
            try fileManager.removeItem(at: report.url)
        } catch {
            AppLog.diagnostics.error("could not remove \(report.name, privacy: .public): \(String(describing: error), privacy: .public)")
        }
    }

    /// `20261216T101530Z`: sorts as the date does.
    nonisolated static func stamp(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(
            format: "%04ld%02ld%02ldT%02ld%02ld%02ldZ",
            parts.year ?? 0, parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0
        )
    }
}
