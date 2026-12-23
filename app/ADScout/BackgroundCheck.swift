import Foundation
import BackgroundTasks
import UserNotifications

/// Alerts-lite: no push server, no promises about
/// timing. If the user turns background checks
/// on, iOS wakes the app now and then, the watchlist is
/// re-checked against the bridge, and genuinely new hits
/// post one local notification. The first background run
/// only stores a baseline — it never notifies.
enum BackgroundCheck {
    static let taskIdentifier = "com.yapbuster.app.watchlistcheck"

    /// Must be called before the app finishes launching.
    static func registerHandler() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskIdentifier, using: nil) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            handle(refreshTask)
        }
    }

    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: taskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 4 * 60 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    static func cancel() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskIdentifier)
    }

    static func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// setTaskCompleted must be called exactly once, so
    /// the work and the expiration handler race through
    /// this lock-guarded flag.
    private final class CompletionFlag {
        private let lock = NSLock()
        private var done = false
        func claim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if done { return false }
            done = true
            return true
        }
    }

    private static func handle(_ task: BGAppRefreshTask) {
        schedule() // keep the chain going while the toggle is on

        let store = ScoutStore()
        guard store.backgroundChecks else {
            task.setTaskCompleted(success: true)
            return
        }

        let completion = CompletionFlag()
        let work = Task {
            let fresh = await store.checkWatchlist()
            if store.backgroundBaselineDone {
                notify(hits: fresh)
            } else {
                store.backgroundBaselineDone = true
                store.save()
            }
            // Saves are coalesced on a timer (1.9); the
            // background task ends here, so land the write
            // synchronously before completing.
            store.flushPendingSave()
            if completion.claim() { task.setTaskCompleted(success: true) }
        }
        task.expirationHandler = {
            work.cancel()
            if completion.claim() { task.setTaskCompleted(success: false) }
        }
    }

    private static func notify(hits: [Hit]) {
        guard !hits.isEmpty else { return }
        let content = UNMutableNotificationContent()
        content.title = "Yapbuster"
        if hits.count == 1, let hit = hits.first {
            content.body = "\(hit.title): \(hit.reason)."
        } else {
            content.body = "\(hits.count) watchlist updates, including \(hits[0].title): \(hits[0].reason)."
        }
        content.sound = .default
        let request = UNNotificationRequest(identifier: "adscout-\(Date().timeIntervalSince1970)",
                                            content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
