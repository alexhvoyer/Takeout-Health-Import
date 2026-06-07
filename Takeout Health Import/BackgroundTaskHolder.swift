import UIKit

/// Wraps `UIApplication.beginBackgroundTask(withName:expirationHandler:)` so
/// long-running work gets the ~30-second grace window iOS grants when the
/// app moves to background. Without this, the work would be suspended the
/// instant the user switches apps; with it, we get a chance to settle the
/// Live Activity into a final state.
///
/// The expiration handler is **mandatory** — without one, iOS would
/// terminate the app outright instead of just suspending the task.
///
/// One holder per long-running operation. Call `begin()` when the work
/// starts, `end()` on completion. The expiration handler also calls `end()`
/// so the bookkeeping never leaks.
@MainActor
final class BackgroundTaskHolder {
    private var taskID: UIBackgroundTaskIdentifier = .invalid
    let name: String

    init(name: String) { self.name = name }

    func begin() {
        guard taskID == .invalid else { return }
        taskID = UIApplication.shared.beginBackgroundTask(withName: name) {
            // Strong capture is deliberate. The expiration handler MUST
            // call `endBackgroundTask` synchronously or iOS terminates the
            // process — capturing weak would risk a nil self losing the
            // taskID and triggering 0xDEAD. Holders are owned by long-lived
            // @MainActor @Observable managers, so the strong reference
            // doesn't create a retain cycle in practice.
            self.end()
        }
    }

    func end() {
        guard taskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(taskID)
        taskID = .invalid
    }
}
