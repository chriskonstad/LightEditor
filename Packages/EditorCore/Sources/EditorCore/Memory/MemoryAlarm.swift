import Foundation
import os
import Synchronization

/// Memory use that should never happen, raised wherever it's seen. Each alarm goes in
/// the activity trail, so a problem report shows it, and in the log as a fault in the
/// `alarm` category: scripts/test-ui.sh fails a run whose app logged one, so every UI
/// test also checks memory, whatever screen or feature it walks through.
public enum MemoryAlarm {
    public enum Kind: String, Sendable {
        /// A frame read far more of its image than it showed (`PreviewRenderer.overdrawLimit`):
        /// its source is much bigger than the zoom needs.
        case overdraw
        /// Memory climbed fast beyond what jobs reserved (`MemoryClimb`).
        case climb
        /// A job rose well past what it reserved (`MemoryCost.isOverrun`).
        case overReservation
    }

    /// The log category alarms go to, which scripts/test-ui.sh reads.
    public static let category = "alarm"
    private static let log = Logger(subsystem: Log.subsystem, category: category)
    private static let lastRaised = Mutex<[Kind: ContinuousClock.Instant]>([:])

    /// Logs the alarm and notes it in the trail, at most once per kind every 10 s: one
    /// is enough to go on, and a wrong size can repeat with every frame.
    public static func raise(_ kind: Kind, _ message: String, memory: MemorySnapshot? = MemorySnapshot.current()) {
        let now = ContinuousClock.now
        let due = lastRaised.withLock { last -> Bool in
            if let previous = last[kind], now - previous < .seconds(10) { return false }
            last[kind] = now
            return true
        }
        guard due else { return }
        log.fault("ALARM \(kind.rawValue, privacy: .public): \(message, privacy: .public)")
        ActivityTrail.shared.record(.alarm, message, memory: memory)
    }
}

/// Notices memory climbing fast: more than `limit` above the lowest reading of the
/// last `window`, beyond what jobs reserved through `MemoryGate` (their estimated
/// peaks). Preview frames, tiles and caches reserve nothing, so a climb like that
/// means something unbudgeted allocated big. The whole-frame renders that ended the
/// app on an iPhone 16 Pro climbed 4.5 GB in under 3 s; zoomed-in frames of a heavy
/// edit there swing about 0.5 GB.
public struct MemoryClimb: Sendable {
    public let limit: Int
    public let window: Duration
    private struct Reading: Sendable {
        let time: ContinuousClock.Instant
        let footprint: Int
    }
    private var readings: [Reading] = []

    /// `limit` is 15% of the app's memory limit, at most 1 GB.
    public init(memoryLimit: Int, window: Duration = .seconds(1)) {
        limit = min(1 << 30, memoryLimit / 100 * 15)
        self.window = window
    }

    /// Adds a reading, with what jobs hold reserved now; returns the climb when it's
    /// over the limit.
    public mutating func add(_ footprint: Int, reserved: Int, at time: ContinuousClock.Instant = .now) -> Int? {
        readings.removeAll { time - $0.time > window }
        readings.append(Reading(time: time, footprint: footprint))
        let low = readings.map(\.footprint).min() ?? footprint
        let climb = footprint - low
        return climb - reserved > limit ? climb : nil
    }
}
