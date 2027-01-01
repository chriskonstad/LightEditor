import Foundation
import os
import Synchronization

/// Thrown when a job can't get the memory it needs, so it fails with a reason
/// instead of iOS ending the app partway through it.
public enum MemoryError: Error, LocalizedError, Equatable {
    case notEnough(job: String, needed: Int, available: Int)

    public var errorDescription: String? {
        switch self {
        case .notEnough(let job, let needed, let available):
            "\(job) needs about \(MemoryMonitor.format(needed)) of memory, and this device has \(MemoryMonitor.format(available)) free for LightEditor right now. Close other apps and try again, or choose a lighter option."
        }
    }
}

/// What the big jobs cost in memory at their peak, to reserve before they start.
///
/// Measured on an iPhone 16 Pro with an α7R V's 61 MP ARWs (DESIGN.md, 2026-11-04):
/// a full-size save peaks at about 1.2–1.4 GB over the app's resting footprint,
/// most of it inside the RAW 9 decoder. These lean high on purpose: reserving too
/// much only makes a job wait for another to finish, while too little can end the app.
public enum MemoryCost {
    /// A full-size render (save, export) of an original with `nativePixels`, scaled
    /// to `outputScale` of its long edge.
    public static func fullRender(nativePixels: Double, outputScale: Double = 1) -> Int {
        // The decoder's own passes scale with the original; the graded output with what's rendered.
        let decoder = nativePixels * 14
        let output = nativePixels * outputScale * outputScale * 10
        return Int(decoder + output) + (64 << 20)
    }

    /// A preview decode (up to 2560 px) of a RAW with `nativePixels`: RAW 9 decodes it
    /// from one half-resolution pass.
    public static func previewDecode(nativePixels: Double) -> Int {
        Int(nativePixels * 6) + (64 << 20)
    }

    /// Vision's instance masks and sky, and Depth Anything, at 1536 px.
    public static let aiMask = 320 << 20
    /// LaMa at 512 or 1024 px, including the crop it reads from the original.
    public static func inpaint(engine: RemoveEngine) -> Int {
        switch engine {
        case .fast: 300 << 20
        case .standard: 700 << 20
        case .diffusion: diffusion
        }
    }
    /// Stable Diffusion's UNet, VAE and LaMa's first pass (DiffusionInpainter: ~1 GB of models).
    public static let diffusion = 1_400 << 20

    /// Whether a job that reserved `reserved` and rose `rose` overran it by enough to
    /// raise an alarm: half again and 256 MB more. The gate keeps jobs inside the limit
    /// only as far as their estimates hold.
    public static func isOverrun(reserved: Int, rose: Int) -> Bool {
        rose > reserved + reserved / 2 && rose - reserved > 256 << 20
    }
}

