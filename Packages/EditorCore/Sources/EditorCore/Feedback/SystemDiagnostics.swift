import Foundation
import MetricKit
import os
import Synchronization

/// A crash, memory exception or hang the system reported about this app, in short.
public struct SystemDiagnostic: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case crash, memoryException, hang, other
    }

    public var kind: Kind
    /// When the system saw it happen (the end of the report's time range).
    public var date: Date
    public var appVersion: String
    public var build: String
    /// "badAccess", "watchdog"…, for crashes.
    public var category: String?
    public var signal: Int?
    public var exceptionType: Int?
    public var exceptionCode: UInt64?
    public var terminationReason: String?
    /// An uncaught Objective-C exception's name and message.
    public var exception: String?
    /// The saved report, with its call stacks, to attach to an email.
    public var file: String?

    /// "Crash: badAccess, signal 11, exception type 1".
    public var summary: String {
        var parts: [String] = []
        switch kind {
        case .crash: parts.append("Crash")
        case .memoryException: parts.append("Memory limit exceeded")
        case .hang: parts.append("Hang")
        case .other: parts.append("Diagnostic")
        }
        if let category { parts.append(category) }
        if let signal { parts.append("signal \(signal)") }
        if let exceptionType { parts.append("exception type \(exceptionType)\(exceptionCode.map { ", code \($0)" } ?? "")") }
        if let exception { parts.append(exception) }
        if let terminationReason { parts.append(terminationReason) }
        return parts.joined(separator: ", ")
    }
}

/// Crash and memory reports from the system (MetricKit), kept on this device for a
/// problem report after a crash. They arrive on a later launch, when the person
/// shares analytics with developers; `LastSession` works without them.
///
/// Nothing is sent anywhere: a report goes into a problem report the person sees
/// and sends themselves, like the logs.
public final class SystemDiagnostics: Sendable {
    public static let shared = SystemDiagnostics(directory: ActivityTrail.defaultDirectory.appending(path: "System", directoryHint: .isDirectory))

    /// Kept, newest first; older ones are deleted.
    static let keep = 12

    public let directory: URL
    private let manager = Mutex<MetricManager?>(nil)
    private static let log = Logger(subsystem: Log.subsystem, category: "memory")

    public init(directory: URL) {
        self.directory = directory
    }

    private var indexURL: URL { directory.appending(path: "index.json") }

    /// Starts listening for reports. Call once at launch.
    public func start() {
        let manager = MetricManager()
        self.manager.withLock { $0 = manager }
        Task.detached(priority: .utility) { [self] in
            for await report in manager.diagnosticReports { save(report) }
        }
        Task.detached(priority: .utility) { [self] in
            for await report in manager.metricReports { note(report) }
        }
    }

    /// The reports kept, newest first.
    public func all() -> [SystemDiagnostic] {
        guard let data = try? Data(contentsOf: indexURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([SystemDiagnostic].self, from: data)) ?? []
    }

    /// Crashes and memory exceptions between `start` and `end` (with a minute's slack
    /// either side, as the system's times are approximate).
    public func reports(from start: Date, to end: Date) -> [SystemDiagnostic] {
        all().filter { ($0.kind == .crash || $0.kind == .memoryException) && $0.date >= start.addingTimeInterval(-60) && $0.date <= end.addingTimeInterval(60) }
    }

    func save(_ report: DiagnosticReport) {
        var diagnostic = SystemDiagnostic(
            kind: .other,
            date: report.timeRange.end,
            appVersion: report.environment.applicationVersion,
            build: report.environment.applicationBuildVersion
        )
        switch report.result {
        case .crash(let crash):
            diagnostic.kind = .crash
            diagnostic.category = crash.terminationCategory?.rawValue
            diagnostic.signal = crash.signal
            diagnostic.exceptionType = crash.exceptionType
            diagnostic.exceptionCode = crash.exceptionCode
            diagnostic.terminationReason = crash.terminationReason?.rawValue
            if let reason = crash.exceptionReason { diagnostic.exception = "\(reason.exceptionName): \(reason.composedMessage)" }
        #if os(iOS)
        case .memoryException:
            diagnostic.kind = .memoryException
        #endif
        case .hang:
            diagnostic.kind = .hang
        default:
            // Launch, CPU and disk-write reports aren't about how the app quit.
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = "\(diagnostic.kind.rawValue)-\(Int(diagnostic.date.timeIntervalSince1970)).json"
        if let data = try? encoder.encode(report), (try? data.write(to: directory.appending(path: name), options: .atomic)) != nil {
            diagnostic.file = name
        }
        var index = all().filter { $0.file != name }
        index.insert(diagnostic, at: 0)
        index.sort { $0.date > $1.date }
        for old in index.dropFirst(Self.keep) {
            if let file = old.file { try? FileManager.default.removeItem(at: directory.appending(path: file)) }
        }
        if let data = try? encoder.encode(Array(index.prefix(Self.keep))) { try? data.write(to: indexURL, options: .atomic) }
        Self.log.notice("System reported a \(diagnostic.kind.rawValue, privacy: .public) in \(diagnostic.appVersion, privacy: .public) (\(diagnostic.build, privacy: .public)): \(diagnostic.summary, privacy: .public)")
        ActivityTrail.shared.record(.note, "The system reported: \(diagnostic.summary) (in \(diagnostic.appVersion), \(diagnostic.date.formatted(date: .abbreviated, time: .standard)))", memory: nil)
        NotificationCenter.default.post(name: .systemDiagnosticArrived, object: nil)
    }

    /// The daily summary counts how often iOS ended the app for using too much memory.
    func note(_ report: MetricReport) {
        for value in report.intervalEntries.fullDayEntry.values {
            if case .foregroundTermination(let terminations) = value, terminations.memoryLimitTerminationCount > 0 {
                Self.log.notice("In the system's daily report, iOS ended LightEditor on screen \(terminations.memoryLimitTerminationCount, privacy: .public) times for its memory")
                ActivityTrail.shared.record(.note, "The system's daily report: ended on screen \(terminations.memoryLimitTerminationCount) times for memory, \(terminations.badAccessTerminationCount + terminations.abnormalTerminationCount + terminations.illegalInstructionTerminationCount) crashes, \(terminations.watchdogTerminationCount) watchdog", memory: nil)
            }
        }
    }

    /// Deletes every kept report (UI tests' `-ResetState YES`).
    public func reset() {
        try? FileManager.default.removeItem(at: directory)
    }
}

extension Notification.Name {
    /// A crash or memory report from the system was saved (posted on a background thread).
    public static let systemDiagnosticArrived = Notification.Name("LightEditorSystemDiagnosticArrived")
}
