#if DEBUG
import Foundation
import Synchronization

/// Debug-only main-thread stall log for profiling runs (`HERMES_STALL_LOG=<file>`): a background thread posts a block to
/// the main queue every 5 ms and writes a line `<epoch seconds> <stall ms>` whenever the main queue answered later than
/// 30 ms. Wall-clock, so it also sees time the main thread spends blocked (which Time Profiler does not sample).
/// Nothing runs unless the variable is set; compiled out of Release.
nonisolated enum StallMeter {
    private static let started = Mutex(false)

    static func startIfRequested() {
        guard let path = ProcessInfo.processInfo.environment["HERMES_STALL_LOG"], !path.isEmpty else { return }
        guard started.withLock({ old in defer { old = true }; return !old }) else { return }
        FileManager.default.createFile(atPath: path, contents: nil)
        guard let handle = FileHandle(forWritingAtPath: path) else { return }
        let thread = Thread {
            let origin = DispatchTime.now().uptimeNanoseconds
            let epoch = Date().timeIntervalSince1970
            let probe = DispatchSemaphore(value: 0)
            while true {
                let posted = DispatchTime.now().uptimeNanoseconds
                DispatchQueue.main.async { probe.signal() }
                probe.wait()
                let answered = DispatchTime.now().uptimeNanoseconds
                let stall = Double(answered - posted) / 1e6
                if stall > 30 {
                    let line = String(format: "%.3f %.1f\n", epoch + Double(posted - origin) / 1e9, stall)
                    try? handle.write(contentsOf: Data(line.utf8))
                }
                Thread.sleep(forTimeInterval: 0.005)
            }
        }
        thread.qualityOfService = .userInteractive
        thread.name = "StallMeter"
        thread.start()
    }
}
#endif
