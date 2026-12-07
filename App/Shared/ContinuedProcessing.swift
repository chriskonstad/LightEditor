#if os(iOS)
import BackgroundTasks
import EditorCore
import os
import Synchronization

/// Keeps a long job running when the app goes to the background or the screen locks.
///
/// Each covered job:
/// - Acquires a `ScreenAwake.Token` so the phone does not auto-lock on its own mid-batch.
/// - Registers and submits its own `BGContinuedProcessingTask` so if the user manually
///   locks the screen or switches apps, iOS keeps the app running with a Live Activity
///   on the Lock Screen and Dynamic Island, requesting background GPU access where
///   supported (falling back to CPU-only continued processing if GPU submission is denied).
/// - Signals `RenderAvailability.shared` while a GPU-backed task is active so `Exporter`
///   renders at full speed in the background when granted, or pauses safely until resume
///   instead of failing when background GPU is unavailable.
@MainActor
enum ContinuedProcessing {
    nonisolated private static let log = Logger(subsystem: Signposts.subsystem, category: "background")

    /// Must match the wildcard in `BGTaskSchedulerPermittedIdentifiers` (App/Resources/Info.plist).
    private static var prefix: String { (Bundle.main.bundleIdentifier ?? "lighteditor") + ".bulk" }

    /// Asks iOS to keep `job` running in the background. Call it while the app is in the
    /// foreground, right after the user starts the job.
    static func cover(_ job: Job) {
        let awake = ScreenAwake.acquire()
        let baseOnChange = job.onChange
        job.onChange = { job in
            baseOnChange?(job)
            if !job.isActive { awake.release() }
        }
        guard job.isActive else {
            awake.release()
            return
        }

        let identifier = "\(prefix).\(job.id.uuidString)"
        let gpuGranted = Mutex(false)
        // Each identifier is registered once, for this job only; continued processing
        // tasks may register after launch.
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            MainActor.assumeIsolated {
                guard let task = task as? BGContinuedProcessingTask else { return }
                run(task, for: job, hasGPU: gpuGranted.withLock { $0 }, awake: awake)
            }
        }
        guard registered else {
            log.error("Couldn't register \(identifier, privacy: .public); is the prefix in BGTaskSchedulerPermittedIdentifiers?")
            return
        }
        let title = job.label
        let subtitle = job.detail ?? "Starting…"
        // Submission can block, so it stays off the main thread.
        Task.detached(priority: .userInitiated) {
            let wantsGPU = BGTaskScheduler.supportedResources.contains(.gpu)
            if wantsGPU {
                let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: title, subtitle: subtitle)
                request.strategy = .queue
                request.requiredResources = .gpu
                gpuGranted.withLock { $0 = true }
                do {
                    try await BGTaskScheduler.shared.submitTaskRequest(request)
                    log.notice("Continued processing accepted for \(title, privacy: .public) (background GPU: true)")
                    return
                } catch {
                    gpuGranted.withLock { $0 = false }
                    log.warning("Continued processing with GPU rejected for \(title, privacy: .public): \(error.localizedDescription, privacy: .public); retrying without GPU")
                }
            }
            let fallback = BGContinuedProcessingTaskRequest(identifier: identifier, title: title, subtitle: subtitle)
            fallback.strategy = .queue
            do {
                try await BGTaskScheduler.shared.submitTaskRequest(fallback)
                log.notice("Continued processing accepted for \(title, privacy: .public) (background GPU: false)")
            } catch {
                log.error("Continued processing for \(title, privacy: .public) wasn't accepted: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Mirrors the job into the task until it ends, and stops the job if iOS or the user ends the task.
    private static func run(_ task: BGContinuedProcessingTask, for job: Job, hasGPU: Bool, awake: ScreenAwake.Token) {
        guard job.isActive else {
            awake.release()
            task.setTaskCompleted(success: job.state == .finished)
            return
        }
        let units: Int64 = 1000
        task.progress.totalUnitCount = units
        var completed = false
        var lastSubtitle = job.detail ?? "Working…"

        if hasGPU {
            Task { await RenderAvailability.shared.beginBackgroundGPU() }
        }

        func finishTask(success: Bool) {
            guard !completed else { return }
            completed = true
            job.onChange = nil
            awake.release()
            if hasGPU {
                Task { await RenderAvailability.shared.endBackgroundGPU() }
            }
            task.setTaskCompleted(success: success)
        }

        task.expirationHandler = {
            Task { @MainActor in
                log.notice("Continued processing expired for \(job.label, privacy: .public)")
                job.cancel()
                finishTask(success: false)
            }
        }

        job.onChange = { job in
            task.progress.completedUnitCount = Int64((job.progress ?? 0) * Double(units))
            if let detail = job.detail, !detail.isEmpty { lastSubtitle = detail }
            task.updateTitle(job.label, subtitle: lastSubtitle)
            guard !job.isActive else { return }
            log.notice("Continued processing ended for \(job.label, privacy: .public): \(String(describing: job.state), privacy: .public)")
            finishTask(success: job.state == .finished)
        }
        job.onChange?(job)
    }
}
#endif
