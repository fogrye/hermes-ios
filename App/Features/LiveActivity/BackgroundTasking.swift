import UIKit

/// The short background time iOS grants (`UIApplication.beginBackgroundTask`): about half a minute in which the process
/// still runs and the WebSocket stays up. Faked in tests.
@MainActor
protocol BackgroundTasking: AnyObject {
    /// `expiration` runs when the system takes the time back; the task must be ended then (or earlier) with `end`.
    func begin(name: String, expiration: @escaping @MainActor () -> Void) -> UIBackgroundTaskIdentifier
    func end(_ task: UIBackgroundTaskIdentifier)
}

@MainActor
final class UIApplicationBackgroundTasks: BackgroundTasking {
    func begin(name: String, expiration: @escaping @MainActor () -> Void) -> UIBackgroundTaskIdentifier {
        UIApplication.shared.beginBackgroundTask(withName: name) {
            // The handler runs on the main thread.
            MainActor.assumeIsolated { expiration() }
        }
    }

    func end(_ task: UIBackgroundTaskIdentifier) {
        UIApplication.shared.endBackgroundTask(task)
    }
}
