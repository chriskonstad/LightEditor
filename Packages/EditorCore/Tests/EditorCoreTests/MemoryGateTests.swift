import Foundation
import Synchronization
import Testing
@testable import EditorCore

/// The memory gate: big jobs side by side while they fit, one at a time when they
/// don't, never stuck, and never waiting on themselves.
@Suite struct MemoryGateTests {
    private static let mb = 1 << 20

    /// A value shared with the jobs' closures.
    final class Shared<Value: Sendable>: Sendable {
        private let value: Mutex<Value>
        init(_ value: Value) { self.value = Mutex(value) }
        func withLock<R: Sendable>(_ body: (inout Value) -> R) -> R { value.withLock { body(&$0) } }
    }

    /// A gate over a pretend 1000 MB limit with 75% budget, where the app uses `footprint`.
    private func gate(footprint: Int = 100 * mb, maxWait: Duration = .seconds(30), relieved: Shared<Int>? = nil) -> MemoryGate {
        MemoryGate(limit: 1000 * Self.mb, budget: 0.75, maxWait: maxWait,
                   measure: { MemorySnapshot(footprint: footprint, available: 1000 * Self.mb - footprint) },
                   relieve: { _ in relieved?.withLock { $0 += 1 } })
    }

    /// Waits until `condition` holds, polling (a few seconds at most).
    private func eventually(_ condition: @Sendable () async -> Bool) async -> Bool {
        for _ in 0..<300 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    @Test func jobsThatFitRunSideBySide() async throws {
        let gate = gate()
        let inside = Shared(0), most = Shared(0)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<3 {
                group.addTask {
                    try await gate.run("job", bytes: 150 * Self.mb) {
                        let now = inside.withLock { $0 += 1; return $0 }
                        most.withLock { $0 = max($0, now) }
                        try await Task.sleep(for: .milliseconds(100))
                        inside.withLock { $0 -= 1 }
                    }
                }
            }
            try await group.waitForAll()
        }
        // 100 in use + 3 × 150 = 550 MB, under the 750 MB budget.
        #expect(most.withLock { $0 } == 3)
    }

