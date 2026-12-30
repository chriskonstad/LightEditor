import Darwin
import Foundation
import os

/// What a launch says about itself, for the next launch to read.
public struct LaunchRecord: Codable, Sendable, Equatable {
    public var appVersion: String
    public var started: Date
    /// Stopping the app from Xcode ends it the way a crash would; those aren't reported.
    public var debugger: Bool
    /// UI tests and other automation (Debug builds' `-FixtureLibrary`), which kill the app on purpose.
    public var automated: Bool

    public init(appVersion: String, started: Date = .now, debugger: Bool = LaunchRecord.debuggerAttached, automated: Bool = false) {
        self.appVersion = appVersion
        self.started = started
        self.debugger = debugger
        self.automated = automated
    }

    /// Whether a debugger is attached to this process.
    public static var debuggerAttached: Bool {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0 else { return false }
        return info.kp_proc.p_flag & P_TRACED != 0
    }
}

/// How the last launch ended, when it didn't end normally: what a report after a
/// crash says about it.
public struct CrashReport: Codable, Sendable, Equatable, Identifiable {
    public enum Cause: Codable, Sendable, Equatable {
        /// A crash, caught by `CrashSignals`.
        case crashed(signal: Int32)
        /// Ended with no crash while memory was nearly full, or while a memory-hungry
        /// job ran: most likely iOS, for using too much memory.
        case outOfMemory
        /// Ended with no crash and no sign of what did it: the system (a hang, say) or Force Quit.
        case unknown
    }

    public var id = UUID()
    public var cause: Cause
    public var appVersion: String
    public var started: Date
    /// The time of the last thing the trail recorded: when it ended, near enough.
    public var ended: Date
    /// Whether it ended in the background (a crash during a background export).
    public var inBackground: Bool
    public var lastMemory: MemorySnapshot?
    public var peakMemory: MemorySnapshot?
    public var memoryWarnings: Int
    /// Jobs that started and never ended.
    public var runningJobs: [String]
    /// The last notes before the end ("Opened a RAW photo…").
    public var lastNote: String?
    /// The trail's last lines.
    public var events: [TrailEvent]
    /// What the system reported about it, once it has (`SystemDiagnostics`).
    public var diagnostics: [SystemDiagnostic] = []

    /// The cause, counting what the system reported.
    public var effectiveCause: Cause {
        if diagnostics.contains(where: { $0.kind == .memoryException }) { return .outOfMemory }
        if case .unknown = cause, let crash = diagnostics.first(where: { $0.kind == .crash }) {
            return .crashed(signal: Int32(crash.signal ?? 0))
        }
        return cause
    }

    /// The report's first line, which becomes the issue's title.
    public var headline: String {
        switch effectiveCause {
        case .crashed: "LightEditor crashed\(whileDoing.map { " while \($0)" } ?? "")"
        case .outOfMemory: "LightEditor ran out of memory\(whileDoing.map { " while \($0)" } ?? "")"
        case .unknown: "LightEditor quit unexpectedly\(whileDoing.map { " while \($0)" } ?? "")"
        }
    }

    /// The prompt's title and message.
    public var alertTitle: String {
        switch effectiveCause {
        case .crashed: "LightEditor Crashed"
        case .outOfMemory: "LightEditor Ran Out of Memory"
        case .unknown: "LightEditor Quit Unexpectedly"
        }
    }

    public var alertMessage: String {
        let what = switch effectiveCause {
        case .crashed: "It crashed last time"
        case .outOfMemory: "Last time it most likely ran out of memory and the system closed it"
        case .unknown: "It closed unexpectedly last time"
        }
        let doing = whileDoing.map { " while \($0)" } ?? ""
        return "\(what)\(doing). Send the developer a report so it can be fixed? You'll see everything in it before it's sent."
    }

    /// "removing with diffusion", from the job that was running.
    var whileDoing: String? {
        guard let job = runningJobs.last else { return nil }
        let words = job.split(separator: " ")
        guard let first = words.first else { return nil }
        // "Decoding RAW 9" → "decoding RAW 9": lower the first word only, keeping names.
        return ([first.lowercased()] + words.dropFirst().map(String.init)).joined(separator: " ")
    }

