import Foundation

#if os(iOS)
import ActivityKit
import BackgroundTasks

/// Drives the downloads Live Activity (Lock Screen + Dynamic Island).
@MainActor
final class DownloadActivityController {
    private var activity: Activity<DownloadActivityAttributes>?
    private var lastUpdate = Date.distantPast
    private var lastState: DownloadActivityAttributes.ContentState?

    func begin(title: String) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        if activity == nil {
            // Re-attach to one that survived an app relaunch.
            activity = Activity<DownloadActivityAttributes>.activities.first
        }
        guard activity == nil else { return }
        let state = DownloadActivityAttributes.ContentState(
            title: title, detail: "Starting…", progress: 0, bytesPerSecond: 0, queued: 0, isPaused: false, isFinished: false)
        activity = try? Activity.request(
            attributes: DownloadActivityAttributes(startedAt: Date()),
            content: ActivityContent(state: state, staleDate: nil),
            pushType: nil)
    }

    func update(title: String, detail: String, progress: Double, bytesPerSecond: Double, queued: Int) {
        guard let activity else { return }
        let state = DownloadActivityAttributes.ContentState(
            title: title, detail: detail, progress: progress, bytesPerSecond: bytesPerSecond,
            queued: queued, isPaused: false, isFinished: false)
        // ActivityKit throttles; ~1 update/sec is plenty and keeps us inside the budget.
        let significant = abs((lastState?.progress ?? -1) - progress) > 0.01 || lastState?.title != title
        guard Date().timeIntervalSince(lastUpdate) > 1, significant || Date().timeIntervalSince(lastUpdate) > 5 else { return }
        lastUpdate = Date()
        lastState = state
        Task { await activity.update(ActivityContent(state: state, staleDate: Date().addingTimeInterval(120))) }
    }

    func end(completedTitle: String?) {
        guard let activity else { return }
        self.activity = nil
        lastState = nil
        let final = DownloadActivityAttributes.ContentState(
            title: completedTitle ?? "Downloads", detail: "Ready to watch offline", progress: 1,
            bytesPerSecond: 0, queued: 0, isPaused: false, isFinished: true)
        Task {
            await activity.end(ActivityContent(state: final, staleDate: nil), dismissalPolicy: .after(Date().addingTimeInterval(8)))
        }
    }
}

/// What `ContinuedDownloadTask` uses of a continued-processing task (a test stands in for one).
protocol ContinuedTask: AnyObject {
    var progress: Progress { get }
    var expirationHandler: (() -> Void)? { get set }
    func updateTitle(_ title: String, subtitle: String)
    func setTaskCompleted(success: Bool)
}

@available(iOS 26.0, *)
extension BGContinuedProcessingTask: ContinuedTask {}

/// iOS 26 continued processing: a user-initiated task that keeps the app running in the
/// background with a system progress UI while downloads (notably over the tailnet) are in flight.
@available(iOS 26.0, *)
@MainActor
final class ContinuedDownloadTask {
    static let shared = ContinuedDownloadTask()
    private static let prefix = AppInfo.bundleId + ".downloads."

    private var task: (any ContinuedTask)?
    private var pendingIdentifier: String?

    /// The task the system is running now (tests).
    var current: (any ContinuedTask)? { task }

    func begin(title: String) {
        guard task == nil, pendingIdentifier == nil else { return }
        let identifier = Self.prefix + UUID().uuidString
        pendingIdentifier = identifier
        // The launch handler runs on the queue given here, the main one.
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, let t = t as? BGContinuedProcessingTask else { return }
                self.started(t)
            }
        }
        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: title, subtitle: "Preparing…")
        request.strategy = .queue
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            pendingIdentifier = nil
        }
    }

    /// The system started the task.
    func started(_ t: any ContinuedTask) {
        task = t
        pendingIdentifier = nil
        t.progress.totalUnitCount = 1000
        t.expirationHandler = { @Sendable [weak self, weak t] in
            guard let t else { return }
            self?.expired(t)
        }
    }

    /// The system takes the task back (the user stopped it, or it needs the resources). The
    /// framework calls the expiration handler on a queue of its own, not the launch handler's
    /// (the main one), so nothing here may assume the main actor: the task is ended where we are (as the system expects of
    /// an expired task, or it ends the app), and forgotten on the main actor. Downloads go on
    /// while the app runs (say, playing in Picture in Picture).
    nonisolated func expired(_ t: any ContinuedTask) {
        t.setTaskCompleted(success: false)
        let id = ObjectIdentifier(t)
        Task { @MainActor in
            if let task = self.task, ObjectIdentifier(task) == id { self.task = nil }
        }
    }

    func update(fraction: Double, title: String, subtitle: String) {
        guard let task else { return }
        task.progress.completedUnitCount = Int64(fraction * 1000)
        task.updateTitle("Downloading \(title)", subtitle: subtitle)
    }

    func finish(success: Bool) {
        if let task {
            task.progress.completedUnitCount = task.progress.totalUnitCount
            task.setTaskCompleted(success: success)
        }
        task = nil
        if let id = pendingIdentifier {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: id)
            pendingIdentifier = nil
        }
    }
}
#else

/// Live Activities are iOS-only; no-op elsewhere.
@MainActor
final class DownloadActivityController {
    func begin(title: String) {}
    func update(title: String, detail: String, progress: Double, bytesPerSecond: Double, queued: Int) {}
    func end(completedTitle: String?) {}
}
#endif