    @Test func jobsThatDontFitRunOneAtATime() async throws {
        let relieved = Shared(0)
        let gate = gate(relieved: relieved)
        let inside = Shared(0), most = Shared(0)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<3 {
                group.addTask {
                    try await gate.run("job", bytes: 500 * Self.mb) {
                        let now = inside.withLock { $0 += 1; return $0 }
                        most.withLock { $0 = max($0, now) }
                        try await Task.sleep(for: .milliseconds(50))
                        inside.withLock { $0 -= 1 }
                    }
                }
            }
            try await group.waitForAll()
        }
        #expect(most.withLock { $0 } == 1)
        #expect(relieved.withLock { $0 } > 0, "idle memory should be freed before a job waits")
        #expect(await gate.activeCount == 0)
    }

    @Test func aJobBiggerThanTheBudgetStillRunsAlone() async throws {
        let gate = gate(footprint: 600 * Self.mb)
        let ran = try await gate.run("huge", bytes: 2000 * Self.mb) { true }
        #expect(ran)
    }

    @Test func nestedWorkRunsUnderTheOuterReservation() async throws {
        let gate = gate()
        // The inner job alone wouldn't fit beside the outer one; it must not wait for it.
        let result = try await gate.run("export", bytes: 600 * Self.mb) {
            try await gate.run("its decode", bytes: 600 * Self.mb) { 42 }
        }
        #expect(result == 42)
        let token = try await gate.run("export", bytes: 600 * Self.mb) {
            try await gate.reserve("its decode", bytes: 600 * Self.mb)
        }
        #expect(token == nil, "a reservation inside another is the outer one's")
    }

    @Test func higherPriorityWaitersGoFirst() async throws {
        let gate = gate()
        let order = Shared<[String]>([])
        let release = Shared<CheckedContinuation<Void, Never>?>(nil)
        let holder = Task {
            try await gate.run("holder", bytes: 600 * Self.mb) {
                await withCheckedContinuation { continuation in release.withLock { $0 = continuation } }
            }
        }
        #expect(await eventually { release.withLock { $0 != nil } })
        let background = Task { try await gate.run("bulk", bytes: 600 * Self.mb, priority: .background) { order.withLock { $0.append("bulk") } } }
        try await Task.sleep(for: .milliseconds(50))
        let now = Task { try await gate.run("open", bytes: 600 * Self.mb, priority: .now) { order.withLock { $0.append("open") } } }
        try await Task.sleep(for: .milliseconds(50))
        release.withLock { $0?.resume() }
        try await holder.value
        try await background.value
        try await now.value
        #expect(order.withLock { $0 } == ["open", "bulk"])
    }

    @Test func aCancelledWaiterLeavesTheQueue() async throws {
        let gate = gate()
        let release = Shared<CheckedContinuation<Void, Never>?>(nil)
        let holder = Task {
            try await gate.run("holder", bytes: 600 * Self.mb) {
                await withCheckedContinuation { continuation in release.withLock { $0 = continuation } }
            }
        }
        #expect(await eventually { release.withLock { $0 != nil } })
        let waiter = Task { try await gate.run("waiter", bytes: 600 * Self.mb) { "ran" } }
        try await Task.sleep(for: .milliseconds(50))
        waiter.cancel()
        await #expect(throws: CancellationError.self) { try await waiter.value }
        release.withLock { $0?.resume() }
        try await holder.value
        #expect(await gate.activeCount == 0)
    }

    @Test func aWaiterStartsAnywayAfterTheLongestWait() async throws {
        let gate = gate(maxWait: .milliseconds(100))
        let release = Shared<CheckedContinuation<Void, Never>?>(nil)
        let holder = Task {
            try await gate.run("holder", bytes: 600 * Self.mb) {
                await withCheckedContinuation { continuation in release.withLock { $0 = continuation } }
            }
        }
        #expect(await eventually { release.withLock { $0 != nil } })
        let ran = try await gate.run("waiter", bytes: 600 * Self.mb) { true }
        #expect(ran, "a waiter must not wait forever")
        release.withLock { $0?.resume() }
        try await holder.value
    }

    @Test func optionalWorkFailsWithoutRoomInsteadOfStarting() async throws {
        let gate = gate(footprint: 800 * Self.mb)
        await #expect(throws: MemoryError.self) {
            try await gate.run("Remove with diffusion", bytes: 1400 * Self.mb, requiring: 1100 * Self.mb) { true }
        }
        #expect(await gate.activeCount == 0)
        // With room, it runs.
        let roomy = self.gate(footprint: 100 * Self.mb)
        #expect(try await roomy.run("Remove with diffusion", bytes: 500 * Self.mb, requiring: 800 * Self.mb) { true })
    }

    @Test func costsGrowWithThePhoto() {
        let small = MemoryCost.fullRender(nativePixels: 24e6)
        let big = MemoryCost.fullRender(nativePixels: 61e6)
        #expect(big > small)
        // A 61 MP save measured 1.2–1.4 GB on an iPhone 16 Pro; the estimate leans high.
        #expect(big > 1_300 * Self.mb && big < 2_000 * Self.mb)
        #expect(MemoryCost.fullRender(nativePixels: 61e6, outputScale: 0.5) < big)
        #expect(MemoryCost.previewDecode(nativePixels: 61e6) < big)
    }

    @Test func decodeCacheFollowsTheProcessLimit() {
        // An iPhone with a 3 GB limit keeps 192 MB of decodes; a small limit keeps 96 MB at least.
        #expect(DecodeCache.defaultMemoryLimit(processLimit: 3072 * Self.mb, physical: 8 << 30) == 192 * Self.mb)
        #expect(DecodeCache.defaultMemoryLimit(processLimit: 1024 * Self.mb, physical: 4 << 30) == 96 * Self.mb)
        #expect(DecodeCache.defaultMemoryLimit(processLimit: 6144 * Self.mb, physical: 12 << 30) == 256 * Self.mb)
        // The Mac has no such limit: a 24th of the RAM.
        #expect(DecodeCache.defaultMemoryLimit(processLimit: nil, physical: 24 << 30) == 1 << 30)
    }

    @Test func snapshotsDescribeThemselves() {
        let phone = MemorySnapshot(footprint: 1300 * Self.mb, available: 1772 * Self.mb)
        #expect(phone.limit == 3072 * Self.mb)
        #expect(phone.summary == "1.27 of 3.00 GB")
        #expect(MemoryLevel(phone) == .normal)
        #expect(MemoryLevel(MemorySnapshot(footprint: 2300 * Self.mb, available: 700 * Self.mb)) == .elevated)
        #expect(MemoryLevel(MemorySnapshot(footprint: 2700 * Self.mb, available: 300 * Self.mb)) == .critical)
        let mac = MemorySnapshot(footprint: 640 * Self.mb, available: nil)
        #expect(mac.limit == nil)
        #expect(mac.summary == "640 MB")
        #expect(MemoryLevel(mac) == .normal)
        #expect(MemorySnapshot.current().footprint > 0)
    }
}
