import Foundation
import Synchronization

/// One line of the activity trail.
public struct TrailEvent: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        /// The app started: version, device, memory limit.
        case launch
        /// On screen (`foreground`), off it (`background`), or quitting (`terminate`).
        case foreground, background, terminate
        /// Memory readings and the gate's decisions.
        case memory
        /// A memory warning or pressure event from the system.
        case pressure
        /// A job in the tray started or ended.
        case jobStarted, jobEnded
        /// Anything else worth knowing after a crash, such as which photo kind opened.
        case note
        /// Memory use that should never happen (`MemoryAlarm`).
        case alarm
    }

    public var date: Date
    public var kind: Kind
    public var message: String
    /// Bytes in use (`MemorySnapshot.footprint`) when it happened.
    public var footprint: Int?
    /// Bytes left before iOS's limit, when there is one.
    public var available: Int?
    /// The job a `jobStarted` or `jobEnded` line is about, numbered from 1 each launch.
    public var job: Int?

    public init(date: Date = .now, kind: Kind, message: String, memory: MemorySnapshot? = nil, job: Int? = nil) {
        self.date = date
        self.kind = kind
        self.message = message
        self.footprint = memory?.footprint
        self.available = memory?.available
        self.job = job
    }

    enum CodingKeys: String, CodingKey {
        case date = "t", kind = "k", message = "m", footprint = "fp", available = "av", job = "j"
    }

    public var memory: MemorySnapshot? {
        footprint.map { MemorySnapshot(footprint: $0, available: available) }
    }
}

/// What the app did recently, written to a file as it happens so that it survives
/// a crash, or iOS ending the app for using too much memory. `LogCollector` can only
/// read the current launch's log, so after a crash this is what tells the report
/// what came before it.
///
/// Every line carries the memory in use at the time. Like the log, it says what the
/// app did (which kind of photo opened, which job ran), never names files, places or
/// photos. One JSON object per line, appended with one `write` each, so a crash
/// mid-line costs at most that line. The file is cut down to its newest half past
/// `maxBytes`.
public final class ActivityTrail: Sendable {
    public static let shared = ActivityTrail(directory: ActivityTrail.defaultDirectory)

    /// ~1,500 lines: hours of ordinary use, minutes of a busy bulk edit.
    public static let maxBytes = 256 << 10

    private struct State {
        var handle: FileHandle?
        var size = 0
    }

    public let directory: URL
    private let state = Mutex(State())
    private let maxBytes: Int

    public var currentURL: URL { directory.appending(path: "trail.jsonl") }
    /// The trail of the previous launch, moved aside by `beginLaunch`.
    public var previousURL: URL { directory.appending(path: "trail-previous.jsonl") }

    public static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return base.appending(path: "Diagnostics", directoryHint: .isDirectory)
    }

    public init(directory: URL, maxBytes: Int = ActivityTrail.maxBytes) {
        self.directory = directory
        self.maxBytes = maxBytes
    }

    /// Moves the last launch's trail aside (for `LastSession`) and starts this one's.
    public func beginLaunch() {
        state.withLock { state in
            try? state.handle?.close()
            state.handle = nil
            let fm = FileManager.default
            try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
            try? fm.removeItem(at: previousURL)
            try? fm.moveItem(at: currentURL, to: previousURL)
            fm.createFile(atPath: currentURL.path, contents: nil)
            state.handle = try? FileHandle(forWritingTo: currentURL)
            state.size = 0
        }
    }

    /// Appends one event. Takes a few microseconds; safe from any thread.
    public func record(_ event: TrailEvent) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        guard var line = try? encoder.encode(event) else { return }
        line.append(0x0A)
        state.withLock { state in
            guard state.handle != nil else { return }
            if state.size + line.count > maxBytes { Self.halve(&state, url: currentURL) }
            guard let handle = state.handle else { return }
            do {
                try handle.write(contentsOf: line)
                state.size += line.count
            } catch {
                state.handle = nil
            }
        }
    }

    public func record(_ kind: TrailEvent.Kind, _ message: String, memory: MemorySnapshot? = MemorySnapshot.current()) {
        record(TrailEvent(kind: kind, message: message, memory: memory))
    }

    /// Deletes the last launch's trail (UI tests' `-ResetState YES`). This launch's
    /// trail stays: it was begun before the reset and describes the run under test.
    public func forgetPrevious() {
        state.withLock { _ in try? FileManager.default.removeItem(at: previousURL) }
    }

    /// Keeps the newest half of the file, starting at a whole line.
    private static func halve(_ state: inout State, url: URL) {
        try? state.handle?.close()
        state.handle = nil
        guard let data = try? Data(contentsOf: url) else { return }
        var tail = data.suffix(data.count / 2)
        if let newline = tail.firstIndex(of: 0x0A) { tail = tail[tail.index(after: newline)...] }
        try? Data(tail).write(to: url, options: .atomic)
        state.handle = try? FileHandle(forWritingTo: url)
        _ = try? state.handle?.seekToEnd()
        state.size = tail.count
    }

    /// The events in a trail file, oldest first. Lines that don't parse (one cut
    /// short by a crash) are skipped.
    public static func read(_ url: URL) -> [TrailEvent] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return data.split(separator: 0x0A).compactMap { try? decoder.decode(TrailEvent.self, from: Data($0)) }
    }

    /// One line per event: "14:02:11.123  1.21/3.07 GB  job started: Decoding RAW 9".
    public static func format(_ events: [TrailEvent], timeZone: TimeZone = .current) -> String {
        var style = Date.VerbatimFormatStyle(
            format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits).\(secondFraction: .fractional(3))",
            timeZone: timeZone,
            calendar: Calendar(identifier: .gregorian)
        )
        style.locale = Locale(identifier: "en_US_POSIX")
        return events.map { event in
            let memory = event.memory.map { snapshot -> String in
                guard let limit = snapshot.limit else { return MemoryMonitor.format(snapshot.footprint) }
                return "\(MemoryMonitor.format(snapshot.footprint, unit: false))/\(MemoryMonitor.format(limit))"
            } ?? "-"
            return "\(event.date.formatted(style))  \(memory)  \(event.kind.label): \(event.message)"
        }
        .joined(separator: "\n")
    }
}

extension TrailEvent.Kind {
    var label: String {
        switch self {
        case .launch: "launch"
        case .foreground: "on screen"
        case .background: "background"
        case .terminate: "quit"
        case .memory: "memory"
        case .pressure: "memory warning"
        case .jobStarted: "job started"
        case .jobEnded: "job ended"
        case .note: "note"
        case .alarm: "memory alarm"
        }
    }
}
