import Foundation

/// Tracks whether Metal GPU rendering is currently permitted: either the app is in
/// the foreground, or iOS has an active `BGContinuedProcessingTask` with background
/// GPU access.
///
/// When the app enters the background on iOS without background GPU permission,
/// `Exporter` waits here instead of failing a batch export with
/// `kIOGPUCommandBufferCallbackErrorBackgroundExecutionNotPermitted`, and resumes
/// as soon as background GPU access activates or the user returns to the app.
public actor RenderAvailability {
    public static let shared = RenderAvailability()

    private var inBackground = false
    private var backgroundGPUGrants = 0
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, any Error>)] = []

    public init() {}

    /// True when the app is in the foreground or iOS has granted background GPU execution.
    public var isGPUPermitted: Bool { !inBackground || backgroundGPUGrants > 0 }

    /// Called by the app on foreground/background transitions.
    public func setInBackground(_ background: Bool) {
        inBackground = background
        if isGPUPermitted { resumeAll() }
    }

    /// Called when a GPU-backed `BGContinuedProcessingTask` begins executing.
    public func beginBackgroundGPU() {
        backgroundGPUGrants += 1
        if isGPUPermitted { resumeAll() }
    }

    /// Called when a GPU-backed `BGContinuedProcessingTask` finishes or expires.
    public func endBackgroundGPU() {
        backgroundGPUGrants = max(0, backgroundGPUGrants - 1)
    }

    /// Suspends until GPU rendering is permitted, or throws `CancellationError` if cancelled.
    /// `onPause` is called once if the caller has to wait.
    public func waitUntilGPUPermitted(onPause: @Sendable () -> Void = {}) async throws {
        try Task.checkCancellation()
        guard !isGPUPermitted else { return }
        onPause()
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if isGPUPermitted {
                    continuation.resume()
                } else {
                    waiters.append((id, continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
        try Task.checkCancellation()
    }

    private func cancelWaiter(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiters.remove(at: index)
        waiter.continuation.resume(throwing: CancellationError())
    }

    private func resumeAll() {
        let pending = waiters
        waiters.removeAll()
        for waiter in pending { waiter.continuation.resume() }
    }
}
