import Foundation
import os
import Synchronization

/// How much memory the app uses, and how much more iOS lets it have.
public struct MemorySnapshot: Sendable, Equatable, Codable {
    /// Bytes counted against the app (`phys_footprint`, the number iOS's limit is checked against).
    public var footprint: Int
    /// Bytes left before iOS ends the app (`os_proc_available_memory`). Nil on the Mac,
    /// which has no such limit.
    public var available: Int?

    public init(footprint: Int, available: Int?) {
        self.footprint = footprint
        self.available = available
    }

    /// The most the app may use: what it uses plus what's left. Nil on the Mac.
    public var limit: Int? { available.map { footprint + $0 } }

    /// The share of the limit in use, 0...1, or nil without a limit.
    public var usedFraction: Double? {
        guard let limit, limit > 0 else { return nil }
        return Double(footprint) / Double(limit)
    }

    /// "1.21 of 3.07 GB", or "1.21 GB" without a limit.
    public var summary: String {
        guard let limit else { return MemoryMonitor.format(footprint) }
        return "\(MemoryMonitor.format(footprint, unit: false)) of \(MemoryMonitor.format(limit))"
    }

    /// Reads the process's memory now (a few microseconds).
    public static func current() -> MemorySnapshot {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        let footprint = result == KERN_SUCCESS ? Int(info.phys_footprint) : 0
        #if os(iOS)
        let available = Int(os_proc_available_memory())
        // 0 means the call isn't supported here (it is on every device and simulator we run on).
        return MemorySnapshot(footprint: footprint, available: available > 0 ? available : nil)
        #else
        return MemorySnapshot(footprint: footprint, available: nil)
        #endif
    }
}

/// How close the app is to its memory limit.
public enum MemoryLevel: Int, Sendable, Comparable, Codable {
    case normal, elevated, critical

    public static func < (a: MemoryLevel, b: MemoryLevel) -> Bool { a.rawValue < b.rawValue }

    /// Elevated past 70% of the limit, critical past 85%. Without a limit (the Mac),
    /// only the system's memory pressure events raise it.
    public init(_ snapshot: MemorySnapshot) {
        guard let used = snapshot.usedFraction else { self = .normal; return }
        self = used >= 0.85 ? .critical : used >= 0.70 ? .elevated : .normal
    }

    public var name: String {
        switch self {
        case .normal: "normal"
        case .elevated: "elevated"
        case .critical: "critical"
        }
    }
}

/// How much to free when memory runs short.
public enum MemoryRelief: Int, Sendable, Comparable {
    /// What nothing is using right now: AI models that aren't running, cached decodes
    /// in memory (the disk copy stays) and Core Image's caches. Asked for before a big
    /// job starts on a full device.
    case idle
    /// Everything that can be rebuilt, including the kept RAW filter, zoom tiles and
    /// thumbnails: on a memory warning, or past 85% of the limit.
    case all

    public static func < (a: MemoryRelief, b: MemoryRelief) -> Bool { a.rawValue < b.rawValue }
}

extension Notification.Name {
    /// Posted on the main queue when memory runs short, on iPhone, iPad and Mac. The
    /// `userInfo` key `"relief"` holds the `MemoryRelief` raw value. Views and models
    /// with caches of their own (thumbnails, zoom tiles) free them.
    public static let memoryPressure = Notification.Name("LightEditorMemoryPressure")
}

/// Watches the app's memory: samples it while the app is on screen, keeps the
/// highest it reached, frees caches before iOS has to step in, and records what it
/// saw in the activity trail, so a report after a crash shows how full memory was.
///
/// iOS ends an app outright, with no crash report and no warning it can count on,
/// once its footprint passes a per-device limit (about half the RAM, less on older
/// devices). This is the app's view of that limit; `MemoryGate` keeps the big jobs
/// inside it.
public final class MemoryMonitor: Sendable {
    public static let shared = MemoryMonitor()

    private struct State {
        var peak = MemorySnapshot(footprint: 0, available: nil)
        var level = MemoryLevel.normal
        var lastRecorded = 0
        var lastRelief: ContinuousClock.Instant?
        var sampler: Task<Void, Never>?
        var pressureSource: (any DispatchSourceMemoryPressure)?
        var warnings = 0
        var climb: MemoryClimb
    }

    private let state: Mutex<State>
    private static let log = Logger(subsystem: Log.subsystem, category: "memory")

    /// The process's memory limit, read at launch: iOS's per-app limit, or on the
    /// Mac the RAM (macOS compresses and swaps rather than ending apps).
    public let limit: Int

    init() {
        let snapshot = MemorySnapshot.current()
        limit = snapshot.limit ?? Int(ProcessInfo.processInfo.physicalMemory)
        state = Mutex(State(peak: snapshot, climb: MemoryClimb(memoryLimit: limit)))
    }

    /// The highest footprint this launch, with what was available then.
    public var peak: MemorySnapshot { state.withLock { $0.peak } }
    public var level: MemoryLevel { state.withLock { $0.level } }
    /// Memory warnings and pressure events this launch.
    public var warnings: Int { state.withLock { $0.warnings } }

