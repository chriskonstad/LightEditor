import Foundation
import Synchronization
import Testing
@testable import EditorCore

@Suite struct RenderGateTests {
    @Test func urgentRendersGoAheadOfQueuedOnes() async throws {
        let gate = RenderGate()
        let order = Mutex<[String]>([])
        let (release, open) = AsyncStream<Void>.makeStream()
        let queuedCount = Mutex(0)
        // Hold the gate with a bulk render, then queue more behind it.
        let first = Task {
            try await gate.run {
                for await _ in release { break }
                order.withLock { $0.append("bulk 1") }
            }
        }
        try await Task.sleep(for: .milliseconds(20))
        var waiting: [Task<Void, any Error>] = []
        for (name, priority) in [("bulk 2", RenderPriority.background), ("leave", .soon), ("bulk 3", .background), ("save now", .now), ("leave 2", .soon)] {
            waiting.append(Task {
                try await gate.run(priority: priority, queued: { queuedCount.withLock { $0 += 1 } }) {
                    order.withLock { $0.append(name) }
                }
            })
            // Queue them in this order.
            for _ in 0..<200 where queuedCount.withLock({ $0 }) < waiting.count { try await Task.sleep(for: .milliseconds(2)) }
        }
        open.yield()
        try await first.value
        for task in waiting { try await task.value }
        #expect(order.withLock { $0 } == ["bulk 1", "save now", "leave", "leave 2", "bulk 2", "bulk 3"])
    }

    /// A render cancelled while it waits leaves the queue at once, and the ones
    /// behind it still run in order. It used to wait for its turn just to give up.
    @Test func aCancelledWaitLeavesTheQueueAtOnce() async throws {
        let gate = RenderGate()
        let order = Mutex<[String]>([])
        let (release, open) = AsyncStream<Void>.makeStream()
        let queuedCount = Mutex(0)
        let first = Task { try await gate.run { for await _ in release { break }; order.withLock { $0.append("first") } } }
        try await Task.sleep(for: .milliseconds(20))
        func queue(_ name: String) async throws -> Task<Void, any Error> {
            let before = queuedCount.withLock { $0 }
            let task = Task { try await gate.run(queued: { queuedCount.withLock { $0 += 1 } }) { order.withLock { $0.append(name) } } }
            for _ in 0..<200 where queuedCount.withLock({ $0 }) == before { try await Task.sleep(for: .milliseconds(2)) }
            return task
        }
        let abandoned = try await queue("abandoned")
        let next = try await queue("next")
        abandoned.cancel()
        // Opens the gate after 20 s, so a wait that ignores cancellation fails, not hangs.
        let watchdog = Task { try await Task.sleep(for: .seconds(20)); open.yield() }
        let start = ContinuousClock.now
        await #expect(throws: CancellationError.self) { try await abandoned.value }
        #expect(ContinuousClock.now - start < .seconds(15), "it waited for its turn")
        watchdog.cancel()
        open.yield()
        try await first.value
        try await next.value
        #expect(order.withLock { $0 } == ["first", "next"])
    }
}