/// Lets the big jobs (full-size renders, RAW decodes, AI masks, Remove fills) start
/// only while their memory fits under the device's limit, so a phone runs them one
/// after another instead of all at once and over the limit. A Mac, with far more
/// room, still runs them side by side.
///
/// A job reserves its estimated peak (`MemoryCost`). It starts at once if nothing
/// else holds a reservation, or if what the app uses now plus every reservation plus
/// its own stays under `budget` of the limit; otherwise idle caches and models are
/// freed and, if that's not enough, it waits for a reservation to end. The first in
/// line always runs alone, so a job bigger than the budget still runs, just never
/// beside another one.
///
/// Work done inside a reservation (an export's own decodes and AI masks) runs under
/// it and never waits for another, so the gate can't deadlock on itself.
public actor MemoryGate {
    public static let shared = MemoryGate()

    /// Set while a task holds a reservation; nested gated work runs under it.
    @TaskLocal static var holding = false

    /// Whether the current task's work already runs under a reservation.
    public static var isHolding: Bool { holding }

    private struct Reservation {
        let label: String
        let bytes: Int
        let start: MemorySnapshot
        var peak: Int
        let started: ContinuousClock.Instant
    }

    private struct Waiter {
        let id: UUID
        let label: String
        let bytes: Int
        let priority: RenderPriority
        let resume: CheckedContinuation<Void, any Error>
    }

    private var reservations: [UUID: Reservation] = [:] { didSet { reserved.withLock { $0 = reservations.values.reduce(0) { $0 + $1.bytes } } } }
    private nonisolated let reserved = Mutex(0)
    /// What the jobs running now reserved in all, for `MemoryClimb`.
    public nonisolated var reservedBytes: Int { reserved.withLock { $0 } }
    private var waiting: [Waiter] = []
    private let budgetFraction: Double
    private let limit: Int
    private let measure: @Sendable () -> MemorySnapshot
    private let relieve: @Sendable (MemoryRelief) async -> Void
    private let maxWait: Duration
    private static let log = Logger(subsystem: Log.subsystem, category: "memory")

    /// - Parameters:
    ///   - limit: the process's memory limit (`MemoryMonitor.limit`).
    ///   - budget: the share of it reservations and what's in use may fill: 75% on iOS,
    ///     leaving room for the screen, Core Image's own buffers and the estimates' error.
    ///   - maxWait: a job that has waited this long starts anyway, as a last resort
    ///     against a wait that would never end.
    init(
        limit: Int = MemoryMonitor.shared.limit,
        budget: Double = 0.75,
        maxWait: Duration = .seconds(45),
        measure: @escaping @Sendable () -> MemorySnapshot = { MemoryMonitor.shared.sample() },
        relieve: @escaping @Sendable (MemoryRelief) async -> Void = { relief in
            MemoryMonitor.shared.relieve(relief, reason: "making room for a job")
            // Freeing happens in the background; give it a moment to show in the footprint.
            try? await Task.sleep(for: .milliseconds(150))
        }
    ) {
        self.limit = limit
        self.budgetFraction = budget
        self.maxWait = maxWait
        self.measure = measure
        self.relieve = relieve
    }

    var budget: Int { Int(Double(limit) * budgetFraction) }
    /// Reservations held now, for tests.
    var activeCount: Int { reservations.count }

    /// A reservation taken with `reserve`, to hand back with `release`.
    public struct Token: Sendable {
        let id: UUID
    }

    /// Runs `work` once `bytes` fits (see the type's notes). Work already inside a
    /// reservation runs at once. With `requiring`, a job that once its turn comes
    /// still finds less than that many bytes left under iOS's limit (after everything
    /// idle is freed) throws `MemoryError.notEnough` instead of starting: for optional
    /// work, like diffusion, that would otherwise take the app over its limit.
    public nonisolated func run<T: Sendable>(
        _ label: String,
        bytes: Int,
        priority: RenderPriority = .now,
        requiring: Int? = nil,
        _ work: @Sendable () async throws -> T
    ) async throws -> T {
        if Self.holding { return try await work() }
        let id = try await admit(label, bytes: bytes, priority: priority)
        if let requiring { try await ensureRoom(id, requiring: requiring) }
        do {
            let result = try await Self.$holding.withValue(true) { try await work() }
            await release(id)
            return result
        } catch {
            await release(id)
            throw error
        }
    }

    /// Takes a reservation for work that isn't one closure (a decode others can join
    /// once it has started). Nil when the current task already holds one. Hand it
    /// back with `release` when the work ends, however it ends.
    public nonisolated func reserve(_ label: String, bytes: Int, priority: RenderPriority = .now) async throws -> Token? {
        if Self.holding { return nil }
        return Token(id: try await admit(label, bytes: bytes, priority: priority))
    }

    public func release(_ token: Token?) {
        if let token { release(token.id) }
    }

    private func fits(_ bytes: Int, _ snapshot: MemorySnapshot) -> Bool {
        let reserved = reservations.values.reduce(0) { $0 + $1.bytes }
        return snapshot.footprint + reserved + bytes <= budget
    }

    private func admit(_ label: String, bytes: Int, priority: RenderPriority) async throws -> UUID {
        try Task.checkCancellation()
        var snapshot = measure()
        if !fits(bytes, snapshot) {
            // Free what nothing's using before deciding.
            await relieve(.idle)
            snapshot = measure()
        }
        if reservations.isEmpty || (waiting.isEmpty && fits(bytes, snapshot)) {
            return reserve(label, bytes: bytes, snapshot: snapshot)
        }
        let reserved = reservations.values.reduce(0) { $0 + $1.bytes }
        Self.log.notice("\(label, privacy: .public) waits for memory: needs \(MemoryMonitor.format(bytes), privacy: .public), using \(snapshot.summary, privacy: .public), \(MemoryMonitor.format(reserved), privacy: .public) reserved by \(self.reservations.values.map(\.label).joined(separator: ", "), privacy: .public)")
        ActivityTrail.shared.record(.memory, "\(label) waits for memory (needs \(MemoryMonitor.format(bytes)); \(reservations.values.map(\.label).joined(separator: ", ")) running)", memory: snapshot)
        let id = UUID()
        let started = ContinuousClock.now
        let maxWait = self.maxWait
        // A last resort: if nothing frees memory for this long, start anyway.
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: maxWait)
            await self?.expire(id)
        }
        defer { timeout.cancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled { return continuation.resume(throwing: CancellationError()) }
                let rank = Self.rank(priority)
                let index = waiting.firstIndex { Self.rank($0.priority) > rank } ?? waiting.endIndex
                waiting.insert(Waiter(id: id, label: label, bytes: bytes, priority: priority, resume: continuation), at: index)
            }
        } onCancel: {
            Task { await self.leave(id) }
        }
        Self.log.notice("\(label, privacy: .public) got its memory after \(Self.seconds(ContinuousClock.now - started), privacy: .public) s")
        return id
    }

    /// Once admitted: if even now there isn't room for the job, it doesn't start.
    private func ensureRoom(_ id: UUID, requiring: Int) async throws {
        guard let reservation = reservations[id] else { return }
        var snapshot = measure()
        guard let available = snapshot.available, available < requiring else { return }
        await relieve(.idle)
        snapshot = measure()
        guard let left = snapshot.available, left < requiring else { return }
        release(id)
        Self.log.error("\(reservation.label, privacy: .public) needs \(MemoryMonitor.format(requiring), privacy: .public) with \(MemoryMonitor.format(left), privacy: .public) left: not started")
        ActivityTrail.shared.record(.memory, "\(reservation.label) not started: needs \(MemoryMonitor.format(requiring)), \(MemoryMonitor.format(left)) left", memory: snapshot)
        throw MemoryError.notEnough(job: reservation.label, needed: requiring, available: left)
    }

    private func reserve(_ label: String, bytes: Int, snapshot: MemorySnapshot, id: UUID = UUID()) -> UUID {
        reservations[id] = Reservation(label: label, bytes: bytes, start: snapshot, peak: snapshot.footprint, started: .now)
        return id
    }

    private func release(_ id: UUID) {
        guard let reservation = reservations.removeValue(forKey: id) else { return }
        let end = measure()
        let peak = max(reservation.peak, end.footprint)
        let rose = max(peak - reservation.start.footprint, 0)
        // How the estimate compared with what was seen, to tune `MemoryCost`. The
        // sampler reads four times a second, so a short spike can be missed.
        Self.log.debug("\(reservation.label, privacy: .public) reserved \(MemoryMonitor.format(reservation.bytes), privacy: .public), rose \(MemoryMonitor.format(rose), privacy: .public) at most in \(Self.seconds(ContinuousClock.now - reservation.started), privacy: .public) s")
        if MemoryCost.isOverrun(reserved: reservation.bytes, rose: rose) {
            MemoryAlarm.raise(.overReservation, "\(reservation.label) reserved \(MemoryMonitor.format(reservation.bytes)) and rose \(MemoryMonitor.format(rose))", memory: end)
        }
        admitWaiting()
    }

    /// Lets in, in order, the waiting jobs that now fit (or the first, if nothing runs).
    private func admitWaiting() {
        guard !waiting.isEmpty else { return }
        let snapshot = measure()
        while let first = waiting.first, reservations.isEmpty || fits(first.bytes, snapshot) {
            waiting.removeFirst()
            _ = reserve(first.label, bytes: first.bytes, snapshot: snapshot, id: first.id)
            first.resume.resume()
        }
    }

    /// Called by `MemoryMonitor` each second: tracks each reservation's highest
    /// footprint, and lets waiting jobs in if memory was freed meanwhile.
    func observe() {
        guard !reservations.isEmpty || !waiting.isEmpty else { return }
        let snapshot = MemorySnapshot.current()
        for id in reservations.keys where snapshot.footprint > reservations[id]!.peak {
            reservations[id]!.peak = snapshot.footprint
        }
        admitWaiting()
    }

    private func expire(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiting.remove(at: index)
        Self.log.error("\(waiter.label, privacy: .public) waited \(Self.seconds(self.maxWait), privacy: .public) s for memory and starts anyway")
        ActivityTrail.shared.record(.memory, "\(waiter.label) waited too long for memory and starts anyway", memory: measure())
        _ = reserve(waiter.label, bytes: waiter.bytes, snapshot: measure(), id: waiter.id)
        waiter.resume.resume()
    }

    private func leave(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).resume.resume(throwing: CancellationError())
    }

    private static func rank(_ priority: RenderPriority) -> Int {
        switch priority {
        case .now: 0
        case .soon: 1
        case .background: 2
        }
    }

    private static func seconds(_ duration: Duration) -> String {
        String(format: "%.1f", Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18)
    }
}
