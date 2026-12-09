// The continued-processing task that keeps downloads running in the background: the system
// expires it on a queue of its own, never the main one (BGTaskScheduler calls the expiration
// handler from a global queue), typically once the app is in the background, as when Picture in
// Picture starts. Handling that on the main actor's assumption stopped the app.
#if os(iOS)
import Foundation
import Testing
@testable import Moonrise

@MainActor
struct ContinuedDownloadTaskTests {
    /// Stands in for a BGContinuedProcessingTask.
    final class FakeTask: ContinuedTask, @unchecked Sendable {
        let progress = Progress()
        var expirationHandler: (() -> Void)?
        private let lock = NSLock()
        private var ends: [Bool] = []
        var completions: [Bool] { lock.withLock { ends } }
        func updateTitle(_ title: String, subtitle: String) {}
        func setTaskCompleted(success: Bool) { lock.withLock { ends.append(success) } }
    }

    /// Calls the task's expiration handler as the system does: on a global queue.
    private func expireAsTheSystemDoes(_ task: FakeTask) async -> Bool {
        let handler = task.expirationHandler
        return await withCheckedContinuation { c in
            DispatchQueue.global().async {
                let onMain = Thread.isMainThread
                handler?()
                c.resume(returning: onMain)
            }
        }
    }

    private func settle(until done: () -> Bool) async {
        for _ in 0..<100 where !done() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func theSystemExpiringTheTaskOffTheMainThreadEndsIt() async {
        if #available(iOS 26.0, *) {
            let controller = ContinuedDownloadTask()
            let task = FakeTask()
            controller.started(task)
            #expect(controller.current === task)
            #expect(task.expirationHandler != nil)

            let onMain = await expireAsTheSystemDoes(task)
            #expect(!onMain)
            // Ended at once, where the system called (it ends the app otherwise)…
            #expect(task.completions == [false])
            // …and forgotten on the main actor.
            await settle { controller.current == nil }
            #expect(controller.current == nil)
        }
    }

    @Test func aLateExpiryLeavesTheNextTaskAlone() async {
        if #available(iOS 26.0, *) {
            let controller = ContinuedDownloadTask()
            let first = FakeTask()
            controller.started(first)
            _ = await expireAsTheSystemDoes(first)
            let second = FakeTask()
            controller.started(second)
            try? await Task.sleep(for: .milliseconds(100))
            #expect(controller.current === second)
            #expect(second.completions.isEmpty)
        }
    }

    @Test func finishingEndsTheTaskOnce() async {
        if #available(iOS 26.0, *) {
            let controller = ContinuedDownloadTask()
            let task = FakeTask()
            controller.started(task)
            controller.update(fraction: 0.5, title: "A film", subtitle: "1 GB of 2 GB")
            #expect(task.progress.completedUnitCount == 500)
            controller.finish(success: true)
            #expect(task.completions == [true])
            #expect(controller.current == nil)
        }
    }
}
#endif