    /// The report's "How it quit" list.
    public var fields: [FeedbackField] {
        var fields: [FeedbackField] = []
        let what: String = switch effectiveCause {
        case .crashed(let signal): signal > 0 ? "Crashed: \(CrashSignals.describe(signal))" : "Crashed"
        case .outOfMemory: diagnostics.contains(where: { $0.kind == .memoryException })
            ? "Ended by the system for exceeding its memory limit"
            : "Ended with no crash while memory was nearly full (most likely the system, for using too much memory)"
        case .unknown: "Ended with no crash and no sign of low memory (the system, or Force Quit)"
        }
        fields.append(FeedbackField("What happened", what))
        fields.append(FeedbackField("Version", appVersion))
        fields.append(FeedbackField("When", "\(ended.formatted(date: .abbreviated, time: .standard)), \(Self.duration(ended.timeIntervalSince(started))) after launch\(inBackground ? ", in the background" : "")"))
        if let lastMemory { fields.append(FeedbackField("Memory at the end", lastMemory.summary)) }
        if let peakMemory, peakMemory != lastMemory { fields.append(FeedbackField("Most memory used", peakMemory.summary)) }
        if memoryWarnings > 0 { fields.append(FeedbackField("Memory warnings", "\(memoryWarnings)")) }
        if !runningJobs.isEmpty { fields.append(FeedbackField("Running", runningJobs.joined(separator: ", "))) }
        if let lastNote { fields.append(FeedbackField("Last noted", lastNote)) }
        for diagnostic in diagnostics {
            fields.append(FeedbackField("System report", diagnostic.summary))
        }
        return fields
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let seconds = max(Int(seconds), 0)
        if seconds < 90 { return "\(seconds) s" }
        if seconds < 5400 { return "\(seconds / 60) min" }
        return "\(seconds / 3600) h \(seconds % 3600 / 60) min"
    }
}

/// Works out at launch whether the previous launch ended unexpectedly, from its
/// activity trail (`ActivityTrail`), the crash marker (`CrashSignals`) and its
/// launch record, and keeps the result as a pending report until it's sent or
/// dismissed.
///
/// A launch ended normally if the last thing it recorded was going to the background
/// or quitting: iOS ends background apps all the time, and that's not a crash.
/// Anything else (it was on screen, and then it wasn't) is reported, unless a
/// debugger or a UI test was driving it.
public enum LastSession {
    /// Trail lines a report carries; the newest are kept.
    static let reportedLines = 400
    private static let log = Logger(subsystem: Log.subsystem, category: "app")

    /// How the launch that wrote `events` ended, or nil if it ended normally (or there
    /// was nothing to go on). `signal` is what `CrashSignals` caught.
    public static func examine(events: [TrailEvent], launch: LaunchRecord?, signal: Int32?) -> CrashReport? {
        guard let last = events.last else { return nil }
        let lifecycle: Set<TrailEvent.Kind> = [.launch, .foreground, .background, .terminate]
        let lastLifecycle = events.last { lifecycle.contains($0.kind) }?.kind
        let inBackground = lastLifecycle == .background || lastLifecycle == .terminate
        // Backgrounded or quit with no crash: it ended normally. So did one that never
        // came on screen (launched in the background, then ended by the system).
        if (inBackground || lastLifecycle == .launch) && signal == nil { return nil }

        let memoryEvents = events.filter { $0.footprint != nil }
        let lastMemory = memoryEvents.last?.memory
        let peakMemory = memoryEvents.max { ($0.footprint ?? 0) < ($1.footprint ?? 0) }?.memory
        let warnings = events.filter { $0.kind == .pressure }

        var running: [Int: String] = [:]
        var order: [Int] = []
        for event in events {
            guard let job = event.job else { continue }
            if event.kind == .jobStarted { running[job] = event.message; order.append(job) }
            if event.kind == .jobEnded { running[job] = nil }
        }
        let runningJobs = order.compactMap { running[$0] }

        let cause: CrashReport.Cause
        if let signal {
            cause = .crashed(signal: signal)
        } else {
            let recent = last.date.addingTimeInterval(-60)
            let nearlyFull = (lastMemory?.usedFraction ?? 0) >= 0.80
            let warnedRecently = warnings.contains { $0.date >= recent }
                || events.contains { $0.kind == .memory && $0.date >= recent && ($0.usedFraction ?? 0) >= 0.85 }
            // A heavy job was running with half the memory gone: the likeliest way over the limit,
            // since a spike between two readings doesn't show in them.
            let heavyJob = !runningJobs.isEmpty && (lastMemory?.usedFraction ?? 0) >= 0.5
            cause = nearlyFull || warnedRecently || heavyJob ? .outOfMemory : .unknown
        }
        return CrashReport(
            cause: cause,
            appVersion: launch?.appVersion ?? "unknown",
            started: launch?.started ?? events.first?.date ?? last.date,
            ended: last.date,
            inBackground: inBackground,
            lastMemory: lastMemory,
            peakMemory: peakMemory,
            memoryWarnings: warnings.count,
            runningJobs: runningJobs,
            lastNote: events.last { $0.kind == .note }?.message,
            events: Array(events.suffix(reportedLines))
        )
    }