    /// Reads memory now, updating the peak and level.
    @discardableResult
    public func sample() -> MemorySnapshot {
        let snapshot = MemorySnapshot.current()
        let reserved = MemoryGate.shared.reservedBytes
        let (changed, level, record, climb) = state.withLock { state -> (Bool, MemoryLevel, Bool, Int?) in
            if snapshot.footprint > state.peak.footprint { state.peak = snapshot }
            let climb = state.climb.add(snapshot.footprint, reserved: reserved)
            let level = MemoryLevel(snapshot)
            let changed = level != state.level
            state.level = level
            // Into the trail when it moved by 64 MB or more, so a crash report shows
            // how memory climbed without a line for every reading.
            let record = changed || abs(snapshot.footprint - state.lastRecorded) >= 64 << 20
            if record { state.lastRecorded = snapshot.footprint }
            return (changed, level, record, climb)
        }
        if record { ActivityTrail.shared.record(.memory, "Memory \(snapshot.summary)\(changed ? ", level \(level.name)" : "")", memory: snapshot) }
        if let climb {
            MemoryAlarm.raise(.climb, "Memory climbed \(Self.format(climb)) within a second, beyond the \(Self.format(reserved)) jobs reserved", memory: snapshot)
        }
        if changed {
            Self.log.notice("Memory level \(level.name, privacy: .public): \(snapshot.summary, privacy: .public)")
            if level == .critical { relieve(.all, reason: "past 85% of the limit") }
        }
        return snapshot
    }

    /// Starts sampling four times a second and listening for the system's memory
    /// pressure events. Call once at launch.
    public func start() {
        state.withLock { state in
            guard state.pressureSource == nil else { return }
            let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))
            source.setEventHandler { [weak self] in
                guard let self else { return }
                let event = source.data
                self.pressureEvent(event.contains(.critical) ? "critical" : "warning")
            }
            source.activate()
            state.pressureSource = source
        }
        resumeSampling()
        Self.log.notice("Memory limit \(Self.format(self.limit), privacy: .public), using \(MemorySnapshot.current().summary, privacy: .public)")
    }

    /// Samples while the app is on screen. Stopped in the background, where iOS
    /// suspends the app anyway.
    public func resumeSampling() {
        state.withLock { state in
            guard state.sampler == nil else { return }
            state.sampler = Task.detached(priority: .utility) { [weak self] in
                while !Task.isCancelled {
                    self?.sample()
                    await MemoryGate.shared.observe()
                    // A reading takes microseconds. Once a second missed a climb of 4.5 GB
                    // that ended the app between two readings.
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
        }
    }

    public func pauseSampling() {
        state.withLock { state in
            state.sampler?.cancel()
            state.sampler = nil
        }
    }

    /// A memory warning from UIKit, or a pressure event from the system.
    public func pressureEvent(_ kind: String) {
        let snapshot = sample()
        state.withLock { $0.warnings += 1 }
        ActivityTrail.shared.record(.pressure, "Memory \(kind) from the system, \(snapshot.summary)", memory: snapshot)
        Self.log.notice("Memory \(kind, privacy: .public) from the system: \(snapshot.summary, privacy: .public)")
        relieve(.all, reason: "memory \(kind)")
    }

    /// Frees what `relief` covers: the models and caches here in EditorCore at once,
    /// and the app's own (thumbnails, zoom tiles) through `.memoryPressure`.
    public func relieve(_ relief: MemoryRelief, reason: String) {
        let now = ContinuousClock.now
        // A burst of events (a warning, then the level crossing) frees once.
        let skip = state.withLock { state -> Bool in
            if relief == .all, let last = state.lastRelief, now - last < .seconds(2) { return true }
            if relief == .all { state.lastRelief = now }
            return false
        }
        if skip { return }
        let before = MemorySnapshot.current()
        Self.log.notice("Freeing \(relief == .all ? "everything rebuildable" : "idle memory", privacy: .public) (\(reason, privacy: .public)), using \(before.summary, privacy: .public)")
        DiffusionInpainter.shared.releaseIfIdle()
        Inpainter.shared.releaseIfIdle()
        DepthEstimator.shared.releaseIfIdle()
        RenderContext.clearCaches()
        Task.detached(priority: .userInitiated) {
            if relief == .all {
                await RawDecoder.shared.trimMemory()
            } else {
                await RawDecoder.shared.trimCachedDecodes()
            }
            let after = MemorySnapshot.current()
            Self.log.notice("Freed \(Self.format(max(before.footprint - after.footprint, 0)), privacy: .public), using \(after.summary, privacy: .public)")
        }
        if relief == .all {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .memoryPressure, object: nil, userInfo: ["relief": relief.rawValue])
            }
        }
    }

    /// "1.2 GB", "640 MB"; `unit: false` leaves the unit off a value shown with another's.
    public static func format(_ bytes: Int, unit: Bool = true) -> String {
        let gb = Double(bytes) / 1_073_741_824
        if gb >= 1 || !unit {
            let text = gb >= 10 ? String(format: "%.1f", gb) : String(format: "%.2f", gb)
            return unit ? "\(text) GB" : text
        }
        return "\(bytes >> 20) MB"
    }
}