    // MARK: Launch

    /// The directory's files: this launch's record, the last one's, and the pending report.
    public struct Files: Sendable {
        public var directory: URL
        var launch: URL { directory.appending(path: "launch.json") }
        var previousLaunch: URL { directory.appending(path: "launch-previous.json") }
        var pending: URL { directory.appending(path: "pending-crash.json") }
        /// Where `CrashSignals` and `SystemDiagnostics.shared` keep theirs, in the default directory.
        var signal: URL { directory.appending(path: "signal") }
        var system: URL { directory.appending(path: "System", directoryHint: .isDirectory) }

        public init(directory: URL = ActivityTrail.defaultDirectory) { self.directory = directory }
    }

    /// At launch, before anything else writes to the trail: moves the last launch's
    /// trail and record aside, reads the crash marker, and works out how it ended.
    /// A report is kept as pending when it should be offered (not after a debugger
    /// or a UI test). Returns the pending report, if any (perhaps from an earlier launch).
    @discardableResult
    public static func beginLaunch(
        _ record: LaunchRecord,
        trail: ActivityTrail = .shared,
        files: Files = Files(),
        signal: Int32? = CrashSignals.takePrevious()
    ) -> CrashReport? {
        let fm = FileManager.default
        try? fm.createDirectory(at: files.directory, withIntermediateDirectories: true)
        trail.beginLaunch()
        try? fm.removeItem(at: files.previousLaunch)
        try? fm.moveItem(at: files.launch, to: files.previousLaunch)
        if let data = try? JSONEncoder.diagnostics.encode(record) { try? data.write(to: files.launch, options: .atomic) }

        let previous = (try? Data(contentsOf: files.previousLaunch)).flatMap { try? JSONDecoder.diagnostics.decode(LaunchRecord.self, from: $0) }
        if var report = examine(events: ActivityTrail.read(trail.previousURL), launch: previous, signal: signal) {
            report.diagnostics = SystemDiagnostics.shared.reports(from: report.started, to: report.ended)
            log.notice("The last launch (\(report.appVersion, privacy: .public)) ended unexpectedly: \(report.headline, privacy: .public); memory at the end \(report.lastMemory?.summary ?? "unknown", privacy: .public)")
            if previous?.debugger == true || previous?.automated == true {
                log.notice("Not offering a report: a debugger or a UI test was driving it")
            } else {
                save(report, files: files)
            }
        }
        return pending(files: files)
    }

    /// The report waiting to be offered, if any.
    public static func pending(files: Files = Files()) -> CrashReport? {
        guard let data = try? Data(contentsOf: files.pending) else { return nil }
        return try? JSONDecoder.diagnostics.decode(CrashReport.self, from: data)
    }

    public static func save(_ report: CrashReport, files: Files = Files()) {
        if let data = try? JSONEncoder.diagnostics.encode(report) { try? data.write(to: files.pending, options: .atomic) }
    }

    /// Forgets the pending report: sent, or the person said not now.
    public static func clearPending(files: Files = Files()) {
        try? FileManager.default.removeItem(at: files.pending)
    }

    /// Forgets earlier launches: their trail and record, the crash marker, the
    /// pending report and the system's reports (UI tests' `-ResetState YES`).
    /// This launch's record and trail stay, so a crash in the run under test is
    /// still reported in full at the next launch.
    public static func reset(files: Files = Files(), trail: ActivityTrail = .shared) {
        trail.forgetPrevious()
        clearPending(files: files)
        try? FileManager.default.removeItem(at: files.previousLaunch)
        try? FileManager.default.removeItem(at: files.signal)
        SystemDiagnostics(directory: files.system).reset()
    }

    /// The pending report with any system reports that have arrived since launch.
    public static func refreshed(_ report: CrashReport) -> CrashReport {
        var report = report
        report.diagnostics = SystemDiagnostics.shared.reports(from: report.started, to: report.ended)
        return report
    }
}

extension TrailEvent {
    var usedFraction: Double? { memory?.usedFraction }
}

extension JSONEncoder {
    /// Dates to the millisecond, as the trail keeps them.
    static var diagnostics: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return encoder
    }
}

extension JSONDecoder {
    static var diagnostics: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }
}
